import 'accountants_service.dart';
import 'crypto_service.dart';
import 'device_service.dart';
import 'gdrive_service.dart';

/// بوابة موحدة لهوية المحاسب والجهاز قبل أي اتصال بملف المزامنة.
class SyncAuthorizationService {
  static Future<String?> getLocalVerificationError() async {
    try {
      if (!await DeviceService.isAuthorized()) {
        return 'هذا الجهاز غير موثّق. أكمل إعداد المحاسب أو ربط الجهاز أولاً.';
      }
      final deviceId = await DeviceService.getDeviceId();
      final accountant = await AccountantsService.getCurrentAccountant();
      if (accountant == null) {
        return 'لم يتم العثور على محاسب مرتبط بهذا الجهاز.';
      }
      if (accountant.status != 'active') {
        return 'حساب هذا المحاسب موقوف أو غير نشط.';
      }
      if (accountant.deviceId != deviceId) {
        return 'هذا الجهاز غير معتمد للمحاسب الحالي.';
      }
      final isPrimaryDevice = await DeviceService.isPrimaryDevice();
      if (accountant.isPrimary != isPrimaryDevice) {
        return 'هوية المحاسب لا تتطابق مع اعتماد الجهاز.';
      }
      var workspaceId = await DeviceService.getWorkspaceId();
      if ((workspaceId == null || workspaceId.isEmpty) && isPrimaryDevice) {
        // الملفات القديمة استخدمت معرّف الجهاز الأساسي كهوية للمساحة.
        final legacyId = await DeviceService.getPrimaryDeviceId();
        if (legacyId != null && legacyId.isNotEmpty) {
          await DeviceService.setWorkspaceId(legacyId);
          workspaceId = legacyId;
        }
      }
      if (workspaceId == null || workspaceId.isEmpty) {
        return 'هوية مساحة المزامنة غير موجودة. أعد توثيق الجهاز.';
      }
      if (!isPrimaryDevice) {
        final primaryEmail = await DeviceService.getPrimaryEmail();
        final linkedFileId = await GDriveService.getLinkedFileId();
        final primaryId = await DeviceService.getPrimaryDeviceId();
        if (primaryEmail == null || primaryEmail.isEmpty ||
            linkedFileId == null || linkedFileId.isEmpty ||
            primaryId == null || primaryId.isEmpty) {
          return 'لم يكتمل ربط هذا المحاسب بملف المحاسب الأساسي.';
        }
      }
      return null;
    } catch (e) {
      return 'تعذر التحقق من هوية المحاسب والجهاز: $e';
    }
  }

  static Future<bool> isLocallyVerified() async =>
      await getLocalVerificationError() == null;

  static Future<String?> getSyncBlockReason() async {
    final localError = await getLocalVerificationError();
    if (localError != null) return localError;
    final accountant = await AccountantsService.getCurrentAccountant();
    if (accountant == null || accountant.email == null ||
        accountant.email!.trim().isEmpty) {
      return 'بريد المحاسب غير مسجل في مساحة البيانات.';
    }
    final signedInEmail = GDriveService.userEmail;
    if (signedInEmail == null || signedInEmail.trim().isEmpty) {
      return 'سجّل الدخول إلى حساب Google الخاص بهذا المحاسب أولاً.';
    }
    if (signedInEmail.trim().toLowerCase() !=
        accountant.email!.trim().toLowerCase()) {
      return 'حساب Google الحالي لا يطابق بريد المحاسب المعتمد.';
    }
    if (!await CryptoService.isEncryptionEnabled()) {
      return 'تشفير المزامنة غير مفعّل أو بيانات التشفير غير مكتملة.';
    }
    final workspaceId = await DeviceService.getWorkspaceId();
    if (workspaceId == null || workspaceId.isEmpty) {
      return 'هوية مساحة المزامنة غير مكتملة.';
    }
    return null;
  }

  static Future<bool> canSync() async =>
      await getSyncBlockReason() == null;
}
