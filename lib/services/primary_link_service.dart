import 'package:flutter/foundation.dart';
import '../config/app_settings.dart';
import '../db/database_helper.dart';
import 'accountant_service.dart';
import 'accountants_service.dart';
import 'code_service.dart';
import 'crypto_service.dart';
import 'device_service.dart';
import 'gdrive_service.dart';
import 'link_code_service.dart';
import 'settings_service.dart';
import 'sync_service.dart';

/// نتيجة الخطوة 1: التحقق من وجود الملف المشترك
class LinkInitResult {
  final bool success;
  final String message;
  final bool needsPassword;
  final String? fileId;
  final Map<String, dynamic>? plainData;

  LinkInitResult({
    required this.success,
    required this.message,
    this.needsPassword = false,
    this.fileId,
    this.plainData,
  });

  factory LinkInitResult.fail(String msg) =>
      LinkInitResult(success: false, message: msg);

  factory LinkInitResult.needsPasswordInput(String fileId) => LinkInitResult(
        success: true,
        message: 'الملف مشفر — أدخل كلمة المرور ورمز الربط',
        needsPassword: true,
        fileId: fileId,
      );

  factory LinkInitResult.plainReady(Map<String, dynamic> data) =>
      LinkInitResult(
        success: true,
        message: 'تم العثور على الملف',
        needsPassword: false,
        plainData: data,
      );
}

/// نتيجة الخطوة 2: إكمال الربط
class LinkResult {
  final bool success;
  final String message;
  final String? accountantName;
  final String? accountantCode;

  LinkResult({
    required this.success,
    required this.message,
    this.accountantName,
    this.accountantCode,
  });

  factory LinkResult.fail(String msg) =>
      LinkResult(success: false, message: msg);

  factory LinkResult.ok(String name, String code) => LinkResult(
        success: true,
        message: 'تم الربط بنجاح',
        accountantName: name,
        accountantCode: code,
      );
}

class PrimaryLinkService {
  // ═══════════════════════════════════════════════════════════
  // الخطوة 1: التحقق من وجود الملف المشترك
  // ═══════════════════════════════════════════════════════════
  static Future<LinkInitResult> requestLinkInit(
      String primaryEmailRaw) async {
    try {
      final primaryEmail = primaryEmailRaw.trim().toLowerCase();
      if (!primaryEmail.contains('@') || primaryEmail.length < 5) {
        return LinkInitResult.fail('بريد إلكتروني غير صالح');
      }
      if (!GDriveService.isSignedIn) {
        final err = await GDriveService.signInWithError();
        if (err != null) return LinkInitResult.fail('فشل تسجيل الدخول: $err');
      }
      final myEmail = GDriveService.userEmail?.trim().toLowerCase();
      if (myEmail == null || myEmail.isEmpty) {
        return LinkInitResult.fail('لم نتمكن من قراءة إيميل Google الخاص بك');
      }

      // البريد نفسه يعني استعادة المحاسب الأساسي على هاتف جديد.
      final fileId = myEmail == primaryEmail
          ? await GDriveService.getSyncFileId()
          : await GDriveService.findSharedSyncFileId(ownerEmail: primaryEmail);
      if (fileId == null) {
        return LinkInitResult.fail(
          'لم يتم العثور على ملف مزامنة تابع لهذا المحاسب الأساسي. '
          'تحقق من البريد والصلاحية والاتصال بالإنترنت.',
        );
      }
      final raw = await GDriveService.downloadRawSyncFileById(fileId);
      if (raw == null) {
        return LinkInitResult.fail('تعذر قراءة ملف المزامنة. تحقق من اتصال Drive والصلاحيات.');
      }
      if (!raw.isEncrypted) {
        return LinkInitResult.fail(
          'ملف المزامنة غير مشفّر. يجب على المحاسب الأساسي تفعيل التشفير '
          'ورفع الملف المشفّر قبل ربط أي جهاز.',
        );
      }
      return LinkInitResult.needsPasswordInput(fileId);
    } catch (e) {
      debugPrint('❌ requestLinkInit error: $e');
      return LinkInitResult.fail('خطأ أثناء فحص ملف المزامنة: $e');
    }
  }

