import 'dart:convert';

import 'package:appwrite/appwrite.dart';
import 'package:appwrite/enums.dart' as enums;
import 'package:appwrite/models.dart' as models;
import 'package:flutter/foundation.dart';
import 'package:uuid/uuid.dart';

import '../config/licensing_config.dart';

class LicensingUser {
  final String id;
  final String name;
  final String email;
  final bool active;
  final bool emailVerified;

  const LicensingUser({
    required this.id,
    required this.name,
    required this.email,
    required this.active,
    required this.emailVerified,
  });
}

class LicensingFunctionResponse {
  final int statusCode;
  final String body;

  const LicensingFunctionResponse({
    required this.statusCode,
    required this.body,
  });
}

abstract class LicensingAuthApi {
  void clearSession();
  Future<void> createAccount({
    required String email,
    required String password,
    required String name,
  });
  Future<void> createSession({
    required String email,
    required String password,
  });
  Future<LicensingUser> getCurrentUser();
  Future<void> deleteCurrentSession();
  Future<String> createJwt();
  Future<LicensingFunctionResponse> executeFunction({
    required String path,
    required String method,
    String? body,
    Map<String, String> headers = const {},
  });
  Future<void> uploadPaymentProof({
    required String bucketId,
    required String fileId,
    required String fileName,
    required String contentType,
    required String userId,
    String? path,
    List<int>? bytes,
  });
}

class AppwriteLicensingAuthApi implements LicensingAuthApi {
  Client _client = _newClient();

  static Client _newClient() {
    return Client()
        .setEndpoint(LicensingConfig.endpoint)
        .setProject(LicensingConfig.projectId);
  }

  Account get _account => Account(_client);
  Functions get _functions => Functions(_client);

  LicensingUser _mapUser(models.User user) {
    return LicensingUser(
      id: user.$id,
      name: user.name,
      email: user.email,
      active: user.status,
      emailVerified: user.emailVerification,
    );
  }

  @override
  void clearSession() {
    // Appwrite's Flutter ClientIO persists its session cookie in the app-private
    // cookie jar. Recreate the client after a successful server-side logout.
    _client = _newClient();
  }

  @override
  Future<void> createAccount({
    required String email,
    required String password,
    required String name,
  }) async {
    await _account.create(
      userId: ID.unique(),
      email: email,
      password: password,
      name: name,
    );
  }

  @override
  Future<void> createSession({
    required String email,
    required String password,
  }) async {
    // The SDK stores the Set-Cookie session in its persistent CookieJar.
    // The session secret is intentionally not requested or stored in the app.
    await _account.createEmailPasswordSession(
      email: email,
      password: password,
    );
  }

  @override
  Future<LicensingUser> getCurrentUser() async {
    return _mapUser(await _account.get());
  }

  @override
  Future<void> deleteCurrentSession() async {
    await _account.deleteSession(sessionId: 'current');
  }

  @override
  Future<String> createJwt() async {
    final jwt = await _account.createJWT();
    return jwt.jwt;
  }

  @override
  Future<LicensingFunctionResponse> executeFunction({
    required String path,
    required String method,
    String? body,
    Map<String, String> headers = const {},
  }) async {
    final execution = await _functions.createExecution(
      functionId: LicensingConfig.adminFunctionId,
      path: path,
      method: method == 'GET' ? enums.ExecutionMethod.gET : enums.ExecutionMethod.pOST,
      xasync: false,
      body: body,
      headers: headers,
    );
    return LicensingFunctionResponse(
      statusCode: execution.responseStatusCode,
      body: execution.responseBody,
    );
  }

  @override
  Future<void> uploadPaymentProof({
    required String bucketId,
    required String fileId,
    required String fileName,
    required String contentType,
    required String userId,
    String? path,
    List<int>? bytes,
  }) async {
    final input = path != null && path.isNotEmpty
        ? InputFile.fromPath(path: path, filename: fileName, contentType: contentType)
        : bytes != null && bytes.isNotEmpty
            ? InputFile.fromBytes(bytes: bytes, filename: fileName, contentType: contentType)
            : throw ArgumentError('Payment proof file bytes or path are required.');
    await Storage(_client).createFile(
      bucketId: bucketId,
      fileId: fileId,
      file: input,
      permissions: [Permission.read(Role.user(userId))],
    );
  }
}

