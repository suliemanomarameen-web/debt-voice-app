import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:debt_voice_app/services/appwrite_auth_service.dart';

class FakeApi implements LicensingAuthApi {
  String? session;
  bool failGetUser = false;
  bool registrationEnabled = true;
  int createAccountCalls = 0;
  int createSessionCalls = 0;
  int deleteSessionCalls = 0;
  int createJwtCalls = 0;
  final List<Map<String, dynamic>> executions = [];

  final LicensingUser user = const LicensingUser(
    id: 'user_1',
    name: 'مستخدم اختبار',
    email: 'user@example.com',
    active: true,
    emailVerified: false,
  );

  @override
  void setSession(String secret) {
    session = secret;
  }

  @override
  void clearSession() {
    session = null;
  }

  @override
  Future<void> createAccount({
    required String email,
    required String password,
    required String name,
  }) async {
    createAccountCalls++;
  }

  @override
  Future<String> createSession({
    required String email,
    required String password,
  }) async {
    createSessionCalls++;
    return 'session-secret';
  }

  @override
  Future<LicensingUser> getCurrentUser() async {
    if (failGetUser) throw Exception('expired session');
    return user;
  }

  @override
  Future<void> deleteCurrentSession() async {
    deleteSessionCalls++;
  }

  @override
  Future<String> createJwt() async {
    createJwtCalls++;
    return 'short-lived-user-jwt';
  }

  @override
  Future<LicensingFunctionResponse> executeFunction({
    required String path,
    required String method,
    String? body,
    Map<String, String> headers = const {},
  }) async {
    executions.add({
      'path': path,
      'method': method,
      'body': body,
      'headers': headers,
    });
    if (path == '/health') {
      return LicensingFunctionResponse(
        statusCode: 200,
        body: jsonEncode({
          'officeRegistrationSubmission': registrationEnabled ? 'enabled' : 'disabled',
        }),
      );
    }
    return const LicensingFunctionResponse(
      statusCode: 201,
      body: '{"ok":true,"registrationRequestId":"request_1","status":"pending"}',
    );
  }
}

class FakeStore implements LicensingSessionStore {
  String? secret;
  int deletes = 0;

  @override
  Future<String?> read() async => secret;

  @override
  Future<void> write(String value) async {
    secret = value;
  }

  @override
  Future<void> delete() async {
    secret = null;
    deletes++;
  }
}

void main() {
  group('AppwriteAuthService', () {
    test('restores a saved session securely', () async {
      final api = FakeApi();
      final store = FakeStore()..secret = 'saved-secret';
      final service = AppwriteAuthService.forTesting(api: api, store: store);

      final user = await service.initialize();

      expect(user?.id, 'user_1');
      expect(api.session, 'saved-secret');
      expect(service.isSignedIn, isTrue);
      expect(store.deletes, 0);
    });

    test('clears an expired saved session', () async {
      final api = FakeApi()..failGetUser = true;
      final store = FakeStore()..secret = 'expired-secret';
      final service = AppwriteAuthService.forTesting(api: api, store: store);

      final user = await service.initialize();

      expect(user, isNull);
      expect(api.session, isNull);
      expect(store.secret, isNull);
      expect(store.deletes, 1);
    });

    test('signs in and stores the session secret', () async {
      final api = FakeApi();
      final store = FakeStore();
      final service = AppwriteAuthService.forTesting(api: api, store: store);

      final user = await service.signIn(
        email: ' USER@example.com ',
        password: 'password123',
      );

      expect(user.id, 'user_1');
      expect(api.createSessionCalls, 1);
      expect(api.session, 'session-secret');
      expect(store.secret, 'session-secret');
      expect(service.isSignedIn, isTrue);
    });

    test('creates an Appwrite account and signs in', () async {
      final api = FakeApi();
      final store = FakeStore();
      final service = AppwriteAuthService.forTesting(api: api, store: store);

      final user = await service.signUp(
        name: ' مستخدم جديد ',
        email: 'NEW@example.com',
        password: 'password123',
      );

      expect(api.createAccountCalls, 1);
      expect(api.createSessionCalls, 1);
      expect(user.id, 'user_1');
      expect(store.secret, 'session-secret');
    });

    test('submits registration with a short-lived JWT and idempotency key', () async {
      final api = FakeApi();
      final store = FakeStore();
      final service = AppwriteAuthService.forTesting(api: api, store: store);
      await service.signIn(email: 'user@example.com', password: 'password123');

      final result = await service.submitRegistrationRequest(
        officeName: 'مكتب صنعاء',
        phone: '777000000',
        address: 'صنعاء',
      );

      expect(result['registrationRequestId'], 'request_1');
      expect(api.createJwtCalls, 1);
      final execution = api.executions.last;
      expect(execution['path'], '/registration-requests');
      expect(execution['method'], 'POST');
      expect(execution['headers']['X-Appwrite-User-JWT'], 'short-lived-user-jwt');
      expect((execution['headers']['X-Idempotency-Key'] as String).startsWith('registration-'), isTrue);
      expect(jsonDecode(execution['body']), {
        'requestedOfficeName': 'مكتب صنعاء',
        'phone': '777000000',
        'address': 'صنعاء',
      });
    });

    test('does not submit while server registration gate is disabled', () async {
      final api = FakeApi()..registrationEnabled = false;
      final store = FakeStore();
      final service = AppwriteAuthService.forTesting(api: api, store: store);
      await service.signIn(email: 'user@example.com', password: 'password123');

      await expectLater(
        service.submitRegistrationRequest(officeName: 'مكتب صنعاء'),
        throwsA(isA<Exception>()),
      );
      expect(api.createJwtCalls, 0);
      expect(api.executions.last['path'], '/health');
    });

    test('signs out and clears the saved session', () async {
      final api = FakeApi();
      final store = FakeStore();
      final service = AppwriteAuthService.forTesting(api: api, store: store);
      await service.signIn(email: 'user@example.com', password: 'password123');

      await service.signOut();

      expect(api.deleteSessionCalls, 1);
      expect(api.session, isNull);
      expect(store.secret, isNull);
      expect(service.isSignedIn, isFalse);
    });
  });
}
