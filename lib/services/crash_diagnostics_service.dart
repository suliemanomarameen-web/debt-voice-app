import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flutter/services.dart';
import 'package:package_info_plus/package_info_plus.dart';

import '../config/app_settings.dart';
import '../db/database_helper.dart';
import '../models/log_event.dart';

/// Captures uncaught Flutter/UI-isolate errors without recording customer data.
class CrashDiagnosticsService {
  CrashDiagnosticsService._();

  static const MethodChannel _nativeChannel =
      MethodChannel('ye.sulieman.debtbook/crash_diagnostics');

  static Future<String> _appVersion() async {
    try {
      final info = await PackageInfo.fromPlatform();
      return '${info.version}+${info.buildNumber}';
    } catch (_) {
      return 'unknown';
    }
  }

  static bool _installed = false;

  static void install() {
    if (_installed) return;
    _installed = true;

    final previousFlutterHandler = FlutterError.onError;
    FlutterError.onError = (details) {
      previousFlutterHandler?.call(details);
      unawaited(_record(
        source: 'flutter',
        error: details.exception,
        stack: details.stack,
      ));
    };

    final previousPlatformHandler = ui.PlatformDispatcher.instance.onError;
    ui.PlatformDispatcher.instance.onError = (error, stack) {
      unawaited(_record(
        source: 'platform',
        error: error,
        stack: stack,
      ));
      return previousPlatformHandler?.call(error, stack) ?? false;
    };
  }

  /// Imports a previously saved uncaught Android/Java exception from the test MainActivity.
  /// The native file is cleared only after the database insert succeeds.
  static Future<void> collectPreviousNativeCrash() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      if (!(prefs.getBool(AppSettings.crashDiagnosticsEnabled) ?? false)) {
        return;
      }

      final report = await _nativeChannel.invokeMethod<String>('readLastCrash');
      if (report == null || report.trim().isEmpty) return;

      final appVersion = await _appVersion();
      final database = await DatabaseHelper.instance.database;
      final event = LogEvent(
        action: 'تعطل سابق في Android',
        description: 'تم التقاط استثناء Android غير معالج.',
        level: LogLevel.error,
        category: LogCategory.developer,
        metadata: LogEvent.encodeMetadata({
          'source': 'android',
          'stack': report,
          'captured_at': DateTime.now().toIso8601String(),
          'app_version': appVersion,
          'platform': Platform.operatingSystem,
          'os_version': Platform.operatingSystemVersion,
        }),
        isAcknowledged: false,
        needsAck: false,
        createdAt: DateTime.now().toIso8601String(),
      );
      await database.insert('log_events', event.toMap());
      await _nativeChannel.invokeMethod<bool>('clearLastCrash');
    } catch (error) {
      debugPrint('Could not import previous Android crash: ${error.runtimeType}');
    }
  }

  static Future<void> _record({
    required String source,
    required Object error,
    StackTrace? stack,
  }) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      if (!(prefs.getBool(AppSettings.crashDiagnosticsEnabled) ?? false)) {
        return;
      }

      final stackText = stack?.toString().split('\n').take(35).join('\n') ?? '';
      final appVersion = await _appVersion();
      final db = DatabaseHelper.instance;
      final event = LogEvent(
        action: 'تعطل أو خطأ غير معالج ($source)',
        description: 'نوع الخطأ: ${error.runtimeType}',
        level: LogLevel.error,
        category: LogCategory.developer,
        metadata: LogEvent.encodeMetadata({
          'source': source,
          'stack': stackText,
          'captured_at': DateTime.now().toIso8601String(),
          'app_version': appVersion,
          'platform': Platform.operatingSystem,
          'os_version': Platform.operatingSystemVersion,
        }),
        isAcknowledged: false,
        needsAck: false,
        createdAt: DateTime.now().toIso8601String(),
      );
      await db.database.then((database) => database.insert('log_events', event.toMap()));
    } catch (captureError) {
      debugPrint('Crash diagnostics could not save an error: $captureError');
    }
  }
}