class AppwriteAuthService {
  AppwriteAuthService._({required LicensingAuthApi api}) : _api = api;

  static final AppwriteAuthService instance = AppwriteAuthService._(
    api: AppwriteLicensingAuthApi(),
  );

  @visibleForTesting
  AppwriteAuthService.forTesting({required LicensingAuthApi api}) : _api = api;

  final LicensingAuthApi _api;
  LicensingUser? _currentUser;
  bool _initialized = false;

  LicensingUser? get currentUser => _currentUser;
  bool get isSignedIn => _currentUser != null;

  Future<LicensingUser?> initialize() async {
    if (_initialized) return _currentUser;
    try {
      final user = await _api.getCurrentUser();
      if (!user.active) {
        try { await _api.deleteCurrentSession(); } catch (_) {}
        _api.clearSession();
        _currentUser = null;
      } else {
        _currentUser = user;
      }
      _initialized = true;
      return _currentUser;
    } on AppwriteException catch (error) {
      if (error.code == 401 || error.code == 403) {
        _api.clearSession();
        _currentUser = null;
        _initialized = true;
        return null;
      }
      _initialized = false;
      rethrow;
    } catch (_) {
      _initialized = false;
      rethrow;
    }
  }

  Future<LicensingUser> signUp({
    required String name,
    required String email,
    required String password,
  }) async {
    final cleanName = name.trim();
    final cleanEmail = email.trim().toLowerCase();
    if (cleanName.isEmpty || cleanName.length > 255) {
      throw Exception('أدخل اسماً صحيحاً لا يتجاوز 255 حرفاً.');
    }
    _validateCredentials(cleanEmail, password);
    await _api.createAccount(
      email: cleanEmail,
      password: password,
      name: cleanName,
    );
    return signIn(email: cleanEmail, password: password);
  }

  Future<LicensingUser> signIn({
    required String email,
    required String password,
  }) async {
    final cleanEmail = email.trim().toLowerCase();
    _validateCredentials(cleanEmail, password);
    await _api.createSession(
      email: cleanEmail,
      password: password,
    );
    try {
      final user = await _api.getCurrentUser();
      if (!user.active) {
        try { await _api.deleteCurrentSession(); } catch (_) {}
        _api.clearSession();
        throw Exception('حساب Appwrite غير نشط.');
      }
      _currentUser = user;
      _initialized = true;
      return user;
    } catch (_) {
      _currentUser = null;
      _initialized = false;
      rethrow;
    }
  }

  Future<void> signOut() async {
    // If the server cannot revoke the cookie, keep the current state so the
    // screen does not claim the user is signed out while the cookie remains.
    await _api.deleteCurrentSession();
    _api.clearSession();
    _currentUser = null;
    _initialized = true;
  }

  Future<Map<String, dynamic>> _health() async {
    if (!isSignedIn) return {};
    try {
      final response = await _api.executeFunction(path: '/health', method: 'GET');
      if (response.statusCode != 200) return {};
      final decoded = jsonDecode(response.body);
      return decoded is Map ? Map<String, dynamic>.from(decoded) : {};
    } catch (_) {
      return {};
    }
  }

  Future<bool> isDeviceRegistrationEnabled() async {
    final health = await _health();
    return health['deviceRegistration'] == 'enabled';
  }

  Future<bool> isDeviceRegistrationApprovalEnabled() async {
    final health = await _health();
    return health['deviceRegistrationApproval'] == 'enabled';
  }

