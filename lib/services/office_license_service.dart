import 'dart:convert';
import 'dart:io';

import 'package:package_info_plus/package_info_plus.dart';

import 'appwrite_auth_service.dart';
import 'device_service.dart';

/// يقرأ قرار الترخيص من خادم Appwrite فقط؛ لا يعتمد على حالة محلية لمنح الكتابة.
class OfficeLicenseService {
  OfficeLicenseService._();
  static final OfficeLicenseService instance = OfficeLicenseService._();

  Map<String, dynamic>? _lastAccess;
  String? _lastError;

  Map<String, dynamic>? get lastAccess => _lastAccess;
  String? get lastError => _lastError;

  static const _writePermissions = <String>{
    'add_customers',
    'edit_customers',
    'delete_customers',
    'toggle_customer_active',
    'edit_max_balance',
    'add_transactions',
    'edit_transactions',
    'delete_transactions',
  };

  static bool isWritePermission(String permission) =>
      _writePermissions.contains(permission);

  Future<bool> canWrite(String permission) async {
    if (!isWritePermission(permission)) return true;
    try {
      final access = await refresh();
      return access['ok'] == true &&
          access['access'] == 'full' &&
          access['canAdd'] == true &&
          access['canEdit'] == true &&
          access['canDelete'] == true;
    } catch (error) {
      _lastError = _friendly(error);
      return false; // fail closed: لا كتابة عند تعذر التحقق من الخادم.
    }
  }

  Future<Map<String, dynamic>> refresh() async {
    final auth = AppwriteAuthService.instance;
    if (!auth.isSignedIn) {
      await auth.initialize();
    }
    if (!auth.isSignedIn) {
      throw Exception('سجّل الدخول إلى حساب المكتب أولاً.');
    }

    final deviceId = await DeviceService.getDeviceId();
    final context = await _call(auth, '/device-registration-context', 'GET');
    final offices = context['offices'];
    if (offices is! List || offices.isEmpty) {
      throw Exception('لا توجد عضوية مكتب نشطة لهذا الحساب.');
    }

    final savedOfficeId = await DeviceService.getLicenseOfficeId();
    Map<String, dynamic>? selected;
    if (savedOfficeId != null) {
      for (final item in offices.whereType<Map>()) {
        final office = Map<String, dynamic>.from(item);
        if (office['officeId'] == savedOfficeId) selected = office;
      }
    }
    if (selected == null) {
      if (offices.length != 1) {
        throw Exception('لديك أكثر من مكتب. يلزم اختيار المكتب من شاشة التراخيص.');
      }
      final item = offices.first;
      if (item is! Map) throw Exception('استجابة المكاتب غير صالحة.');
      selected = Map<String, dynamic>.from(item);
      final officeId = selected['officeId']?.toString();
      if (officeId == null || officeId.isEmpty) {
        throw Exception('تعذر تحديد المكتب.');
      }
      await DeviceService.setLicenseOfficeId(officeId);
    }

    final officeId = selected['officeId']?.toString();
    if (officeId == null || officeId.isEmpty) {
      throw Exception('معرّف المكتب غير صالح.');
    }

    final info = await PackageInfo.fromPlatform();
    final registration = await _call(
      auth,
      '/device-registration',
      'POST',
      body: {
        'officeId': officeId,
        'deviceInstallationId': deviceId,
        'deviceName': Platform.isAndroid ? 'جهاز Android' : 'جهاز التطبيق',
        'appVersion': info.version,
        'platform': Platform.isAndroid ? 'android' : Platform.isIOS ? 'ios' : 'web',
      },
    );

    final deviceStatus = registration['deviceStatus']?.toString();
    if (deviceStatus != 'authorized') {
      final pending = <String, dynamic>{
        'ok': true,
        'access': 'pending_device',
        'deviceStatus': deviceStatus ?? 'unknown',
        'officeId': officeId,
        'canAdd': false,
        'canEdit': false,
        'canDelete': false,
        'canView': true,
        'canPrint': true,
      };
      _lastAccess = pending;
      return pending;
    }

    final access = await _call(
      auth,
      '/office-access-context?officeId=${Uri.encodeQueryComponent(officeId)}&deviceInstallationId=${Uri.encodeQueryComponent(deviceId)}',
      'GET',
    );
    _lastAccess = access;
    return access;
  }

  Future<Map<String, dynamic>> _call(
    AppwriteAuthService auth,
    String path,
    String method, {
    Map<String, dynamic>? body,
  }) async {
    final response = await auth.executeAuthenticatedFunction(
      path: path,
      method: method,
      body: body == null ? null : jsonEncode(body),
    );
    Map<String, dynamic> payload = {};
    try {
      final decoded = jsonDecode(response.body);
      if (decoded is Map) payload = Map<String, dynamic>.from(decoded);
    } catch (_) {}
    if (response.statusCode < 200 ||
        response.statusCode >= 300 ||
        payload['ok'] != true) {
      throw Exception(payload['message']?.toString() ??
          'تعذر التحقق من الترخيص (رمز ${response.statusCode}).');
    }
    return payload;
  }

  String _friendly(Object error) =>
      error.toString().replaceFirst('Exception: ', '').trim();
}
