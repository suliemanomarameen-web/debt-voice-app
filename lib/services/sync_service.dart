import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:uuid/uuid.dart';
import 'package:sqflite/sqflite.dart';
import '../db/database_helper.dart';
import '../config/app_settings.dart';
import 'gdrive_service.dart';
import 'logger_service.dart';
import 'settings_service.dart';
import 'whatsapp_template_service.dart';
import 'keywords_service.dart';
import 'accountants_service.dart';
import 'device_service.dart';
import 'code_service.dart';
import 'notification_service.dart';
import 'duplicate_detector.dart';
import '../models/log_event.dart';

enum SyncStatus { idle, uploading, downloading, syncing, conflict, error }

class SyncResult {
  final bool success;
  final String message;
  final int customersAdded;
  final int transactionsAdded;
  final int customersUpdated;
  final int transactionsUpdated;
  final int customersRestored;
  final int logsAdded;
  final int conflictsCount;
  final bool hasConflict;
  final DateTime? timestamp;

  SyncResult({
    required this.success,
    required this.message,
    this.customersAdded = 0,
    this.transactionsAdded = 0,
    this.customersUpdated = 0,
    this.transactionsUpdated = 0,
    this.customersRestored = 0,
    this.logsAdded = 0,
    this.conflictsCount = 0,
    this.hasConflict = false,
    this.timestamp,
  });
}

class SyncConflict {
  final String type;
  final String itemName;
  final List<String> fields;
  final DateTime localTime;
  final DateTime cloudTime;

  SyncConflict({
    required this.type,
    required this.itemName,
    required this.fields,
    required this.localTime,
    required this.cloudTime,
  });
}

class SyncService {
  static const String _keyLastSyncTime = 'sync_last_time';
  static const String _keyLastUpload = 'sync_last_upload';
  static const String _keyLastDownload = 'sync_last_download';
  // آخر وقت تعديل سحابي تمت معالجته بنجاح، من ساعة Google Drive نفسها.
  static const String _keyLastCloudModified = 'sync_last_cloud_modified';
  static const String _keyLastLocalChange = 'sync_last_local_change';
  static const String _keyHasPendingChanges = 'sync_has_pending';

  static const Duration _autoSyncThreshold = Duration(minutes: 5);

  static SyncStatus _status = SyncStatus.idle;
  static SyncStatus get status => _status;

  static Timer? _debounceTimer;
  static Timer? _periodicTimer;

  static bool _isSyncing = false;
  static bool get isSyncing => _isSyncing;

  static Future<SyncResult>? _currentSyncFuture;

  static final _statusController = StreamController<SyncStatus>.broadcast();
  static Stream<SyncStatus> get statusStream => _statusController.stream;

  static final _resultController = StreamController<SyncResult>.broadcast();
  static Stream<SyncResult> get resultStream => _resultController.stream;

  static SyncConflict? _lastConflict;
  static SyncConflict? get lastConflict => _lastConflict;

  static bool get isSyncAvailable => GDriveService.isSignedIn;

  static bool _isImportingSettings = false;

  static Future<void> init() async {
    await DeviceService.getDeviceId();
    await AccountantsService.init();

    DatabaseHelper.onDataChanged = _onLocalDataChanged;
    SettingsService.onChanged = _onSharedSettingChanged;

    Future.delayed(const Duration(seconds: 3), () {
      if (SettingsService.getBool(AppSettings.syncOnAppOpen)) {
        initialSync();
      }
    });

    final interval = SettingsService.getInt(
      AppSettings.syncIntervalMinutes,
      defaultValue: 5,
    );

    _periodicTimer?.cancel();
    _periodicTimer = Timer.periodic(
      Duration(minutes: interval),
      (_) => silentSync(),
    );

    debugPrint('✅ [Sync] Initialized (interval: ${interval}min)');
  }

  static void dispose() {
    _debounceTimer?.cancel();
    _periodicTimer?.cancel();
    _statusController.close();
    _resultController.close();
  }

  static void _setStatus(SyncStatus s) {
    _status = s;
    if (!_statusController.isClosed) _statusController.add(s);
  }

  static void _onLocalDataChanged() {
    if (!SettingsService.getBool(AppSettings.syncOnDataChange)) return;

    _saveLastLocalChange(DateTime.now());
    _saveHasPendingChanges(true);

    _debounceTimer?.cancel();
    _debounceTimer = Timer(const Duration(seconds: 5), () {
      silentSync();
    });
  }

  static void _onSharedSettingChanged() {
    if (_isImportingSettings) return;
    if (!SettingsService.getBool(AppSettings.syncOnDataChange)) return;

    debugPrint('⚙️ [Sync] Shared setting changed — marking local change');
    _saveLastLocalChange(DateTime.now());
    _saveHasPendingChanges(true);

    _debounceTimer?.cancel();
    _debounceTimer = Timer(const Duration(seconds: 5), () {
      silentSync();
    });
  }

  static Future<void> checkAndSyncIfNeeded() async {
    if (!SettingsService.getBool(AppSettings.syncEnabled)) return;

    if (!GDriveService.isSignedIn) {
      final ok = await GDriveService.trySilentSignIn();
      if (!ok) return;
    }

    if (_isSyncing) return;

    final lastSync = await getLastSyncTime();
    final now = DateTime.now();

    if (lastSync == null) {
      await silentSync();
      return;
    }

    final elapsed = now.difference(lastSync);
    if (elapsed >= _autoSyncThreshold) await silentSync();
  }

  static Future<void> silentSync() async {
    if (!SettingsService.getBool(AppSettings.syncEnabled)) return;
    if (_isSyncing) return;
    if (!GDriveService.isSignedIn) return;

    try {
      _isSyncing = true;
      _currentSyncFuture = _performSync(silent: true);
      await _currentSyncFuture;
    } catch (e) {
      debugPrint('❌ [Sync] Silent error: $e');
    } finally {
      _isSyncing = false;
      _currentSyncFuture = null;
    }
  }

  static Future<SyncResult> initialSync() async {
    if (!GDriveService.isSignedIn) {
      await GDriveService.trySilentSignIn();
    }

    if (!GDriveService.isSignedIn) {
      return SyncResult(success: false, message: 'غير متصل بـ Google Drive');
    }

    return _runSync(silent: false);
  }

  static Future<SyncResult> manualSync({
    bool forcePull = false,
    bool forceUpload = false,
  }) async {
    if (!GDriveService.isSignedIn) {
      final err = await GDriveService.signInWithError();
      if (err != null) return SyncResult(success: false, message: err);
    }
    return _runSync(
      silent: false,
      forcePull: forcePull,
      forceUpload: forceUpload,
    );
  }