  static Future<LinkResult> completeLink({
    required String primaryEmail,
    String? password,
    String? linkCode,
  }) async {
    try {
      final cleanPrimaryEmail = primaryEmail.trim().toLowerCase();
      final myEmail = GDriveService.userEmail?.trim().toLowerCase();
      if (!cleanPrimaryEmail.contains('@') || myEmail == null || myEmail.isEmpty) {
        return LinkResult.fail('تعذر التحقق من البريد الإلكتروني.');
      }
      if (!GDriveService.isSignedIn) {
        return LinkResult.fail('سجّل الدخول إلى حساب Google أولاً.');
      }
      if (password == null || password.trim().isEmpty) {
        return LinkResult.fail('كلمة مرور التشفير مطلوبة.');
      }
      if (linkCode == null || linkCode.trim().isEmpty) {
        return LinkResult.fail('رمز الربط مطلوب.');
      }

      final isPrimaryRecovery = myEmail == cleanPrimaryEmail;
      final fileId = isPrimaryRecovery
          ? await GDriveService.getSyncFileId()
          : await GDriveService.findSharedSyncFileId(ownerEmail: cleanPrimaryEmail);
      if (fileId == null) {
        return LinkResult.fail('لم يتم العثور على ملف المحاسب الأساسي.');
      }
      final raw = await GDriveService.downloadRawSyncFileById(fileId);
      if (raw == null || !raw.isEncrypted || raw.encryptedPayload == null) {
        return LinkResult.fail('ملف المزامنة غير متاح أو غير مشفّر؛ تم إيقاف الربط للحماية.');
      }

      final parsed = LinkCodeService.parse(linkCode);
      if (parsed == null) {
        return LinkResult.fail('رمز الربط غير صالح. تأكد من نسخه كاملاً.');
      }
      Map<String, dynamic> data;
      try {
        data = await CryptoService.decryptDataWithSalt(
          raw.encryptedPayload!,
          password.trim(),
          parsed.saltBase64,
        );
      } catch (_) {
        return LinkResult.fail('فشل فك التشفير. تحقق من كلمة المرور ورمز الربط.');
      }

      final oldPrimaryDeviceId = data['primary_device_id'] as String?;
      final workspaceId = (data['workspace_id'] as String?) ?? oldPrimaryDeviceId;
      if (!LinkCodeService.matchesWorkspaceId(parsed, workspaceId)) {
        return LinkResult.fail('رمز الربط لا يخص مساحة البيانات هذه.');
      }
      if (workspaceId == null || workspaceId.isEmpty ||
          oldPrimaryDeviceId == null || oldPrimaryDeviceId.isEmpty) {
        return LinkResult.fail('ملف المزامنة يفتقد هوية المساحة أو الجهاز الأساسي.');
      }
      // الملفات القديمة كانت تستخدم primary_device_id كهوية للمساحة.
      data['workspace_id'] = workspaceId;
      await AccountantsService.loadFromSync(data);

      final matches = AccountantsService.getAll()
          .where((a) => a.email?.trim().toLowerCase() == myEmail &&
              a.status == 'active')
          .toList();
      if (matches.length != 1) {
        return LinkResult.fail(matches.isEmpty
            ? 'هذا البريد غير مضاف كمحاسب نشط لدى الأساسي. اطلب إضافته أولاً.'
            : 'يوجد أكثر من سجل نشط لهذا البريد. يجب على الأساسي معالجة التكرار.');
      }
      final myAccountant = matches.single;
      if (isPrimaryRecovery && !myAccountant.isPrimary) {
        return LinkResult.fail('هذا البريد ليس بريد المحاسب الأساسي في مساحة البيانات.');
      }
      if (!isPrimaryRecovery && myAccountant.isPrimary) {
        return LinkResult.fail('لا يمكن ربط بريد الأساسي كأنه محاسب ثانوي.');
      }

      final myDeviceId = await DeviceService.getDeviceId();
      if (!isPrimaryRecovery &&
          myAccountant.deviceId != null &&
          myAccountant.deviceId!.isNotEmpty &&
          myAccountant.deviceId != myDeviceId) {
        return LinkResult.fail(
          'هذا المحاسب مرتبط بجهاز آخر. يجب على الأساسي إلغاء اعتماد الجهاز القديم أولاً.',
        );
      }

      final update = await AccountantsService.updateAccountant(
        id: myAccountant.id,
        deviceId: myDeviceId,
      );
      if (update['success'] != true) {
        return LinkResult.fail(update['message'] as String? ?? 'تعذر اعتماد الجهاز.');
      }

      await DeviceService.setWorkspaceId(workspaceId);
      await DeviceService.setPrimaryEmail(cleanPrimaryEmail);
      if (isPrimaryRecovery) {
        // نقل اعتماد الأساسي إلى الهاتف الجديد بعد نجاح التحقق، مع بقاء workspace_id ثابتاً.
        await DeviceService.setPrimaryDeviceId(myDeviceId);
        await GDriveService.setLinkedFileId(null);
        await GDriveService.setPrimarySyncFileId(fileId);
      } else {
        await DeviceService.setPrimaryDeviceId(oldPrimaryDeviceId);
        await GDriveService.setLinkedFileId(fileId);
      }

      await CryptoService.setMasterPasswordWithSalt(
        password.trim(),
        parsed.saltBase64,
      );
      await DeviceService.setDeviceStatus(DeviceService.statusAuthorized);
      await AccountantService.setAccountantName(myAccountant.name);
      await _importSharedSettings(data);
      await _importCodeSettings(data);

      // لا يتم دمج أو رفع البيانات إلا بعد اعتماد هوية المحاسب والجهاز والملف.
      await SyncService.mergeDataDirectly(data);
      return LinkResult.ok(myAccountant.name, myAccountant.code);
    } catch (e) {
      debugPrint('❌ completeLink error: $e');
      return LinkResult.fail('خطأ أثناء إكمال التوثيق: $e');
    }
  }

  // ═══════════════════════════════════════════════════════════
  // دوال مساعدة
  // ═══════════════════════════════════════════════════════════

  static Future<void> _importSharedSettings(Map<String, dynamic> data) async {
    final settingsMap = data['settings'] as Map<String, dynamic>?;
    if (settingsMap == null) return;

    for (final entry in settingsMap.entries) {
      if (AppSettings.sharedSettings.contains(entry.key)) {
        try {
          await SettingsService.set(entry.key, entry.value);
        } catch (e) {
          debugPrint('⚠️ Import setting ${entry.key}: $e');
        }
      }
    }
  }

  static Future<void> _importCodeSettings(Map<String, dynamic> data) async {
    final codeMap = data['code_settings'] as Map<String, dynamic>?;
    if (codeMap == null) return;

    try {
      if (codeMap['debt_prefix'] is String) {
        await CodeService.setDebtPrefix(codeMap['debt_prefix'] as String);
      }
      if (codeMap['payment_prefix'] is String) {
        await CodeService.setPaymentPrefix(
            codeMap['payment_prefix'] as String);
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
    } catch (e) {
      debugPrint('⚠️ Import code settings: $e');
    }
  }
}