  Map<String, dynamic> _decodeFunctionResponse(
    LicensingFunctionResponse response, {
    required int expectedStatus,
    required String fallback,
  }) {
    Map<String, dynamic> payload = {};
    try {
      final decoded = jsonDecode(response.body);
      if (decoded is Map) payload = Map<String, dynamic>.from(decoded);
    } catch (_) {}
    if (response.statusCode != expectedStatus || payload['ok'] != true) {
      final message = payload['message']?.toString();
      throw Exception(message?.isNotEmpty == true
          ? message
          : '$fallback (رمز ${response.statusCode}).');
    }
    return payload;
  }

  Future<bool> isOfficePaymentSubmissionEnabled() async {
    final health = await _health();
    return health['officePaymentSubmission'] == 'enabled';
  }

  Future<Map<String, dynamic>> getOfficePaymentContext() async {
    if (_currentUser == null) await initialize();
    if (_currentUser == null) throw Exception('سجّل الدخول أولاً.');
    if (!await isOfficePaymentSubmissionEnabled()) {
      throw Exception('إرسال الدفعات غير مفعّل حالياً.');
    }
    final jwt = await _api.createJwt();
    if (jwt.isEmpty) throw Exception('تعذر إنشاء رمز جلسة آمن.');
    final response = await _api.executeFunction(
      path: '/office-payment-context',
      method: 'GET',
      headers: {'X-Appwrite-User-JWT': jwt},
    );
    return _decodeFunctionResponse(
      response,
      expectedStatus: 200,
      fallback: 'تعذر تحميل خطط الدفع والمكاتب',
    );
  }

  Future<Map<String, dynamic>> createOfficePaymentUploadIntent({
    required String officeId,
  }) async {
    if (_currentUser == null) await initialize();
    if (_currentUser == null) throw Exception('سجّل الدخول أولاً.');
    if (!await isOfficePaymentSubmissionEnabled()) {
      throw Exception('إرسال الدفعات غير مفعّل حالياً.');
    }
    final jwt = await _api.createJwt();
    if (jwt.isEmpty) throw Exception('تعذر إنشاء رمز جلسة آمن.');
    final response = await _api.executeFunction(
      path: '/office-payment-upload-intents',
      method: 'POST',
      body: jsonEncode({'officeId': officeId}),
      headers: {'X-Appwrite-User-JWT': jwt},
    );
    return _decodeFunctionResponse(
      response,
      expectedStatus: 200,
      fallback: 'تعذر تجهيز رفع إثبات الدفع',
    );
  }

  Future<void> uploadOfficePaymentProof({
    required String bucketId,
    required String fileId,
    required String fileName,
    required String contentType,
    String? path,
    List<int>? bytes,
  }) async {
    if (_currentUser == null) await initialize();
    final user = _currentUser;
    if (user == null) throw Exception('سجّل الدخول أولاً.');
    await _api.uploadPaymentProof(
      bucketId: bucketId,
      fileId: fileId,
      fileName: fileName,
      contentType: contentType,
      userId: user.id,
      path: path,
      bytes: bytes,
    );
  }

  Future<Map<String, dynamic>> submitOfficePayment({
    required String officeId,
    required String planId,
    required String paymentMethod,
    required String paymentReference,
    required String proofFileId,
    required String uploadIntentId,
    required String idempotencyKey,
  }) async {
    if (_currentUser == null) await initialize();
    if (_currentUser == null) throw Exception('سجّل الدخول أولاً.');
    if (!await isOfficePaymentSubmissionEnabled()) {
      throw Exception('إرسال الدفعات غير مفعّل حالياً.');
    }
    final jwt = await _api.createJwt();
    if (jwt.isEmpty) throw Exception('تعذر إنشاء رمز جلسة آمن.');
    final response = await _api.executeFunction(
      path: '/office-payments',
      method: 'POST',
      body: jsonEncode({
        'officeId': officeId,
        'planId': planId,
        'paymentMethod': paymentMethod,
        'paymentReference': paymentReference,
        'proofFileId': proofFileId,
        'uploadIntentId': uploadIntentId,
      }),
      headers: {
        'X-Appwrite-User-JWT': jwt,
        'X-Idempotency-Key': idempotencyKey,
      },
    );
    return _decodeFunctionResponse(
      response,
      expectedStatus: 200,
      fallback: 'تعذر إرسال طلب الدفع',
    );
  }