  /// يحدد تغيير إعداد مشترك خارج AppSettings ويطلب رفعه فوراً.
  /// تبقى علامة التغيير إذا لم يتوفر الاتصال حتى تلتقطه المزامنة التالية.
  static Future<void> notifySharedConfigurationChanged() async {
    await _saveLastLocalChange(DateTime.now());
    await _saveHasPendingChanges(true);

    if (!SettingsService.getBool(AppSettings.syncEnabled, defaultValue: true)) {
      return;
    }
    if (!GDriveService.isSignedIn) {
      await GDriveService.trySilentSignIn();
    }
    if (!GDriveService.isSignedIn) return;

    final uploaded = await _uploadCurrentState();
    if (!uploaded) return;

    final now = DateTime.now();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_keyLastSyncTime, now.toIso8601String());
    await prefs.setString(_keyLastUpload, now.toIso8601String());
    await _saveHasPendingChanges(false);
  }

  static Future<void> forceUploadNow() async {
    if (!GDriveService.isSignedIn) {
      await GDriveService.trySilentSignIn();
    }
    if (!GDriveService.isSignedIn) return;
    await _uploadCurrentState();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_keyLastSyncTime, DateTime.now().toIso8601String());
    await prefs.setString(_keyLastUpload, DateTime.now().toIso8601String());
    await _saveHasPendingChanges(false);
    debugPrint('✅ [Sync] Force upload completed');
  }

  static Future<void> mergeDataDirectly(Map<String, dynamic> cloudData) async {
    await _mergeCloudData(cloudData);
    await _uploadCurrentState();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_keyLastSyncTime, DateTime.now().toIso8601String());
    await _saveHasPendingChanges(false);
  }

  static Future<SyncResult> _runSync({
    required bool silent,
    bool forcePull = false,
    bool forceUpload = false,
  }) async {
    if (_isSyncing && _currentSyncFuture != null) {
      try {
        return await _currentSyncFuture!;
      } catch (e) {
        return SyncResult(success: false, message: 'فشل المزامنة السابقة: $e');
      }
    }

    try {
      _isSyncing = true;
      final future = _performSync(
        silent: silent,
        forcePull: forcePull,
        forceUpload: forceUpload,
      );
      _currentSyncFuture = future;
      return await future;
    } finally {
      _isSyncing = false;
      _currentSyncFuture = null;
    }
  }

  static Future<SyncResult> _performSync({
    required bool silent,
    bool forcePull = false,
    bool forceUpload = false,
  }) async {
    if (!SettingsService.getBool(AppSettings.syncDiagnosticsEnabled,
        defaultValue: false)) {
      return _performSyncInternal(
        silent: silent,
        forcePull: forcePull,
        forceUpload: forceUpload,
      );
    }

    final stopwatch = Stopwatch()..start();
    final result = await _performSyncInternal(
      silent: silent,
      forcePull: forcePull,
      forceUpload: forceUpload,
    );
    stopwatch.stop();
    await _writeSyncDiagnostic(
      'الدورة الكاملة',
      stopwatch.elapsedMilliseconds,
      result.success ? 'نجاح' : 'فشل',
      result.message,
    );
    return result;
  }

  static Future<T> _measureSyncStage<T>(
    String stage,
    Future<T> Function() operation, {
    bool Function(T result)? isFailure,
  }) async {
    if (!SettingsService.getBool(AppSettings.syncDiagnosticsEnabled,
        defaultValue: false)) {
      return operation();
    }

    final stopwatch = Stopwatch()..start();
    try {
      final result = await operation();
      stopwatch.stop();
      final failed = isFailure?.call(result) ?? false;
      await _writeSyncDiagnostic(
        stage,
        stopwatch.elapsedMilliseconds,
        failed ? 'فشل' : 'نجاح',
        failed ? 'أعادت المرحلة نتيجة تدل على عدم الاكتمال' : 'اكتملت المرحلة بنجاح',
        isError: failed,
      );
      return result;
    } catch (error) {
      stopwatch.stop();
      await _writeSyncDiagnostic(
        stage,
        stopwatch.elapsedMilliseconds,
        'فشل',
        error.toString(),
        isError: true,
      );
      rethrow;
    }
  }

  static Future<void> _writeSyncDiagnostic(
    String stage,
    int durationMs,
    String outcome,
    String details, {
    bool isError = false,
  }) async {
    if (!SettingsService.getBool(AppSettings.syncDiagnosticsEnabled,
        defaultValue: false)) return;
    try {
      await LoggerService.log(
        action: '⏱️ تشخيص المزامنة: $stage',
        description: '$outcome — ${durationMs} مللي ثانية — $details',
        // تبقى أحداث التشخيص معلوماتية حتى لا تتحول كل محاولة فاشلة إلى عنصر يتطلب إقراراً.
        level: LogLevel.info,
        category: LogCategory.sync,
        metadata: {
          'sync_diagnostic': true,
          'stage': stage,
          'duration_ms': durationMs,
          'outcome': outcome,
          'is_error': isError,
        },
        needsAck: false,
      );
    } catch (error) {
      debugPrint('⚠️ [SyncDiagnostics] Failed to save diagnostic: $error');
    }
  }

  static Future<SyncResult> _performSyncInternal({
    required bool silent,
    bool forcePull = false,
    bool forceUpload = false,
  }) async {
    if (!silent) _setStatus(SyncStatus.syncing);

    try {
      // 🆕 التحقق من وجود تكرارات معلّقة سابقة
      final existingBlocked = await _measureSyncStage(
        'فحص التكرارات المعلّقة',
        DuplicateDetector.shouldBlockSync,
      );
      if (existingBlocked) {
        if (!silent) _setStatus(SyncStatus.error);
        debugPrint('🚫 [Sync] Blocked by existing duplicates');
        if (!silent) {
          try {
            await NotificationService.show(
              '🔀 تكرارات تحتاج مراجعة',
              'لا يمكن المزامنة حتى تحلّها',
            );
          } catch (_) {}
        }
        return SyncResult(
          success: false,
          message: 'توجد تكرارات لم تُحل — افتح شاشة التكرارات',
        );
      }

      if (!await AccountantsService.hasAnyAccountants()) {
        final deviceId = await DeviceService.getDeviceId();
        final primaryId = await DeviceService.getPrimaryDeviceId();
        if (primaryId == null || primaryId.isEmpty) {
          await DeviceService.setPrimaryDeviceId(deviceId);
          await DeviceService.setDeviceStatus(DeviceService.statusAuthorized);
          debugPrint('👑 [Sync] This device became primary automatically');
        }
      }

      final prefs = await SharedPreferences.getInstance();
      final lastSyncStr = prefs.getString(_keyLastSyncTime);
      final lastLocalStr = prefs.getString(_keyLastLocalChange);

      final lastSync =
          lastSyncStr != null ? DateTime.parse(lastSyncStr) : null;
      final lastLocal =
          lastLocalStr != null ? DateTime.parse(lastLocalStr) : null;

      final cloudModified = await _measureSyncStage(
        'فحص وقت تعديل الملف السحابي',
        GDriveService.getSyncFileModifiedTime,
      );
      final lastCloudModifiedStr = prefs.getString(_keyLastCloudModified);
      final lastCloudModified = lastCloudModifiedStr == null
          ? null
          : DateTime.tryParse(lastCloudModifiedStr);

      // لا نقارن وقت Drive بساعة الجهاز؛ نقارن وقتين صادرين من Drive.
      // إذا غابت بيانات الوقت أو لم يوجد مؤشر سابق، ننزّل كالمعتاد احتياطياً.
      final shouldDownloadCloud = forcePull ||
          cloudModified == null ||
          lastCloudModified == null ||
          cloudModified.isAfter(lastCloudModified);
      final cloudData = shouldDownloadCloud
          ? await _measureSyncStage(
              'تنزيل الملف السحابي',
              GDriveService.downloadSyncFile,
            )
          : null;

      final hasLocalChanges = forceUpload ||
          (lastLocal != null &&
              (lastSync == null || lastLocal.isAfter(lastSync)));

      // إذا نجح التنزيل مع غياب metadata، ندمج الملف بدلاً من رفع المحلي فوقه.
      // عند فشل قراءة الوقت والتنزيل معاً نبقي السلوك القديم ولا نغيّر مسار الرفع.
      final hasCloudChanges = forcePull ||
          (cloudModified != null &&
              (lastCloudModified == null ||
                  cloudModified.isAfter(lastCloudModified))) ||
          (cloudData != null && cloudModified == null);

      if (!hasLocalChanges && !hasCloudChanges) {
        final now = DateTime.now();
        await prefs.setString(_keyLastSyncTime, now.toIso8601String());
        if (!silent) _setStatus(SyncStatus.idle);

        final r = SyncResult(
          success: true,
          message: 'لا توجد تغييرات',
          timestamp: now,
        );
        if (!_resultController.isClosed) _resultController.add(r);
        return r;
      }

      if (hasCloudChanges && cloudData == null) {
        if (!silent) _setStatus(SyncStatus.error);
        final errResult = SyncResult(
          success: false,
          message:
              'فشل تنزيل البيانات السحابية. لن يتم رفع بيانات محلية لتجنب المسح.',
        );
        if (!_resultController.isClosed) _resultController.add(errResult);
        return errResult;
      }

      int addedCustomers = 0;
      int addedTransactions = 0;
      int updatedCustomers = 0;
      int updatedTransactions = 0;
      int restoredCustomers = 0;
      int addedLogs = 0;
      int conflictsCount = 0;
      int uploadedCustomers = 0;
      int uploadedTransactions = 0;

      if (hasCloudChanges && cloudData != null) {
        if (!silent) _setStatus(SyncStatus.downloading);

        // 🆕 المرحلة 2: اكتشاف التكرارات قبل الدمج
        final detected = await _measureSyncStage(
          'فحص التكرارات في البيانات السحابية',
          () => DuplicateDetector.detect(cloudData),
        );
        if (detected > 0) {
          final blocked = await DuplicateDetector.shouldBlockSync();
          if (blocked) {
            if (!silent) _setStatus(SyncStatus.error);
            final msg = 'اكتُشفت $detected تكرارات — افتح شاشة التكرارات';
            debugPrint('🚫 [Sync] Blocked by $detected new duplicates');
            if (!silent) {
              try {
                await NotificationService.show(
                  '🔀 تكرارات تحتاج مراجعة',
                  'اكتُشفت $detected تكرارات — افتح شاشة التكرارات لحلّها',
                );
              } catch (_) {}
            }
            return SyncResult(success: false, message: msg);
          }
        }

        final result = await _measureSyncStage(
          'دمج البيانات السحابية مع قاعدة البيانات',
          () => _mergeCloudData(cloudData),
          isFailure: (mergeResult) => (mergeResult['error'] ?? 0) == 1,
        );

        // P0-X: إذا فشل الدمج → توقف فوراً، لا رفع
        if ((result['error'] ?? 0) == 1) {
          if (!silent) _setStatus(SyncStatus.error);
          final errMsg =
              'فشل دمج البيانات السحابية — لم يتم الرفع لحماية بياناتك';
          debugPrint('🚫 [Sync] P0-X: Merge failed, upload blocked');
          if (!silent) await LoggerService.logSyncError(errMsg);

          final errResult = SyncResult(
            success: false,
            message: errMsg,
          );
          if (!_resultController.isClosed) _resultController.add(errResult);
          return errResult;
        }

        addedCustomers = result['customers_added'] ?? 0;
        addedTransactions = result['transactions_added'] ?? 0;
        updatedCustomers = result['customers_updated'] ?? 0;
        updatedTransactions = result['transactions_updated'] ?? 0;
        restoredCustomers = result['customers_restored'] ?? 0;
        addedLogs = result['logs_added'] ?? 0;
        conflictsCount = result['conflicts'] ?? 0;

        // لا نحفظ مؤشر Drive إلا بعد نجاح الدمج؛ حتى يعاد التنزيل إذا تعثر الدمج.
        if (cloudModified != null) {
          await prefs.setString(
            _keyLastCloudModified,
            cloudModified.toUtc().toIso8601String(),
          );
        }
      }

      if (hasLocalChanges || hasCloudChanges) {
        // Count records created on this device; report only after upload succeeds.
        final localCreatedCounts =
            await DatabaseHelper.instance.getLocalCreatedCounts(
          deviceId: await DeviceService.getDeviceId(),
          after: lastSync,
        );
        uploadedCustomers = localCreatedCounts['customers'] ?? 0;
        uploadedTransactions = localCreatedCounts['transactions'] ?? 0;

        if (!silent) _setStatus(SyncStatus.uploading);
        final uploadOk = await _measureSyncStage(
          'رفع البيانات إلى Google Drive',
          _uploadCurrentState,
          isFailure: (uploaded) => !uploaded,
        );

        if (!uploadOk) {
          if (!silent) _setStatus(SyncStatus.error);
          final errResult = SyncResult(
            success: false,
            message: 'فشل رفع البيانات إلى Drive',
          );
          if (!_resultController.isClosed) _resultController.add(errResult);
          return errResult;
        }
      }

      final now = DateTime.now();
      await prefs.setString(_keyLastSyncTime, now.toIso8601String());
      await prefs.setString(_keyLastUpload, now.toIso8601String());
      if (hasCloudChanges) {
        await prefs.setString(_keyLastDownload, now.toIso8601String());
      }
      await _saveHasPendingChanges(false);

      if (!silent) _setStatus(SyncStatus.idle);

      // سجّل تفاصيل كل مزامنة نجحت بعد وجود تغييرات فعلية، بما فيها
      // المزامنة التلقائية الصامتة، حتى لا تضيع أعداد الرفع قبل المزامنة اليدوية التالية.
      await LoggerService.logSyncSuccess(
        transactionsAdded: addedTransactions,
        customersAdded: addedCustomers + restoredCustomers,
        uploadedTransactions: uploadedTransactions,
        uploadedCustomers: uploadedCustomers,
        customersUpdated: updatedCustomers + updatedTransactions,
        hasConflict: conflictsCount > 0,
      );

      final finalResult = SyncResult(
        success: true,
        message: conflictsCount > 0
            ? 'تمت المزامنة مع $conflictsCount تعارض'
            : 'تمت المزامنة بنجاح',
        customersAdded: addedCustomers,
        transactionsAdded: addedTransactions,
        customersUpdated: updatedCustomers,
        transactionsUpdated: updatedTransactions,
        customersRestored: restoredCustomers,
        logsAdded: addedLogs,
        conflictsCount: conflictsCount,
        hasConflict: conflictsCount > 0,
        timestamp: now,
      );

      if (!_resultController.isClosed) _resultController.add(finalResult);
      return finalResult;
    } catch (e) {
      debugPrint('❌ [Sync] Error: $e');
      if (!silent) _setStatus(SyncStatus.error);
      if (!silent) await LoggerService.logSyncError(e.toString());

      final errResult = SyncResult(
        success: false,
        message: 'فشل المزامنة: $e',
      );
      if (!_resultController.isClosed) _resultController.add(errResult);
      return errResult;
    }
  }

  // أحداث تشخيص المزامنة محلية للجهاز الذي جمعها، ولا تُرسل إلى بقية المحاسبين.
  static bool _isSyncDiagnosticLog(Map<String, dynamic> row) {
    final action = row['action'] as String? ?? '';
    final metadata = row['metadata'] as String? ?? '';
    return action.startsWith('⏱️ تشخيص المزامنة:') ||
        metadata.contains('"sync_diagnostic":true');
  }

  static Future<void> _applyCloudTombstones(
      Map<String, dynamic> cloudData) async {
    if (!SettingsService.getBool(
      AppSettings.syncDeletedBin,
      defaultValue: true,
    )) {
      return;
    }

    final tombstones = cloudData['tombstones'] as List?;
    if (tombstones == null || tombstones.isEmpty) return;

    final db = DatabaseHelper.instance;
    final mode = _resolveConflictMode(
      SettingsService.getBool(AppSettings.modificationAlwaysWins,
          defaultValue: false),
      SettingsService.getBool(AppSettings.permanentDeleteAlwaysWins,
          defaultValue: true),
    );

    int applied = 0;
    int deletedLocal = 0;
    int deferred = 0;

    for (final tomb in tombstones) {
      if (tomb is! Map) continue;
      final cloudId = tomb['cloud_id'] as String?;
      final type = tomb['type'] as String?;
      if (cloudId == null || cloudId.isEmpty || type == null) continue;

      await db.addTombstone(cloudId: cloudId, type: type);
      applied++;

      // A single tombstone for either side of a transfer tombstones its pair too.
      if (type == 'transaction') {
        final dbi = await db.database;
        final transferRows = await dbi.query(
          'transactions',
          where: "cloud_id = ? AND source = 'account_transfer'",
          whereArgs: [cloudId],
          limit: 1,
        );
        Map<String, dynamic>? transferRow =
            transferRows.isEmpty ? null : Map<String, dynamic>.from(transferRows.first);
        final cloudTransactions = cloudData['transactions'] as List? ?? const [];
        if (transferRow == null) {
          for (final raw in cloudTransactions) {
            if (raw is Map && raw['cloud_id'] == cloudId &&
                raw['source'] == 'account_transfer') {
              transferRow = Map<String, dynamic>.from(raw);
              break;
            }
          }
        }
        final operationGroupId = transferRow?['operation_group_id'] as String?;
        if (operationGroupId != null && operationGroupId.isNotEmpty) {
          final partnerIds = <String>{};
          final localPartners = await dbi.query(
            'transactions',
            where: "source = 'account_transfer' AND operation_group_id = ?",
            whereArgs: [operationGroupId],
          );
          for (final partner in localPartners) {
            final partnerId = partner['cloud_id'] as String?;
            if (partnerId != null && partnerId.isNotEmpty) partnerIds.add(partnerId);
          }
          for (final raw in cloudTransactions) {
            if (raw is Map && raw['source'] == 'account_transfer' &&
                raw['operation_group_id'] == operationGroupId) {
              final partnerId = raw['cloud_id']?.toString();
              if (partnerId != null && partnerId.isNotEmpty) partnerIds.add(partnerId);
            }
          }
          for (final partnerId in partnerIds) {
            if (partnerId != cloudId) {
              await db.addTombstone(cloudId: partnerId, type: 'transaction');
              applied++;
            }
          }
        }
      }

      if (mode != 'permanent_delete') {
        debugPrint(
            '⏸️ [Sync] Deferring tombstone deletion for $cloudId (mode=$mode)');
        deferred++;
        continue;
      }

      try {
        if (type == 'customer') {
          final dbi = await db.database;
          final rows = await dbi.query('customers',
              where: 'cloud_id = ?', whereArgs: [cloudId], limit: 1);
          if (rows.isNotEmpty) {
            final localId = rows.first['id'] as int;

            // Remove allocations before deleting the customer's transactions.
            // customer_cloud_id covers synced allocations; the subquery also
            // covers legacy allocations whose customer_cloud_id was not set.
            await dbi.rawDelete('''
              DELETE FROM payment_allocations
              WHERE customer_cloud_id = ?
                 OR payment_cloud_id IN (
                   SELECT cloud_id
                   FROM transactions
                   WHERE customer_id = ?
                     AND cloud_id IS NOT NULL
                     AND cloud_id != ''
                 )
            ''', [cloudId, localId]);

            await dbi.delete('transactions',
                where: 'customer_id = ?', whereArgs: [localId]);
            await dbi.delete('customers',
                where: 'id = ?', whereArgs: [localId]);
            deletedLocal++;
          }
        } else if (type == 'transaction') {
          final dbi = await db.database;
          final rows = await dbi.query('transactions',
              where: 'cloud_id = ?', whereArgs: [cloudId], limit: 1);
          if (rows.isNotEmpty) {
            final selected = rows.first;
            final localIds = <int>{selected['id'] as int};
            if (selected['source'] == 'account_transfer') {
              final operationGroupId = selected['operation_group_id'] as String?;
              if (operationGroupId != null && operationGroupId.isNotEmpty) {
                final partnerRows = await dbi.query(
                  'transactions',
                  where: "source = 'account_transfer' AND operation_group_id = ?",
                  whereArgs: [operationGroupId],
                );
                for (final partner in partnerRows) {
                  final partnerId = partner['id'] as int?;
                  if (partnerId != null) localIds.add(partnerId);
                }
              }
            }
            for (final localId in localIds) {
              final paymentRows = await dbi.query(
                'transactions',
                columns: ['cloud_id'],
                where: 'id = ?',
                whereArgs: [localId],
                limit: 1,
              );
              final paymentCloudId = paymentRows.isEmpty
                  ? null
                  : paymentRows.first['cloud_id'] as String?;
              if (paymentCloudId != null) {
                await dbi.delete(
                  'payment_allocations',
                  where: 'payment_cloud_id = ?',
                  whereArgs: [paymentCloudId],
                );
              }
              await dbi.delete('transactions',
                  where: 'id = ?', whereArgs: [localId]);
              deletedLocal++;
            }
          }
        }
      } catch (e) {
        debugPrint('⚠️ [Sync] Apply tombstone error ($cloudId): $e');
      }
    }

    if (applied > 0) {
      debugPrint(
          '🪦 [Sync] Tombstones: applied=$applied, deleted=$deletedLocal, deferred=$deferred (mode=$mode)');
    }
  }

  static Future<Map<String, int>> _mergeCloudData(
      Map<String, dynamic> cloudData) async {
    final db = DatabaseHelper.instance;

    final cloudPrimaryId = cloudData['primary_device_id'] as String?;
    if (cloudPrimaryId != null && cloudPrimaryId.isNotEmpty) {
      final localPrimaryId = await DeviceService.getPrimaryDeviceId();
      if (localPrimaryId == null || localPrimaryId.isEmpty) {
        await DeviceService.setPrimaryDeviceId(cloudPrimaryId);
        debugPrint('👑 [Sync] Primary device set from cloud: $cloudPrimaryId');
      }
    }

    final tombstoneWatch = Stopwatch()..start();
    await _applyCloudTombstones(cloudData);
    tombstoneWatch.stop();
    await _writeSyncDiagnostic(
      'تطبيق شواهد القبور',
      tombstoneWatch.elapsedMilliseconds,
      'نجاح',
      'اكتملت معالجة شواهد القبور السحابية',
    );

    int addedCustomers = 0;
    int addedTransactions = 0;
    int updatedCustomers = 0;
    int updatedTransactions = 0;
    int restoredCustomers = 0;
    int addedLogs = 0;
    int conflicts = 0;
    int mergeErrors = 0;

    try {
      if (cloudData['accountants'] != null ||
          cloudData['devices'] != null ||
          cloudData['deleted_accountant_ids'] != null) {
        await AccountantsService.loadFromSync(cloudData);
        debugPrint('✅ [Sync] Accountants merged from cloud');
      }

      final isPrimary = await DeviceService.isPrimaryDevice();
      if (!isPrimary) {
        await _importSharedSettings(cloudData);
        await _importCodeSettings(cloudData);
      }

      final cloudCustomers = (cloudData['customers'] as List?) ?? [];
      final cloudTransactions = (cloudData['transactions'] as List?) ?? [];
      final cloudUsedCodes = (cloudData['used_codes'] as List?) ?? [];
      final cloudLogs = (cloudData['log_events'] as List?) ?? [];
      final cloudCashboxes = (cloudData['cashboxes'] as List?) ?? [];
      final cloudAllocations = (cloudData['payment_allocations'] as List?) ?? [];

      // إعدادات الصناديق تأتي من الجهاز الأساسي فقط، أما سجل التوزيع
      // فيُدمج على كل الأجهزة باستخدام allocation_id لمنع التكرار.
      if (!isPrimary) {
        final database = await db.database;
        if (cloudData['cashboxes_enabled'] is bool) {
          await db.setSetting(
            'cashboxes_enabled',
            cloudData['cashboxes_enabled'] == true ? '1' : '0',
          );
        }
        for (final raw in cloudCashboxes) {
          if (raw is! Map) continue;
          final row = Map<String, dynamic>.from(raw);
          final id = row['cashbox_id'] as String?;
          if (id == null || id.isEmpty) continue;
          row.remove('id');
          await database.insert(
            'cashboxes',
            row,
            conflictAlgorithm: ConflictAlgorithm.replace,
          );
        }
      }


      debugPrint(
          '📊 [Sync] Cloud data: ${cloudCustomers.length} customers, ${cloudTransactions.length} transactions');

      final mode = _resolveConflictMode(
        SettingsService.getBool(AppSettings.modificationAlwaysWins,
            defaultValue: false),
        SettingsService.getBool(AppSettings.permanentDeleteAlwaysWins,
            defaultValue: true),
      );

      final usedCodesWatch = Stopwatch()..start();
      for (final uc in cloudUsedCodes) {
        final code = uc['code'] as String?;
        final type = uc['type'] as String?;
        if (code == null || type == null) continue;
        final exists = await db.codeExists(code);
        if (!exists) await db.addUsedCode(code: code, type: type);
      }

      usedCodesWatch.stop();
      await _writeSyncDiagnostic(
        'دمج رموز العمليات',
        usedCodesWatch.elapsedMilliseconds,
        'نجاح',
        'عدد الرموز السحابية: ${cloudUsedCodes.length}',
      );

      final Map<int, int> cloudIdToLocalId = {};

      final customersWatch = Stopwatch()..start();
      for (final cc in cloudCustomers) {
        final cloudId = cc['cloud_id'] as String?;
        final cloudName = cc['name'] as String? ?? '';

        if (cloudId != null && cloudId.isNotEmpty) {
          if (mode == 'permanent_delete' &&
              await db.hasTombstone(cloudId)) {
            continue;
          }
        }

        if (cloudId == null || cloudId.isEmpty) {
          final cloudCreated = cc['created_at'] as String? ?? '';
          final localId =
              await db.findCustomerIdByNameAndDate(cloudName, cloudCreated);
          if (localId != null) {
            final oldCloudId = cc['id'] as int?;
            if (oldCloudId != null) cloudIdToLocalId[oldCloudId] = localId;
          }
          continue;
        }

        final localRows = await db.database.then((d) => d.query('customers',
            where: 'cloud_id = ?', whereArgs: [cloudId], limit: 1));

        final oldCloudId = cc['id'] as int?;

        if (localRows.isEmpty) {
          if (mode != 'permanent_delete' &&
              await db.hasTombstone(cloudId)) {
            final cloudPerm = cc['is_permanently_deleted'] == 1;
            if (cloudPerm) {
              continue;
            }
          }

          final newMap = Map<String, dynamic>.from(cc);
          newMap.remove('id');
          final newId = await db.insertCustomerRaw(newMap);
          addedCustomers++;
          if (oldCloudId != null) cloudIdToLocalId[oldCloudId] = newId;

          if (SettingsService.getBool(AppSettings.logRemoteActivity)) {
            await _logRemoteActivity(
              item: 'حساب "$cloudName"',
              action: 'إضافة من جهاز آخر',
              by: cc['created_by'] as String?,
            );
          }
        } else {
          final localId = localRows.first['id'] as int;
          if (oldCloudId != null) cloudIdToLocalId[oldCloudId] = localId;

          final resolution = await _resolveCustomerConflict(
            localRow: localRows.first,
            cloudRow: cc,
          );

          if (resolution.action == 'updated') {
            updatedCustomers++;
          } else if (resolution.action == 'restored') {
            restoredCustomers++;
          } else if (resolution.action == 'conflict') {
            conflicts++;
          }
        }
      }

      customersWatch.stop();
      await _writeSyncDiagnostic(
        'دمج الحسابات',
        customersWatch.elapsedMilliseconds,
        'نجاح',
        'عدد الحسابات السحابية التي تمت مراجعتها: ${cloudCustomers.length}',
      );

      final transactionsWatch = Stopwatch()..start();
      for (final ct in cloudTransactions) {
        final cloudId = ct['cloud_id'] as String?;
        final cloudCustomerId = ct['customer_id'] as int?;

        if (cloudCustomerId == null) continue;

        if (cloudId != null && cloudId.isNotEmpty) {
          if (mode == 'permanent_delete' &&
              await db.hasTombstone(cloudId)) {
            continue;
          }
        }

        final localCustomerId = cloudIdToLocalId[cloudCustomerId];
        if (localCustomerId == null) continue;

        if (cloudId == null || cloudId.isEmpty) {
          final amount = (ct['amount'] as num?)?.toDouble() ?? 0;
          final type = ct['type'] as String? ?? 'debt';
          final createdAt = ct['created_at'] as String? ?? '';

          final exists = await db.transactionExists(
            customerId: localCustomerId,
            amount: amount,
            type: type,
            createdAt: createdAt,
          );
          if (!exists) {
            final newMap = Map<String, dynamic>.from(ct);
            newMap.remove('id');
            newMap['customer_id'] = localCustomerId;
            await db.insertTransactionRaw(newMap);
            addedTransactions++;
          }
          continue;
        }

        final localRows = await db.database.then((d) => d.query('transactions',
            where: 'cloud_id = ?', whereArgs: [cloudId], limit: 1));

        if (localRows.isEmpty) {
          if (mode != 'permanent_delete' &&
              await db.hasTombstone(cloudId)) {
            continue;
          }

          final newMap = Map<String, dynamic>.from(ct);
          newMap.remove('id');
          newMap['customer_id'] = localCustomerId;
          await db.insertTransactionRaw(newMap);
          addedTransactions++;

          if (SettingsService.getBool(AppSettings.logRemoteActivity)) {
            await _logRemoteActivity(
              item:
                  'عملية بمبلغ ${(ct['amount'] as num).toStringAsFixed(0)}',
              action: 'إضافة من جهاز آخر',
              by: ct['accountant'] as String?,
            );
          }
        } else {
          final resolution = await _resolveTransactionConflict(
            localRow: localRows.first,
            cloudRow: ct,
          );

          if (resolution.action == 'updated') {
            updatedTransactions++;
          } else if (resolution.action == 'conflict') {
            conflicts++;
          } else if (resolution.action == 'restored') {
            conflicts++;
          }
        }
      }

      transactionsWatch.stop();
      await _writeSyncDiagnostic(
        'دمج العمليات',
        transactionsWatch.elapsedMilliseconds,
        'نجاح',
        'عدد العمليات السحابية التي تمت مراجعتها: ${cloudTransactions.length}',
      );


      // استيراد مجموعات التوزيع كوحدة واحدة؛ يمنع جمع توزيعين متزامنين للدفعة نفسها.
      final allocationsDb = await db.database;
      final cloudGroups = <String, List<Map<String, dynamic>>>{};
      for (final raw in cloudAllocations) {
        if (raw is! Map) continue;
        final row = Map<String, dynamic>.from(raw);
        final paymentId = row['payment_cloud_id'] as String?;
        if (paymentId == null || paymentId.isEmpty) continue;
        row['allocation_group_id'] ??= 'legacy-group-$paymentId';
        row['group_updated_at'] ??= row['updated_at'];
        cloudGroups.putIfAbsent(paymentId, () => []).add(row);
      }
      for (final entry in cloudGroups.entries) {
        final paymentId = entry.key;
        final paymentExists = await allocationsDb.query('transactions',
          columns: ['id'], where: 'cloud_id=?', whereArgs: [paymentId], limit: 1);
        if (paymentExists.isEmpty) continue;
        final cloudRows = entry.value;
        cloudRows.sort((a,b) {
          final at = DateTime.tryParse(a['group_updated_at']?.toString() ?? '') ?? DateTime(2000);
          final bt = DateTime.tryParse(b['group_updated_at']?.toString() ?? '') ?? DateTime(2000);
          final cmp = at.compareTo(bt);
          if (cmp != 0) return cmp;
          return (a['allocation_group_id']?.toString() ?? '').compareTo(b['allocation_group_id']?.toString() ?? '');
        });
        final cloudWinner = cloudRows.last;
        final cloudTime = DateTime.tryParse(cloudWinner['group_updated_at']?.toString() ?? '') ?? DateTime(2000);
        final cloudGroupId = cloudWinner['allocation_group_id']?.toString() ?? '';
        final localRows = await allocationsDb.query('payment_allocations',
          where: 'payment_cloud_id=?', whereArgs: [paymentId]);
        DateTime localTime = DateTime(2000);
        String localGroupId = '';
        for (final row in localRows) {
          final time = DateTime.tryParse(row['group_updated_at']?.toString() ?? row['updated_at']?.toString() ?? '') ?? DateTime(2000);
          final group = row['allocation_group_id']?.toString() ?? 'legacy-group-$paymentId';
          if (time.isAfter(localTime) || (time.isAtSameMomentAs(localTime) && group.compareTo(localGroupId) > 0)) {
            localTime = time; localGroupId = group;
          }
        }
        final cloudWins = localRows.isEmpty || cloudTime.isAfter(localTime) ||
          (cloudTime.isAtSameMomentAs(localTime) && cloudGroupId.compareTo(localGroupId) > 0);
        if (!cloudWins) continue;
        await allocationsDb.transaction((txn) async {
          await txn.delete('payment_allocations', where: 'payment_cloud_id=?', whereArgs: [paymentId]);
          for (final rawRow in cloudRows.where((r) => (r['allocation_group_id']?.toString() ?? '') == cloudGroupId)) {
            final row = Map<String,dynamic>.from(rawRow)..remove('id');
            await txn.insert('payment_allocations', row, conflictAlgorithm: ConflictAlgorithm.replace);
          }
        });
      }

      final logsWatch = Stopwatch()..start();
      if (SettingsService.getBool(AppSettings.syncLogs)) {
        // Preserve the existing duplicate rule:
        // - with accountant: match action + created_at + accountant
        // - without accountant: match action + created_at regardless of accountant
        // Read local keys once instead of issuing a SELECT for every cloud row.
        final localLogRows = await db.getLogEventSyncKeys();
        final localBaseKeys = <String>{};
        final localAccountantKeys = <String>{};

        String baseKey(String action, String createdAt) =>
            '$action\u0000$createdAt';
        String accountantKey(
          String action,
          String createdAt,
          String accountant,
        ) =>
            '${baseKey(action, createdAt)}\u0000$accountant';

        for (final row in localLogRows) {
          final action = row['action'] as String? ?? '';
          final createdAt = row['created_at'] as String? ?? '';
          if (action.isEmpty || createdAt.isEmpty) continue;
          localBaseKeys.add(baseKey(action, createdAt));
          final accountant = row['accountant'] as String?;
          if (accountant != null && accountant.isNotEmpty) {
            localAccountantKeys.add(
              accountantKey(action, createdAt, accountant),
            );
          }
        }

        final rowsToInsert = <Map<String, dynamic>>[];
        for (final cl in cloudLogs) {
          final cloudRow = Map<String, dynamic>.from(cl);
          if (_isSyncDiagnosticLog(cloudRow)) continue;

          final action = cloudRow['action'] as String? ?? '';
          final createdAt = cloudRow['created_at'] as String? ?? '';
          if (action.isEmpty || createdAt.isEmpty) continue;

          final accountant = cloudRow['accountant'] as String?;
          final hasAccountant =
              accountant != null && accountant.isNotEmpty;
          final exists = hasAccountant
              ? localAccountantKeys.contains(
                  accountantKey(action, createdAt, accountant),
                )
              : localBaseKeys.contains(baseKey(action, createdAt));

          if (exists) continue;

          cloudRow.remove('id');
          rowsToInsert.add(cloudRow);

          // Update in-memory keys immediately to suppress duplicates within
          // the same cloud snapshot, just as the previous insert-then-query did.
          localBaseKeys.add(baseKey(action, createdAt));
          if (hasAccountant) {
            localAccountantKeys.add(
              accountantKey(action, createdAt, accountant),
            );
          }
        }

        addedLogs = await db.insertLogEventsRawBatch(rowsToInsert);
      }

      logsWatch.stop();
      await _writeSyncDiagnostic(
        'دمج سجل الأحداث',
        logsWatch.elapsedMilliseconds,
        'نجاح',
        'عدد أحداث السجل السحابية: ${cloudLogs.length}',
      );

      debugPrint(
          '✅ [Sync] Merged: +$addedCustomers customers, ~$updatedCustomers updated, ~$restoredCustomers restored, +$addedTransactions transactions, ~$updatedTransactions updated, +$addedLogs logs, $conflicts conflicts (mode=$mode)');
    } catch (e) {
      debugPrint('❌ [Sync] Merge error: $e');
      await LoggerService.logSyncError('خطأ في الدمج: $e');
      mergeErrors = 1;
    }

    return {
      'customers_added': addedCustomers,
      'customers_updated': updatedCustomers,
      'customers_restored': restoredCustomers,
      'transactions_added': addedTransactions,
      'transactions_updated': updatedTransactions,
      'logs_added': addedLogs,
      'conflicts': conflicts,
      'error': mergeErrors,
    };
  }

  static Future<void> _importSharedSettings(Map<String, dynamic> data) async {
    final settingsMap = data['settings'] as Map<String, dynamic>?;
    if (settingsMap == null) return;

    _isImportingSettings = true;
    try {
      final cloudDesignSync = settingsMap[AppSettings.syncCustomerScreenDesign] == true;
      for (final entry in settingsMap.entries) {
        if (entry.key == KeywordsService.syncKey &&
            entry.value is String) {
          try {
            await KeywordsService.importSerializedConfiguration(
              entry.value as String,
            );
          } catch (e) {
            debugPrint('⚠️ Import voice keywords: $e');
          }
          continue;
        }
        if (entry.key == WhatsAppTemplateService.syncKey &&
            entry.value is String) {
          try {
            await WhatsAppTemplateService.importSerializedConfiguration(
              entry.value as String,
            );
          } catch (e) {
            debugPrint('⚠️ Import WhatsApp templates: $e');
          }
          continue;
        }
        if (entry.key == AppSettings.customerScreenDesign && !cloudDesignSync) {
          continue;
        }
        if (AppSettings.sharedSettings.contains(entry.key)) {
          try {
            await SettingsService.set(entry.key, entry.value);
          } catch (e) {
            debugPrint('⚠️ Import setting ${entry.key}: $e');
          }
        }
      }
      debugPrint('✅ [Sync] Imported shared settings');
    } finally {
      _isImportingSettings = false;
    }
  }

  static Future<void> _importCodeSettings(Map<String, dynamic> data) async {
    final codeMap = data['code_settings'] as Map<String, dynamic>?;
    if (codeMap == null) return;

    _isImportingSettings = true;
    try {
      if (codeMap['debt_prefix'] is String) {
        await CodeService.setDebtPrefix(codeMap['debt_prefix'] as String);
      }
      if (codeMap['payment_prefix'] is String) {
        await CodeService.setPaymentPrefix(codeMap['payment_prefix'] as String);
      }
      if (codeMap['return_prefix'] is String) {
        await CodeService.setReturnPrefix(codeMap['return_prefix'] as String);
      }
      if (codeMap['digits'] is int) {
        await CodeService.setDigits(codeMap['digits'] as int);
      }
      if (codeMap['mode'] is String) {
        await CodeService.setMode(codeMap['mode'] as String);
      }
      if (codeMap['enabled'] is bool) {
        await CodeService.setEnabled(codeMap['enabled'] as bool);
      }

      if (codeMap['code_include_accountant'] is bool) {
        await SettingsService.setBool(
            AppSettings.codeIncludeAccountant,
            codeMap['code_include_accountant'] as bool);
      }
      if (codeMap['code_accountant_position'] is String) {
        await SettingsService.setString(
            AppSettings.codeAccountantPosition,
            codeMap['code_accountant_position'] as String);
      }
      if (codeMap['code_accountant_separator'] is String) {
        await SettingsService.setString(
            AppSettings.codeAccountantSeparator,
            codeMap['code_accountant_separator'] as String);
      }

      debugPrint('✅ [Sync] Imported code settings');
    } catch (e) {
      debugPrint('⚠️ Import code settings: $e');
    } finally {
      _isImportingSettings = false;
    }
  }

  static String _resolveConflictMode(
      bool modificationAlwaysWins, bool permanentDeleteAlwaysWins) {
    if (permanentDeleteAlwaysWins && modificationAlwaysWins) {
      debugPrint(
          '⚠️ [Sync] Both modes enabled — falling back to "permanent delete wins" for safety');
      return 'permanent_delete';
    }
    if (permanentDeleteAlwaysWins) return 'permanent_delete';
    if (modificationAlwaysWins) return 'modification';
    return 'default';
  }

  static Future<void> _notifyRestoration({
    required String type,
    required String name,
    String? code,
    double? amount,
    String? customerName,
    required String reason,
  }) async {
    try {
      final String title;
      final String body;

      if (type == 'customer') {
        title = '🔄 استعادة حساب';
        body = 'تم استعادة حساب "$name"\nالسبب: $reason';
      } else {
        final codeStr = (code != null && code.isNotEmpty) ? ' برقم $code' : '';
        final amtStr = (amount != null)
            ? ' بمبلغ ${amount.toStringAsFixed(0)}'
            : '';
        final custStr = (customerName != null && customerName.isNotEmpty)
            ? ' على الحساب "$customerName"'
            : '';
        title = '🔄 استعادة عملية';
        body = 'تم استعادة عملية$codeStr$amtStr$custStr\nالسبب: $reason';
      }

      await NotificationService.show(title, body);

      await LoggerService.log(
        action: title,
        description: body,
        level: LogLevel.warning,
        category: LogCategory.sync,
        needsAck: true,
        metadata: {
          'type': type,
          'restored_item': name,
          'code': code,
          'amount': amount,
          'customer_name': customerName,
          'reason': reason,
        },
      );
    } catch (e) {
      debugPrint('❌ [Sync] _notifyRestoration error: $e');
    }
  }

  static Future<_ResolutionResult> _resolveCustomerConflict({
    required Map<String, dynamic> localRow,
    required Map<String, dynamic> cloudRow,
  }) async {
    final db = DatabaseHelper.instance;
    final localId = localRow['id'] as int;
    final name = localRow['name'] as String? ?? '';

    final localPerm = localRow['is_permanently_deleted'] == 1;
    final cloudPerm = cloudRow['is_permanently_deleted'] == 1;

    final mode = _resolveConflictMode(
      SettingsService.getBool(AppSettings.modificationAlwaysWins,
          defaultValue: false),
      SettingsService.getBool(AppSettings.permanentDeleteAlwaysWins,
          defaultValue: true),
    );

    if (localPerm != cloudPerm) {
      final deletedRow = localPerm ? localRow : cloudRow;
      final activeRow = localPerm ? cloudRow : localRow;
      final deletedIsLocal = localPerm;

      final activeTime = DateTime.tryParse(
            activeRow['updated_at'] as String? ??
                activeRow['created_at'] as String? ??
                '',
          ) ??
          DateTime(2000);
      final deletedTime = DateTime.tryParse(
            deletedRow['deleted_at'] as String? ??
                deletedRow['updated_at'] as String? ??
                '',
          ) ??
          DateTime(2000);

      final isActiveNewer = activeTime.isAfter(deletedTime);
      final activeName = activeRow['name'] as String? ?? '';
      final deletedName = deletedRow['name'] as String? ?? '';
      final nameChanged = activeName != deletedName;

      if (mode == 'modification') {
        if (deletedIsLocal) {
          await db.restoreCustomerWithCloudFields(
            localId: localId,
            cloudRow: cloudRow,
            by: 'المزامنة (التعديل يفوز دائماً)',
          );
          await _notifyRestoration(
            type: 'customer',
            name: name,
            reason: 'إعداد "التعديل يفوز دائماً" مفعّل',
          );
          return _ResolutionResult('restored');
        } else {
          await _notifyRestoration(
            type: 'customer',
            name: name,
            reason: 'إعداد "التعديل يفوز دائماً" مفعّل',
          );
          return _ResolutionResult('no_change');
        }
      }

      if (mode == 'permanent_delete') {
        if (deletedIsLocal) {
          return _ResolutionResult('no_change');
        } else {
          final now = DateTime.now().toIso8601String();
          await db.updateCustomerFields(localId, {
            'is_deleted': 1,
            'is_permanently_deleted': 1,
            'deleted_at': cloudRow['deleted_at'] ?? now,
            'deleted_by': cloudRow['deleted_by'] ?? 'المزامنة',
            'updated_at': now,
          });
          await _logDeletionConflict(
            item: 'حساب "$name"',
            deletedBy: cloudRow['deleted_by'] as String?,
            deletedAt: cloudRow['deleted_at'] as String?,
            restoredBy: 'لا — الحذف النهائي نهائي',
            reason: 'حذف نهائي سحابي يفوز دائماً',
          );
          return _ResolutionResult('conflict');
        }
      }

      if (deletedIsLocal) {
        if (nameChanged && isActiveNewer) {
          await db.restoreCustomerWithCloudFields(
            localId: localId,
            cloudRow: cloudRow,
            by: 'المزامنة',
          );
          await _notifyRestoration(
            type: 'customer',
            name: name,
            reason: 'تعديل أحدث لاسم الحساب',
          );
          return _ResolutionResult('restored');
        }
        return _ResolutionResult('no_change');
      } else {
        if (nameChanged && isActiveNewer) {
          await _notifyRestoration(
            type: 'customer',
            name: name,
            reason: 'تعديل أحدث لاسم الحساب',
          );
          return _ResolutionResult('no_change');
        }
        final now = DateTime.now().toIso8601String();
        await db.updateCustomerFields(localId, {
          'is_deleted': 1,
          'is_permanently_deleted': 1,
          'deleted_at': cloudRow['deleted_at'] ?? now,
          'deleted_by': cloudRow['deleted_by'] ?? 'المزامنة',
          'updated_at': now,
        });
        await _logDeletionConflict(
          item: 'حساب "$name"',
          deletedBy: cloudRow['deleted_by'] as String?,
          deletedAt: cloudRow['deleted_at'] as String?,
          restoredBy: 'لا — الحذف النهائي يفوز',
          reason: nameChanged
              ? 'الحذف السحابي أحدث من تعديل الاسم'
              : 'تعديل حديث لكنه ليس على الاسم',
        );
        return _ResolutionResult('conflict');
      }
    }

    final localDeleted = localRow['is_deleted'] == 1;
    final cloudDeleted = cloudRow['is_deleted'] == 1;

    final localUpdatedAt = localRow['updated_at'] as String? ??
        localRow['created_at'] as String? ??
        '';
    final cloudUpdatedAt = cloudRow['updated_at'] as String? ??
        cloudRow['created_at'] as String? ??
        '';

    final localTime = DateTime.tryParse(localUpdatedAt) ?? DateTime(2000);
    final cloudTime = DateTime.tryParse(cloudUpdatedAt) ?? DateTime(2000);

    if (localUpdatedAt == cloudUpdatedAt && localDeleted == cloudDeleted) {
      return _ResolutionResult('no_change');
    }

    if (localDeleted != cloudDeleted) {
      if (localDeleted && !cloudDeleted) {
        final localDelTime =
            DateTime.tryParse(localRow['deleted_at'] as String? ?? '') ??
                localTime;
        if (cloudTime.isAfter(localDelTime)) {
          await db.restoreCustomerWithCloudFields(
            localId: localId,
            cloudRow: cloudRow,
            by: 'المزامنة',
          );
          await _notifyRestoration(
            type: 'customer',
            name: name,
            reason: 'تعديل سحابي أحدث من الحذف الناعم',
          );
          return _ResolutionResult('restored');
        }
        return _ResolutionResult('no_change');
      }

      if (!localDeleted && cloudDeleted) {
        final cloudDelTime =
            DateTime.tryParse(cloudRow['deleted_at'] as String? ?? '') ??
                cloudTime;
        if (cloudDelTime.isAfter(localTime)) {
          await db.softDeleteCustomer(localId, by: 'المزامنة');
          await _logDeletionConflict(
            item: 'حساب "$name"',
            deletedBy: cloudRow['deleted_by'] as String?,
            deletedAt: cloudRow['deleted_at'] as String?,
            restoredBy: 'المزامنة',
            reason: 'حذف ناعم سحابي أحدث من آخر تعديل محلي',
          );
          return _ResolutionResult('conflict');
        }
        return _ResolutionResult('no_change');
      }
    }

    if (localUpdatedAt != cloudUpdatedAt) {
      final localIsNewer = localTime.isAfter(cloudTime);
      if (localIsNewer) return _ResolutionResult('no_change');

      final changedFields = <String>[];
      final updateData = <String, dynamic>{};

      final fields = [
        'name',
        'phone',
        'account_type',
        'note',
        'photo_path',
        'category',
        'max_balance',
        'is_active',
      ];

      for (final f in fields) {
        if (localRow[f] != cloudRow[f]) {
          updateData[f] = cloudRow[f];
          changedFields.add(f);
        }
      }

      if (updateData.isNotEmpty) {
        updateData['updated_at'] = cloudUpdatedAt;
        updateData['updated_by'] = cloudRow['updated_by'];
        await db.updateCustomerFields(localId, updateData);
        await _logFieldConflict(
          item: 'حساب "$name"',
          fields: changedFields,
          localUpdatedAt: localUpdatedAt,
          cloudUpdatedAt: cloudUpdatedAt,
          by: cloudRow['updated_by'] as String?,
        );
        return _ResolutionResult('conflict');
      }
    }

    return _ResolutionResult('no_change');
  }

  static Future<_ResolutionResult> _resolveTransactionConflict({
    required Map<String, dynamic> localRow,
    required Map<String, dynamic> cloudRow,
  }) async {
    final db = DatabaseHelper.instance;
    final localId = localRow['id'] as int;

    final localDeleted = localRow['is_deleted'] == 1;
    final cloudDeleted = cloudRow['is_deleted'] == 1;

    final localUpdatedAt = localRow['updated_at'] as String? ??
        localRow['created_at'] as String? ??
        '';
    final cloudUpdatedAt = cloudRow['updated_at'] as String? ??
        cloudRow['created_at'] as String? ??
        '';

    final localTime = DateTime.tryParse(localUpdatedAt) ?? DateTime(2000);
    final cloudTime = DateTime.tryParse(cloudUpdatedAt) ?? DateTime(2000);

    final code = localRow['code'] as String? ?? '';
    final amount = (localRow['amount'] as num?)?.toDouble() ?? 0;
    final customerName = cloudRow['customer_name'] as String? ??
        localRow['customer_name'] as String?;

    final mode = _resolveConflictMode(
      SettingsService.getBool(AppSettings.modificationAlwaysWins,
          defaultValue: false),
      SettingsService.getBool(AppSettings.permanentDeleteAlwaysWins,
          defaultValue: true),
    );

    if (localDeleted != cloudDeleted) {
      final deletedRow = localDeleted ? localRow : cloudRow;
      final activeRow = localDeleted ? cloudRow : localRow;
      final deletedIsLocal = localDeleted;

      final activeTime = DateTime.tryParse(
            activeRow['updated_at'] as String? ??
                activeRow['created_at'] as String? ??
                '',
          ) ??
          DateTime(2000);
      final deletedTime = DateTime.tryParse(
            deletedRow['deleted_at'] as String? ??
                deletedRow['updated_at'] as String? ??
                '',
          ) ??
          DateTime(2000);

      final isActiveNewer = activeTime.isAfter(deletedTime);

      if (mode == 'modification') {
        if (deletedIsLocal) {
          await db.restoreTransactionWithCloudFields(
            localId: localId,
            cloudRow: cloudRow,
            by: 'المزامنة (التعديل يفوز دائماً)',
          );
          await _notifyRestoration(
            type: 'transaction',
            name: code,
            code: code,
            amount: amount,
            customerName: customerName,
            reason: 'إعداد "التعديل يفوز دائماً" مفعّل',
          );
          return _ResolutionResult('restored');
        } else {
          await _notifyRestoration(
            type: 'transaction',
            name: code,
            code: code,
            amount: amount,
            customerName: customerName,
            reason: 'إعداد "التعديل يفوز دائماً" مفعّل',
          );
          return _ResolutionResult('no_change');
        }
      }

      if (mode == 'permanent_delete') {
        if (deletedIsLocal) {
          return _ResolutionResult('no_change');
        } else {
          await db.softDeleteTransaction(localId, by: 'المزامنة');
          await _logDeletionConflict(
            item:
                'عملية ${code.isNotEmpty ? "($code)" : ""} بمبلغ ${amount.toStringAsFixed(0)}',
            deletedBy: cloudRow['deleted_by'] as String?,
            deletedAt: cloudRow['deleted_at'] as String?,
            restoredBy: 'لا — الحذف النهائي نهائي',
            reason: 'حذف سحابي يفوز دائماً',
          );
          return _ResolutionResult('conflict');
        }
      }

      if (deletedIsLocal) {
        if (isActiveNewer) {
          await db.restoreTransactionWithCloudFields(
            localId: localId,
            cloudRow: cloudRow,
            by: 'المزامنة',
          );
          await _notifyRestoration(
            type: 'transaction',
            name: code,
            code: code,
            amount: amount,
            customerName: customerName,
            reason: 'تعديل أحدث على العملية',
          );
          return _ResolutionResult('restored');
        }
        return _ResolutionResult('no_change');
      } else {
        if (isActiveNewer) {
          await _notifyRestoration(
            type: 'transaction',
            name: code,
            code: code,
            amount: amount,
            customerName: customerName,
            reason: 'تعديل أحدث على العملية',
          );
          return _ResolutionResult('no_change');
        }
        await db.softDeleteTransaction(localId, by: 'المزامنة');
        await _logDeletionConflict(
          item:
              'عملية ${code.isNotEmpty ? "($code)" : ""} بمبلغ ${amount.toStringAsFixed(0)}',
          deletedBy: cloudRow['deleted_by'] as String?,
          deletedAt: cloudRow['deleted_at'] as String?,
          restoredBy: 'لا — الحذف أحدث',
          reason: 'الحذف السحابي أحدث من التعديل المحلي',
        );
        return _ResolutionResult('conflict');
      }
    }

    if (localUpdatedAt == cloudUpdatedAt) {
      return _ResolutionResult('no_change');
    }

    final localIsNewer = localTime.isAfter(cloudTime);
    if (localIsNewer) return _ResolutionResult('no_change');

    final changedFields = <String>[];
    final updateData = <String, dynamic>{};

    final fields = ['amount', 'items', 'type', 'currency', 'cashbox_id', 'original_transaction_cloud_id'];
    for (final f in fields) {
      if (localRow[f] != cloudRow[f]) {
        updateData[f] = cloudRow[f];
        changedFields.add(f);
      }
    }

    if (updateData.isNotEmpty) {
      updateData['updated_at'] = cloudUpdatedAt;
      updateData['updated_by'] = cloudRow['updated_by'];
      updateData['last_modified_by'] = cloudRow['last_modified_by'];
      updateData['last_modified_from'] = cloudRow['last_modified_from'];
      await db.updateTransactionFields(localId, updateData);
      await _logFieldConflict(
        item: 'عملية ${code.isNotEmpty ? "($code)" : ""}',
        fields: changedFields,
        localUpdatedAt: localUpdatedAt,
        cloudUpdatedAt: cloudUpdatedAt,
        by: cloudRow['last_modified_by'] as String? ??
            cloudRow['updated_by'] as String?,
      );
      return _ResolutionResult('conflict');
    }

    return _ResolutionResult('no_change');
  }

  static Future<void> _logRemoteActivity({
    required String item,
    required String action,
    String? by,
  }) async {
    try {
      await LoggerService.log(
        action: '📡 $action',
        description: '$item — بواسطة ${by ?? "محاسب آخر"}',
        level: LogLevel.info,
        category: LogCategory.sync,
        needsAck: false,
      );
    } catch (_) {}
  }

  static Future<void> _logDeletionConflict({
    required String item,
    String? deletedBy,
    String? deletedAt,
    String? restoredBy,
    String? reason,
  }) async {
    try {
      final desc = StringBuffer();
      desc.write('$item\n');
      if (deletedBy != null) desc.write('حذفه: $deletedBy\n');
      if (deletedAt != null) {
        final dt = DateTime.tryParse(deletedAt);
        if (dt != null) desc.write('وقت الحذف: ${_fmtDt(dt)}\n');
      }
      if (restoredBy != null) desc.write('أعاد: $restoredBy\n');
      if (reason != null) desc.write('السبب: $reason');

      await LoggerService.log(
        action: '⚠️ تعارض حذف — تم حلّه',
        description: desc.toString(),
        level: LogLevel.warning,
        category: LogCategory.sync,
        needsAck: true,
        metadata: {
          'item': item,
          'deleted_by': deletedBy,
          'deleted_at': deletedAt,
          'restored_by': restoredBy,
          'reason': reason,
          'type': 'deletion_conflict',
        },
      );
    } catch (_) {}
  }

  static Future<void> _logFieldConflict({
    required String item,
    required List<String> fields,
    required String localUpdatedAt,
    required String cloudUpdatedAt,
    String? by,
  }) async {
    try {
      final fieldNames = fields.map(_fieldNameAr).join('، ');

      final desc = StringBuffer();
      desc.write('$item\n');
      desc.write('الحقول المتعارضة: $fieldNames\n');
      desc.write('آخر تعديل محلي: ${_fmtIso(localUpdatedAt)}\n');
      desc.write('آخر تعديل سحابي: ${_fmtIso(cloudUpdatedAt)}\n');
      if (by != null) desc.write('بواسطة: $by\n');
      desc.write('✅ تم الاحتفاظ بالأحدث');

      await LoggerService.log(
        action: '⚠️ تعارض تعديل — الأحدث فاز',
        description: desc.toString(),
        level: LogLevel.warning,
        category: LogCategory.sync,
        needsAck: true,
        metadata: {
          'item': item,
          'fields': fields,
          'local_updated_at': localUpdatedAt,
          'cloud_updated_at': cloudUpdatedAt,
          'by': by,
          'type': 'field_conflict',
        },
      );
    } catch (_) {}
  }

  static String _fieldNameAr(String field) {
    const map = {
      'name': 'الاسم',
      'phone': 'الهاتف',
      'account_type': 'نوع الحساب',
      'note': 'ملاحظة',
      'photo_path': 'الصورة',
      'category': 'التصنيف',
      'max_balance': 'الحد الأقصى',
      'is_active': 'الحالة',
      'amount': 'المبلغ',
      'items': 'الأصناف',
      'type': 'نوع العملية',
      'currency': 'العملة',
    };
    return map[field] ?? field;
  }

  static String _fmtIso(String iso) {
    final dt = DateTime.tryParse(iso);
    if (dt == null) return iso;
    return _fmtDt(dt);
  }

  static String _fmtDt(DateTime dt) {
    return '${dt.year}/${dt.month.toString().padLeft(2, '0')}/${dt.day.toString().padLeft(2, '0')} '
        '${dt.hour.toString().padLeft(2, '0')}:${dt.minute.toString().padLeft(2, '0')}';
  }

  static Future<void> _ensureCloudIds() async {
    try {
      final db = await DatabaseHelper.instance.database;

      final customers = await db.query(
        'customers',
        where: 'cloud_id IS NULL OR cloud_id = ?',
        whereArgs: [''],
      );
      for (final row in customers) {
        await db.update(
          'customers',
          {'cloud_id': const Uuid().v4()},
          where: 'id = ?',
          whereArgs: [row['id']],
        );
      }

      final transactions = await db.query(
        'transactions',
        where: 'cloud_id IS NULL OR cloud_id = ?',
        whereArgs: [''],
      );
      for (final row in transactions) {
        final transactionId = row['id'] as int;
        final cloudId = const Uuid().v4();
        await db.update(
          'transactions',
          {'cloud_id': cloudId},
          where: 'id = ?',
          whereArgs: [transactionId],
        );

        // Migration v18 may have created a legacy allocation reference before
        // this transaction received its first cloud_id. Keep that reference
        // aligned so the allocation follows the transaction during sync.
        await db.update(
          'payment_allocations',
          {'payment_cloud_id': cloudId},
          where: 'payment_cloud_id = ?',
          whereArgs: ['legacy-$transactionId'],
        );
      }

      // Backfill stable customer cloud IDs into allocations created before
      // the first sync, when the customer did not yet have a cloud_id.
      await db.rawUpdate('''
        UPDATE payment_allocations
        SET customer_cloud_id = (
          SELECT c.cloud_id
          FROM transactions t
          INNER JOIN customers c ON c.id = t.customer_id
          WHERE t.cloud_id = payment_allocations.payment_cloud_id
          LIMIT 1
        )
        WHERE customer_cloud_id IS NULL OR customer_cloud_id = ''
      ''');
    } catch (e) {
      debugPrint('⚠️ [Sync] _ensureCloudIds error: $e');
    }
  }

  static Future<bool> _uploadCurrentState() async {
    try {
      await _ensureCloudIds();

      final db = DatabaseHelper.instance;
      final customers = await db.allCustomersRaw();
      final transactions = await db.allTransactionsRaw();
      final usedCodes = await db.allUsedCodesRaw();
      final database = await db.database;
      final cashboxes = await database.query('cashboxes');
      final paymentAllocations = await database.query('payment_allocations');
      final cashboxesEnabled = (await db.getSetting('cashboxes_enabled')) == '1';
      final logEvents = (await db.allLogEventsRaw())
          .where((event) => !_isSyncDiagnosticLog(event))
          .toList();

      final accountantsData = AccountantsService.getForSync();

      final primaryDeviceId = await DeviceService.getPrimaryDeviceId();

      final tombstones = SettingsService.getBool(
        AppSettings.syncDeletedBin,
        defaultValue: true,
      )
          ? await db.allTombstonesRaw()
          : <Map<String, dynamic>>[];

      debugPrint(
          '📤 [Sync] Uploading: ${customers.length} customers, ${transactions.length} transactions');

      final Map<String, dynamic> sharedSettingsMap = {};
      for (final key in AppSettings.sharedSettings) {
        if (key == AppSettings.customerScreenDesign &&
            !SettingsService.getBool(AppSettings.syncCustomerScreenDesign)) {
          continue;
        }
        final def = AppSettings.defaults[key];
        if (def is bool) {
          sharedSettingsMap[key] = SettingsService.getBool(key);
        } else if (def is int) {
          sharedSettingsMap[key] = SettingsService.getInt(key);
        } else if (def is double) {
          sharedSettingsMap[key] = SettingsService.getDouble(key);
        } else if (def is String) {
          sharedSettingsMap[key] = SettingsService.getString(key);
        }
      }

      sharedSettingsMap[WhatsAppTemplateService.syncKey] =
          await WhatsAppTemplateService.getSerializedConfiguration();
      sharedSettingsMap[KeywordsService.syncKey] =
          KeywordsService.exportSerializedConfiguration();

      final codeSettingsMap = {
        'debt_prefix': await CodeService.getDebtPrefix(),
        'payment_prefix': await CodeService.getPaymentPrefix(),
        'return_prefix': await CodeService.getReturnPrefix(),
        'digits': await CodeService.getDigits(),
        'mode': await CodeService.getMode(),
        'enabled': await CodeService.isEnabled(),
        'code_include_accountant': SettingsService.getBool(
            AppSettings.codeIncludeAccountant,
            defaultValue: false),
        'code_accountant_position': SettingsService.getString(
            AppSettings.codeAccountantPosition,
            defaultValue: 'suffix'),
        'code_accountant_separator': SettingsService.getString(
            AppSettings.codeAccountantSeparator,
            defaultValue: ''),
      };

      final data = {
        'app': 'debt_voice_app',
        'version': 11,
        'created_at': DateTime.now().toIso8601String(),
        'primary_device_id': primaryDeviceId,
        'customers': customers,
        'transactions': transactions,
        'cashboxes': cashboxes,
        'cashboxes_enabled': cashboxesEnabled,
        'payment_allocations': paymentAllocations,
        'used_codes': usedCodes,
        'log_events': logEvents,
        'tombstones': tombstones,
        'settings': sharedSettingsMap,
        'code_settings': codeSettingsMap,
        ...accountantsData,
      };

      return await GDriveService.uploadSyncFile(data);
    } catch (e) {
      debugPrint('❌ [Sync] Upload state error: $e');
      return false;
    }
  }

  static Future<void> _saveLastLocalChange(DateTime dt) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_keyLastLocalChange, dt.toIso8601String());
  }

  static Future<void> _saveHasPendingChanges(bool has) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_keyHasPendingChanges, has);
  }

  static Future<DateTime?> getLastSyncTime() async {
    final prefs = await SharedPreferences.getInstance();
    final s = prefs.getString(_keyLastSyncTime);
    return s != null ? DateTime.parse(s) : null;
  }

  static Future<DateTime?> getLastUploadTime() async {
    final prefs = await SharedPreferences.getInstance();
    final s = prefs.getString(_keyLastUpload);
    return s != null ? DateTime.parse(s) : null;
  }

  static Future<DateTime?> getLastDownloadTime() async {
    final prefs = await SharedPreferences.getInstance();
    final s = prefs.getString(_keyLastDownload);
    return s != null ? DateTime.parse(s) : null;
  }

  static Future<bool> hasPendingChanges() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getBool(_keyHasPendingChanges) ?? false;
  }

  // ═══════════════════════════════════════════════════════════
  // 🆕 دوال عامة للتكرارات
  // ═══════════════════════════════════════════════════════════

  /// هل توجد تكرارات تحظر المزامنة؟
  static Future<bool> checkPendingDuplicates() async {
    return DuplicateDetector.shouldBlockSync();
  }

  /// عدد كل التكرارات المعلّقة (pending + skipped)
  static Future<int> getPendingDuplicatesCount() async {
    return DatabaseHelper.instance.countPendingDuplicates();
  }

  /// عدد التكرارات التي تحظر المزامنة حالياً
  static Future<int> getBlockingDuplicatesCount() async {
    return DuplicateDetector.getBlockingCount();
  }

  /// 🆕 إعادة فحص التكرارات يدوياً (من الإعدادات)
  /// يحمّل السحابة، يكتشف التكرارات، ويعيد النتيجة
  static Future<int> recheckDuplicates() async {
    if (!GDriveService.isSignedIn) {
      await GDriveService.trySilentSignIn();
    }
    if (!GDriveService.isSignedIn) return 0;

    final cloudData = await GDriveService.downloadSyncFile();
    if (cloudData == null) return 0;

    return DuplicateDetector.detect(cloudData);
  }
}

class _ResolutionResult {
  final String action;
  _ResolutionResult(this.action);
}

// المزامنة v2: منع الرفع بعد فشل الدمج (P0-X) + احترام الحذف النهائي في التعارضات (P0-Y)
// المزامنة v2.1: احترام خيار "الحذف النهائي يفوز دائماً" في التعارضات
// المزامنة v2.2: مزامنة تغييرات الإعدادات المشتركة تلقائياً + حماية من حلقة الاستيراد
// المزامنة v2.5: نمطان حصريان (permanent_delete/modification/default) + إشعارات استعادة + معالجة صحيحة للعمليات
// المزامنة v2.6: اكتشاف التكرارات قبل الدمج + حظر المزامنة + دوال عامة (المرحلة 2)
