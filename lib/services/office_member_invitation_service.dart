import 'dart:convert';

import 'appwrite_auth_service.dart';
import 'device_service.dart';

/// واجهة العميل لدعوات أعضاء المكتب. صلاحية الدعوة تُحسم على الخادم فقط.
class OfficeMemberInvitationService {
  OfficeMemberInvitationService._();
  static final OfficeMemberInvitationService instance =
      OfficeMemberInvitationService._();

  Future<Map<String, dynamic>> createAccountantInvitation({
    required String email,
  }) async {
    final auth = AppwriteAuthService.instance;
    if (!auth.isSignedIn) await auth.initialize();
    final user = auth.currentUser;
    if (user == null) throw Exception('سجّل الدخول إلى حساب المكتب أولاً.');
    if (!user.emailVerified) {
      throw Exception('وثّق البريد الإلكتروني للحساب قبل إرسال دعوة المحاسب.');
    }

    final context = await _call(auth, '/device-registration-context', 'GET');
    final offices = context['offices'];
    if (offices is! List || offices.isEmpty) {
      throw Exception('لا توجد عضوية مكتب نشطة لهذا الحساب.');
    }
    final savedOfficeId = await DeviceService.getLicenseOfficeId();
    Map<String, dynamic>? selected;
    for (final item in offices.whereType<Map>()) {
      final office = Map<String, dynamic>.from(item);
      if (savedOfficeId != null && office['officeId'] == savedOfficeId) {
        selected = office;
        break;
      }
    }
    if (selected == null) {
      if (offices.length != 1) {
        throw Exception('لديك أكثر من مكتب؛ تحقق من الترخيص واختر المكتب أولاً.');
      }
      final first = offices.first;
      if (first is! Map) throw Exception('استجابة المكاتب غير صالحة.');
      selected = Map<String, dynamic>.from(first);
      final officeId = selected['officeId']?.toString() ?? '';
      if (officeId.isEmpty) throw Exception('تعذر تحديد المكتب.');
      await DeviceService.setLicenseOfficeId(officeId);
    }
    if (selected['role'] != 'primary_admin') {
      throw Exception('إرسال دعوات المحاسبين متاح للمسؤول الأساسي للمكتب فقط.');
    }
    final officeId = selected['officeId']?.toString() ?? '';
    if (officeId.isEmpty) throw Exception('معرّف المكتب غير صالح.');
    return _call(auth, '/office-invitations', 'POST', body: {
      'officeId': officeId,
      'email': email.trim().toLowerCase(),
      'role': 'accountant',
    });
  }

  Future<Map<String, dynamic>> acceptAccountantInvitation({
    required String invitationToken,
  }) async {
    final auth = AppwriteAuthService.instance;
    if (!auth.isSignedIn) await auth.initialize();
    final user = auth.currentUser;
    if (user == null) throw Exception('سجّل الدخول بحساب المحاسب أولاً.');
    if (!user.emailVerified) {
      throw Exception('وثّق البريد الإلكتروني للحساب قبل قبول الدعوة.');
    }
    return _call(auth, '/office-invitations/accept', 'POST', body: {
      'invitationToken': invitationToken.trim(),
    });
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
          'تعذر تنفيذ دعوة المكتب (رمز ${response.statusCode}).');
    }
    return payload;
  }
}
