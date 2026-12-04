import 'dart:convert';

import 'package:appwrite/appwrite.dart';
import 'package:appwrite/enums.dart' as enums;
import 'package:appwrite/models.dart' as models;
import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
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
  void setSession(String secret);
  void clearSession();
  Future<void> createAccount({
    required String email,
    required String password,
    required String name,
  });
  Future<String> createSession({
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
}

abstract class LicensingSessionStore {
  Future<String?> read();
  Future<void> write(String secret);
  Future<void> delete();
}

class FlutterLicensingSessionStore implements LicensingSessionStore {
  static const _storage = FlutterSecureStorage();
  static const _sessionKey = 'appwrite_licensing_session_secret';

  @override
  Future<String?> read() => _storage.read(key: _sessionKey);

  @override
  Future<void> write(String secret) =>
      _storage.write(key: _sessionKey, value: secret);

  @override
  Future<void> delete() => _storage.delete(key: _sessionKey);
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
  void setSession(String secret) {
    _client.setSession(secret);
  }

  @override
  void clearSession() {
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
  Future<String> createSession({
    required String email,
    required String password,
  }) async {
    final session = await _account.createEmailPasswordSession(
      email: email,
      password: password,
    );
    return session.secret;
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
}

class AppwriteAuthService {
  AppwriteAuthService._({
    required LicensingAuthApi api,
    required LicensingSessionStore store,
  })  : _api = api,
        _store = store;

  static final AppwriteAuthService instance = AppwriteAuthService._(
    api: AppwriteLicensingAuthApi(),
    store: FlutterLicensingSessionStore(),
  );

  @visibleForTesting
  AppwriteAuthService.forTesting({
    required LicensingAuthApi api,
    required LicensingSessionStore store,
  })  : _api = api,
        _store = store;

  final LicensingAuthApi _api;
  final LicensingSessionStore _store;

  LicensingUser? _currentUser;
  bool _initialized = false;

  LicensingUser? get currentUser => _currentUser;
  bool get isSignedIn => _currentUser != null;

  Future<LicensingUser?> initialize() async {
    if (_initialized) return _currentUser;
    _initialized = true;
    String? secret;
    try {
      secret = await _store.read();
    } catch (_) {
      _initialized = false;
      rethrow;
    }
    if (secret == null || secret.isEmpty) return null;

    try {
      _api.setSession(secret);
      _currentUser = await _api.getCurrentUser();
      if (_currentUser?.active != true) {
        await _clearLocalSession();
      }
    } catch (_) {
      await _clearLocalSession();
    }
    return _currentUser;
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
    final secret = await _api.createSession(
      email: cleanEmail,
      password: password,
    );
    if (secret.isEmpty) throw Exception('لم تُنشأ جلسة Appwrite صالحة.');
    try {
      _api.setSession(secret);
      await _store.write(secret);
      final user = await _api.getCurrentUser();
      if (!user.active) throw Exception('حساب Appwrite غير نشط.');
      _currentUser = user;
      _initialized = true;
      return user;
    } catch (_) {
      await _clearLocalSession();
      rethrow;
    }
  }

  Future<void> signOut() async {
    try {
      if (_currentUser != null) await _api.deleteCurrentSession();
    } catch (_) {
      // Clear the local session even when the network is unavailable.
    } finally {
      await _clearLocalSession();
    }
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

  Future<Map<String, dynamic>> submitRegistrationRequest({
    required String officeName,
    String phone = '',
    String address = '',
  }) async {
    if (_currentUser == null) await initialize();
    if (_currentUser == null) throw Exception('سجّل الدخول أولاً.');
    if (!await isRegistrationSubmissionEnabled()) {
      throw Exception('استقبال طلبات تسجيل المكاتب غير مفعّل حالياً.');
    }

    final jwt = await _api.createJwt();
    if (jwt.isEmpty) throw Exception('تعذر إنشاء رمز جلسة آمن.');
    final idempotencyKey = 'registration-${const Uuid().v4()}';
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
        'X-Idempotency-Key': idempotencyKey,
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

  Future<void> _clearLocalSession() async {
    _currentUser = null;
    _api.clearSession();
    await _store.delete();
    _initialized = true;
  }
}
