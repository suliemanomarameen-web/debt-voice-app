import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:uuid/uuid.dart';

/// خدمة إدارة هوية الجهاز
/// - تولّد device_id فريداً عند أول تشغيل
/// - تخزّن حالة الترخيص محلياً
/// - تُدير معرّف الجهاز الأساسي
class DeviceService {
  static const _storage = FlutterSecureStorage();

  static const _keyDeviceId = 'device_id';
  static const _keyDeviceName = 'device_name';
  static const _keyDeviceStatus = 'device_status'; // pending | authorized | revoked
  static const _keyPrimaryDeviceId = 'primary_device_id';
  static const _keyDeviceAccountantCode = 'device_accountant_code';
  static const _keyLicensedOfficeId = 'licensed_office_id';
  static const _keyOfficeAccessLease = 'office_access_lease';

  static const String statusPending = 'pending';
  static const String statusAuthorized = 'authorized';
  static const String statusRevoked = 'revoked';

  // ========== device_id ==========
  static Future<String> getDeviceId() async {
    var id = await _storage.read(key: _keyDeviceId);
    if (id == null || id.isEmpty) {
      id = const Uuid().v4();
      await _storage.write(key: _keyDeviceId, value: id);
    }
    return id;
  }

  static Future<void> resetDeviceId() async {
    await _storage.delete(key: _keyDeviceId);
    await clearLicensedOfficeId();
  }

  // ========== device_name ==========
  static Future<String?> getDeviceName() async {
    return _storage.read(key: _keyDeviceName);
  }

  static Future<void> setDeviceName(String name) async {
    await _storage.write(key: _keyDeviceName, value: name.trim());
  }

  // ========== device_status ==========
  static Future<String?> getStoredDeviceStatus() async {
    return _storage.read(key: _keyDeviceStatus);
  }

  static Future<String> getDeviceStatus() async {
    final v = await _storage.read(key: _keyDeviceStatus);
    return v ?? statusPending;
  }

  static Future<void> setDeviceStatus(String status) async {
    final current = await _storage.read(key: _keyDeviceStatus);
    if (current != status) await clearOfficeAccessLease();
    await _storage.write(key: _keyDeviceStatus, value: status);
  }

  static Future<void> clearDeviceStatus() async {
    await _storage.delete(key: _keyDeviceStatus);
    await clearOfficeAccessLease();
  }

  static Future<bool> isAuthorized() async {
    return await getDeviceStatus() == statusAuthorized;
  }

  // ========== primary_device_id ==========
  static Future<String?> getPrimaryDeviceId() async {
    return _storage.read(key: _keyPrimaryDeviceId);
  }

  static Future<void> setPrimaryDeviceId(String id) async {
    await _storage.write(key: _keyPrimaryDeviceId, value: id);
  }

  static Future<bool> isPrimaryDevice() async {
    final primaryId = await getPrimaryDeviceId();
    if (primaryId == null) return false;
    final myId = await getDeviceId();
    return primaryId == myId;
  }

  // ========== المكتب المرتبط بترخيص هذا الجهاز ==========
  static Future<String?> getLicensedOfficeId() async {
    return _storage.read(key: _keyLicensedOfficeId);
  }

  static Future<void> setLicensedOfficeId(String officeId) async {
    final value = officeId.trim();
    final current = await _storage.read(key: _keyLicensedOfficeId);
    if (current != value) {
      await clearDeviceStatus();
    }
    if (value.isEmpty) {
      await _storage.delete(key: _keyLicensedOfficeId);
    } else {
      await _storage.write(key: _keyLicensedOfficeId, value: value);
    }
  }

  static Future<void> clearLicensedOfficeId() async {
    await _storage.delete(key: _keyLicensedOfficeId);
    await clearOfficeAccessLease();
  }

  // ========== مهلة صلاحية الكتابة دون اتصال ==========
  static Future<String?> getOfficeAccessLease() async {
    return _storage.read(key: _keyOfficeAccessLease);
  }

  static Future<void> setOfficeAccessLease(String leaseJson) async {
    await _storage.write(key: _keyOfficeAccessLease, value: leaseJson);
  }

  static Future<void> clearOfficeAccessLease() async {
    await _storage.delete(key: _keyOfficeAccessLease);
  }

  // ========== رمز المحاسب على هذا الجهاز ==========
  static Future<String?> getAccountantCode() async {
    return _storage.read(key: _keyDeviceAccountantCode);
  }

  static Future<void> setAccountantCode(String code) async {
    if (code.trim().isEmpty) {
      await _storage.delete(key: _keyDeviceAccountantCode);
    } else {
      await _storage.write(key: _keyDeviceAccountantCode, value: code.trim());
    }
  }

  // ========== مسح كامل ==========
  static Future<void> clearAll() async {
    await _storage.delete(key: _keyDeviceId);
    await _storage.delete(key: _keyDeviceName);
    await _storage.delete(key: _keyDeviceStatus);
    await _storage.delete(key: _keyPrimaryDeviceId);
    await _storage.delete(key: _keyDeviceAccountantCode);
    await _storage.delete(key: _keyLicensedOfficeId);
    await _storage.delete(key: _keyOfficeAccessLease);
  }
}
