/// إعدادات الربط مع مشروع Appwrite الخاص بالتراخيص.
/// لا يحتوي التطبيق على مفاتيح API سرية؛ المصادقة تتم بجلسة المستخدم وJWT قصير العمر.
class LicensingConfig {
  static const String endpoint = 'https://sgp.cloud.appwrite.io/v1';
  static const String projectId = '6b00ac380004a95f4abb';
  static const String adminFunctionId = '6b049bb3001f08e00753';

  /// يُفعّل حصراً في APK المخصص لتجربة التراخيص عبر --dart-define.
  /// يبقى الإصدار الرسمي دون تغيير حتى اعتماد النسخة بعد تجربة الهاتف.
  static const bool enforceOfficeLicense = bool.fromEnvironment(
    'ENFORCE_OFFICE_LICENSE',
    defaultValue: false,
  );
}