  Future<List<Map<String, dynamic>>> getDeviceRegistrationOffices() async {
    if (_currentUser == null) await initialize();
    if (_currentUser == null) throw Exception('سجّل الدخول أولاً.');
    if (!await isDeviceRegistrationEnabled()) return [];
    final jwt = await _api.createJwt();
    if (jwt.isEmpty) throw Exception('تعذر إنشاء رمز جلسة آمن.');
    final response = await _api.executeFunction(
      path: '/device-registration-context',
      method: 'GET',
      headers: {'X-Appwrite-User-JWT': jwt},
    );
    final payload = _decodeFunctionResponse(
      response,
      expectedStatus: 200,
      fallback: 'تعذر تحميل مكاتب الجهاز',
    );
    final offices = payload['offices'];
    if (offices is! List) return [];
    return offices
        .whereType<Map>()
        .map((item) => Map<String, dynamic>.from(item))
        .toList(growable: false);
  }

  Future<Map<String, dynamic>> registerDevice({
    required String officeId,
    required String deviceInstallationId,
    required String deviceName,
    required String appVersion,
    required String platform,
  }) async {
    if (_currentUser == null) await initialize();
    if (_currentUser == null) throw Exception('سجّل الدخول أولاً.');
    if (!await isDeviceRegistrationEnabled()) {
      throw Exception('تسجيل الأجهزة غير مفعّل حالياً.');
    }
    final jwt = await _api.createJwt();
    if (jwt.isEmpty) throw Exception('تعذر إنشاء رمز جلسة آمن.');
    final response = await _api.executeFunction(
      path: '/device-registration',
      method: 'POST',
      body: jsonEncode({
        'officeId': officeId,
        'deviceInstallationId': deviceInstallationId,
        'deviceName': deviceName,
        'appVersion': appVersion,
        'platform': platform,
      }),
      headers: {'X-Appwrite-User-JWT': jwt},
    );
    return _decodeFunctionResponse(
      response,
      expectedStatus: 200,
      fallback: 'تعذر تسجيل الجهاز',
    );
  }

  Future<List<Map<String, dynamic>>> listPendingDeviceRequests({
    required String officeId,
  }) async {
    if (_currentUser == null) await initialize();
    if (_currentUser == null) throw Exception('سجّل الدخول أولاً.');
    if (!await isDeviceRegistrationApprovalEnabled()) return [];
    final jwt = await _api.createJwt();
    if (jwt.isEmpty) throw Exception('تعذر إنشاء رمز جلسة آمن.');
    final response = await _api.executeFunction(
      path: '/device-registration-requests?officeId=${Uri.encodeQueryComponent(officeId)}',
      method: 'GET',
      headers: {'X-Appwrite-User-JWT': jwt},
    );
    final payload = _decodeFunctionResponse(
      response,
      expectedStatus: 200,
      fallback: 'تعذر تحميل طلبات الأجهزة',
    );
    final requests = payload['requests'];
    if (requests is! List) return [];
    return requests
        .whereType<Map>()
        .map((item) => Map<String, dynamic>.from(item))
        .toList(growable: false);
  }

  Future<Map<String, dynamic>> decideDeviceRegistration({
    required String deviceId,
    required bool approve,
    String? reason,
  }) async {
    if (_currentUser == null) await initialize();
    if (_currentUser == null) throw Exception('سجّل الدخول أولاً.');
    if (!await isDeviceRegistrationApprovalEnabled()) {
      throw Exception('إدارة طلبات الأجهزة غير مفعّلة حالياً.');
    }
    final jwt = await _api.createJwt();
    if (jwt.isEmpty) throw Exception('تعذر إنشاء رمز جلسة آمن.');
    final response = await _api.executeFunction(
      path: '/device-registration/$deviceId/${approve ? 'approve' : 'reject'}',
      method: 'POST',
      body: approve ? '{}' : jsonEncode({'reason': reason?.trim() ?? ''}),
      headers: {'X-Appwrite-User-JWT': jwt},
    );
    return _decodeFunctionResponse(
      response,
      expectedStatus: 200,
      fallback: approve ? 'تعذر اعتماد الجهاز' : 'تعذر رفض الجهاز',
    );
  }

