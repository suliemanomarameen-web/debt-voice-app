/// إعدادات الربط مع مشروع Appwrite التجريبي الخاص بالتراخيص.
/// هذه القيم معرفات عامة وليست مفاتيح سرية. لا تضع API Key داخل التطبيق.
class LicensingConfig {
  static const String endpoint = 'https://sgp.cloud.appwrite.io/v1';
  static const String projectId = '6b00ac380004a95f4abb';
  static const String adminFunctionId = '6b049bb3001f08e00753';

  /// لا يُفعّل أي قفل أو منع للعمليات المحلية في هذه المرحلة.
  /// هذا الفرع يضيف حساب Appwrite وطلب التسجيل فقط.
  static const bool enforceOfficeLicense = false;
}