  Future<bool> isRegistrationSubmissionEnabled() async {
    if (!isSignedIn) return false;
    try {
      final response = await _api.executeFunction(
        path: '/health',
        method: 'GET',
      );
      if (response.statusCode != 200) return false;
      final decoded = jsonDecode(response.body);
      if (decoded is! Map) return false;
      return decoded['officeRegistrationSubmission'] == 'enabled';
    } catch (_) {
      return false;
    }
  }

  Future<List<Map<String, dynamic>>> listMyRegistrationRequests() async {
    if (_currentUser == null) await initialize();
    if (_currentUser == null) throw Exception('سجّل الدخول أولاً.');
    if (!await isRegistrationSubmissionEnabled()) return [];

    final jwt = await _api.createJwt();
    if (jwt.isEmpty) throw Exception('تعذر إنشاء رمز جلسة آمن.');
    final response = await _api.executeFunction(
      path: '/registration-requests',
      method: 'GET',
      headers: {'X-Appwrite-User-JWT': jwt},
    );

    Map<String, dynamic> payload = {};
    try {
      final decoded = jsonDecode(response.body);
      if (decoded is Map) payload = Map<String, dynamic>.from(decoded);
    } catch (_) {}
    if (response.statusCode != 200 || payload['ok'] != true) {
      final message = payload['message']?.toString();
      throw Exception(message?.isNotEmpty == true
          ? message
          : 'تعذر تحميل طلبات التسجيل (رمز ${response.statusCode}).');
    }
    final requests = payload['requests'];
    if (requests is! List) return [];
    return requests
        .whereType<Map>()
        .map((item) => Map<String, dynamic>.from(item))
        .toList(growable: false);
  }

  Future<Map<String, dynamic>> submitRegistrationRequest({
    required String officeName,
    String phone = '',
    String address = '',
    String? idempotencyKey,
  }) async {
    if (_currentUser == null) await initialize();
    if (_currentUser == null) throw Exception('سجّل الدخول أولاً.');
    if (!await isRegistrationSubmissionEnabled()) {
      throw Exception('استقبال طلبات تسجيل المكاتب غير مفعّل حالياً.');
    }

    final jwt = await _api.createJwt();
    if (jwt.isEmpty) throw Exception('تعذر إنشاء رمز جلسة آمن.');
    final operationKey = idempotencyKey ?? 'registration-${const Uuid().v4()}';
    final response = await _api.executeFunction(
      path: '/registration-requests',
      method: 'POST',
      body: jsonEncode({
        'requestedOfficeName': officeName.trim(),
        'phone': phone.trim(),
        'address': address.trim(),
      }),
      headers: {
        'X-Appwrite-User-JWT': jwt,
        'X-Idempotency-Key': operationKey,
      },
    );

    Map<String, dynamic> payload = {};
    try {
      final decoded = jsonDecode(response.body);
      if (decoded is Map) payload = Map<String, dynamic>.from(decoded);
    } catch (_) {}

    if (response.statusCode != 201 || payload['ok'] != true) {
      final message = payload['message']?.toString();
      throw Exception(message?.isNotEmpty == true
          ? message
          : 'تعذر إرسال طلب التسجيل (رمز ${response.statusCode}).');
    }
    return payload;
  }

  void _validateCredentials(String email, String password) {
    if (!email.contains('@') || email.length > 255) {
      throw Exception('أدخل بريداً إلكترونياً صحيحاً.');
    }
    if (password.length < 8 || password.length > 256) {
      throw Exception('كلمة المرور يجب ألا تقل عن 8 أحرف.');
    }
  }
}
