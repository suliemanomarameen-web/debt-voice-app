import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:debt_voice_app/services/appwrite_auth_service.dart';

class FakeApi implements LicensingAuthApi {
  String? session;
  bool failGetUser = false;
  bool failDeleteSession = false;
  bool registrationEnabled = true;
  bool officeAccessEnabled = false;
  int officeAccessStatus = 200;
  Map<String, dynamic> officeAccessPayload = {
    'ok': true,
    'access': 'full',
    'officeId': 'office_1',
    'deviceInstallationId': '123e4567-e89b-42d3-a456-426614174000',
    'canAdd': true,
    'canEdit': true,
    'canDelete': true,
    'serverTime': DateTime.now().toUtc().toIso8601String(),
    'writeLeaseExpiresAt': DateTime.now().toUtc().add(const Duration(hours: 24)).toIso8601String(),
  };
  bool inactiveUser = false;
  int createAccountCalls = 0;
  int createSessionCalls = 0;
  int deleteSessionCalls = 0;
  int createJwtCalls = 0;
  int getUserCalls = 0;
  int clearSessionCalls = 0;
  final List<Map<String, dynamic>> executions = [];

  LicensingUser get user => LicensingUser(
        id: 'user_1',
        name: 'مستخدم اختبار',
        email: 'user@example.com',
        active: !inactiveUser,
        emailVerified: false,
      );

  @override
  void clearSession() {
    clearSessionCalls++;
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
  Future<void> createSession({
    required String email,
    required String password,
  }) async {
    createSessionCalls++;
    session = 'sdk-persisted-cookie';
  }

  @override
  Future<LicensingUser> getCurrentUser() async {
    getUserCalls++;
    if (failGetUser) throw Exception('network unavailable');
    return user;
  }

  @override
  Future<void> deleteCurrentSession() async {
    deleteSessionCalls++;
    if (failDeleteSession) throw Exception('network unavailable');
    session = null;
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
          'ok': true,
          'officeAccessContext': officeAccessEnabled ? 'enabled' : 'disabled',
          'officeRegistrationSubmission': registrationEnabled ? 'enabled' : 'disabled',
          'deviceRegistration': 'enabled',
          'deviceRegistrationApproval': 'enabled',
        }),
      );
    }
    if (path.startsWith('/office-access-context?') && method == 'GET') {
      return LicensingFunctionResponse(
        statusCode: officeAccessStatus,
        body: jsonEncode(officeAccessPayload),
      );
    }
    if (path == '/device-registration-context' && method == 'GET') {
      return const LicensingFunctionResponse(
        statusCode: 200,
        body: '{"ok":true,"offices":[{"officeId":"office_1","officeName":"مكتب صنعاء","officeStatus":"active","role":"primary_admin"}]}',
      );
    }
    if (path == '/device-registration' && method == 'POST') {
      return const LicensingFunctionResponse(
        statusCode: 200,
        body: '{"ok":true,"deviceId":"device_1","deviceStatus":"pending"}',
      );
    }
    if (path.startsWith('/device-registration-requests?') && method == 'GET') {
      return const LicensingFunctionResponse(
        statusCode: 200,
        body: '{"ok":true,"officeId":"office_1","requests":[{"deviceId":"device_2","deviceName":"هاتف","status":"pending"}]}',
      );
    }
    if (path.startsWith('/device-registration/') && method == 'POST') {
      return const LicensingFunctionResponse(
        statusCode: 200,
        body: '{"ok":true,"deviceId":"device_2","deviceStatus":"authorized"}',
      );
    }
    if (path == '/registration-requests' && method == 'GET') {
      return const LicensingFunctionResponse(
        statusCode: 200,
        body: '{"ok":true,"total":1,"requests":[{"id":"request_1","officeName":"مكتب صنعاء","status":"pending"}]}',
      );
    }
    return const LicensingFunctionResponse(
      statusCode: 201,
      body: '{"ok":true,"registrationRequestId":"request_1","status":"pending"}',
    );
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const secureStorageChannel = MethodChannel('plugins.it_nomads.com/flutter_secure_storage');
  secureStorageChannel.setMockMethodCallHandler((call) async => null);

  group('AppwriteAuthService', () {
    test('restores a session persisted by the Appwrite SDK cookie jar', () async {
      final api = FakeApi()..session = 'persisted-cookie';
      final service = AppwriteAuthService.forTesting(api: api);

      final user = await service.initialize();

      expect(user?.id, 'user_1');
      expect(api.getUserCalls, 1);
      expect(service.isSignedIn, isTrue);
      expect(api.clearSessionCalls, 0);
    });

    test('clears an inactive persisted session', () async {
      final api = FakeApi()..inactiveUser = true;
      final service = AppwriteAuthService.forTesting(api: api);

      final user = await service.initialize();

      expect(user, isNull);
      expect(api.session, isNull);
      expect(api.clearSessionCalls, 1);
    });

    test('does not cache a failed session restore as signed out', () async {
      final api = FakeApi()..failGetUser = true;
      final service = AppwriteAuthService.forTesting(api: api);

      await expectLater(service.initialize(), throwsA(isA<Exception>()));
      expect(service.isSignedIn, isFalse);

      api.failGetUser = false;
      final restored = await service.initialize();
      expect(restored?.id, 'user_1');
      expect(api.getUserCalls, 2);
    });

    test('revokes an inactive account session after sign-in', () async {
      final api = FakeApi()..inactiveUser = true;
      final service = AppwriteAuthService.forTesting(api: api);

      await expectLater(
        service.signIn(email: 'user@example.com', password: 'password123'),
        throwsA(isA<Exception>()),
      );

      expect(api.deleteSessionCalls, 1);
      expect(api.session, isNull);
      expect(service.isSignedIn, isFalse);
    });

    test('does not claim local sign-out when Appwrite cannot revoke the session', () async {
      final api = FakeApi();
      final service = AppwriteAuthService.forTesting(api: api);
      await service.signIn(email: 'user@example.com', password: 'password123');
      api.failDeleteSession = true;

      await expectLater(service.signOut(), throwsA(isA<Exception>()));

      expect(service.isSignedIn, isTrue);
      expect(api.session, 'sdk-persisted-cookie');
      expect(api.deleteSessionCalls, 1);
    });

    test('signs in and lets the SDK persist the session cookie', () async {
      final api = FakeApi();
      final service = AppwriteAuthService.forTesting(api: api);

      final user = await service.signIn(
        email: ' USER@example.com ',
        password: 'password123',
      );

      expect(user.id, 'user_1');
      expect(api.createSessionCalls, 1);
      expect(api.session, 'sdk-persisted-cookie');
      expect(service.isSignedIn, isTrue);
    });

    test('creates an Appwrite account and signs in', () async {
      final api = FakeApi();
      final service = AppwriteAuthService.forTesting(api: api);

      final user = await service.signUp(
        name: ' مستخدم جديد ',
        email: 'NEW@example.com',
        password: 'password123',
      );

      expect(api.createAccountCalls, 1);
      expect(api.createSessionCalls, 1);
      expect(user.id, 'user_1');
      expect(api.session, 'sdk-persisted-cookie');
    });

    test('submits registration with a short-lived JWT and idempotency key', () async {
      final api = FakeApi();
      final service = AppwriteAuthService.forTesting(api: api);
      await service.signIn(email: 'user@example.com', password: 'password123');

      final result = await service.submitRegistrationRequest(
        officeName: 'مكتب صنعاء',
        phone: '777000000',
        address: 'صنعاء',
        idempotencyKey: 'registration-stable-key',
      );

      expect(result['registrationRequestId'], 'request_1');
      expect(api.createJwtCalls, 1);
      final execution = api.executions.last;
      expect(execution['path'], '/registration-requests');
      expect(execution['method'], 'POST');
      expect(execution['headers']['X-Appwrite-User-JWT'], 'short-lived-user-jwt');
      expect(execution['headers']['X-Idempotency-Key'], 'registration-stable-key');
      expect(jsonDecode(execution['body']), {
        'requestedOfficeName': 'مكتب صنعاء',
        'phone': '777000000',
        'address': 'صنعاء',
      });
    });

    test('does not submit while server registration gate is disabled', () async {
      final api = FakeApi()..registrationEnabled = false;
      final service = AppwriteAuthService.forTesting(api: api);
      await service.signIn(email: 'user@example.com', password: 'password123');

      await expectLater(
        service.submitRegistrationRequest(officeName: 'مكتب صنعاء'),
        throwsA(isA<Exception>()),
      );
      expect(api.createJwtCalls, 0);
      expect(api.executions.last['path'], '/health');
    });


    test("loads only the authenticated user's registration history", () async {
      final api = FakeApi();
      final service = AppwriteAuthService.forTesting(api: api);
      await service.signIn(email: 'user@example.com', password: 'password123');

      final requests = await service.listMyRegistrationRequests();

      expect(requests, hasLength(1));
      expect(requests.single['id'], 'request_1');
      expect(api.createJwtCalls, 1);
      final execution = api.executions.last;
      expect(execution['path'], '/registration-requests');
      expect(execution['method'], 'GET');
      expect(execution['headers']['X-Appwrite-User-JWT'], 'short-lived-user-jwt');
    });

    test('signs out and asks Appwrite to revoke the persistent session', () async {
      final api = FakeApi();
      final service = AppwriteAuthService.forTesting(api: api);
      await service.signIn(email: 'user@example.com', password: 'password123');

      await service.signOut();

      expect(api.deleteSessionCalls, 1);
      expect(api.session, isNull);
      expect(service.isSignedIn, isFalse);
    });

    test('loads server office access context using the authenticated user JWT', () async {
      final api = FakeApi()..officeAccessEnabled = true;
      final service = AppwriteAuthService.forTesting(api: api);
      await service.signIn(email: 'user@example.com', password: 'password123');

      final context = await service.getOfficeAccessContext(
        officeIdOverride: 'office_1',
        deviceInstallationIdOverride: '123e4567-e89b-42d3-a456-426614174000',
      );

      expect(context?['access'], 'full');
      expect(context?['canAdd'], true);
      expect(api.createJwtCalls, 1);
      final execution = api.executions.last;
      expect(execution['path'], contains('/office-access-context?officeId=office_1'));
      expect(execution['path'], contains('deviceInstallationId=123e4567'));
      expect(execution['method'], 'GET');
      expect(execution['headers']['X-Appwrite-User-JWT'], 'short-lived-user-jwt');
    });

    test('does not call access endpoint when server enforcement is explicitly disabled', () async {
      final api = FakeApi();
      final service = AppwriteAuthService.forTesting(api: api);
      await service.signIn(email: 'user@example.com', password: 'password123');

      final context = await service.getOfficeAccessContext(
        officeIdOverride: 'office_1',
        deviceInstallationIdOverride: '123e4567-e89b-42d3-a456-426614174000',
      );

      expect(context, isNull);
      expect(api.createJwtCalls, 0);
      expect(api.executions.last['path'], '/health');
    });

    test('preserves read-only and blocked server decisions without promoting them', () async {
      final api = FakeApi()
        ..officeAccessEnabled = true
        ..officeAccessPayload = {
          'ok': true,
          'access': 'read_only',
          'officeId': 'office_1',
          'deviceInstallationId': '123e4567-e89b-42d3-a456-426614174000',
          'canView': true,
          'canPrint': true,
          'canAdd': false,
          'canEdit': false,
          'canDelete': false,
          'writeLeaseExpiresAt': null,
        };
      final service = AppwriteAuthService.forTesting(api: api);
      await service.signIn(email: 'user@example.com', password: 'password123');

      final context = await service.getOfficeAccessContext(
        officeIdOverride: 'office_1',
        deviceInstallationIdOverride: '123e4567-e89b-42d3-a456-426614174000',
      );

      expect(context?['access'], 'read_only');
      expect(context?['canView'], true);
      expect(context?['canAdd'], false);
    });

    test('loads office memberships for device enrollment using a short-lived JWT', () async {
      final api = FakeApi();
      final service = AppwriteAuthService.forTesting(api: api);
      await service.signIn(email: 'user@example.com', password: 'password123');

      final offices = await service.getDeviceRegistrationOffices();

      expect(offices.single['role'], 'primary_admin');
      expect(api.executions.last['path'], '/device-registration-context');
      expect(api.executions.last['headers']['X-Appwrite-User-JWT'], 'short-lived-user-jwt');
    });

    test('registers this device without sending any client-supplied role or status', () async {
      final api = FakeApi();
      final service = AppwriteAuthService.forTesting(api: api);
      await service.signIn(email: 'user@example.com', password: 'password123');

      final result = await service.registerDevice(
        officeId: 'office_1',
        deviceInstallationId: '123e4567-e89b-42d3-a456-426614174000',
        deviceName: 'هاتف الاختبار',
        appVersion: '1.0.101',
        platform: 'android',
      );

      expect(result['deviceStatus'], 'pending');
      final execution = api.executions.last;
      expect(execution['path'], '/device-registration');
      expect(jsonDecode(execution['body']), {
        'officeId': 'office_1',
        'deviceInstallationId': '123e4567-e89b-42d3-a456-426614174000',
        'deviceName': 'هاتف الاختبار',
        'appVersion': '1.0.101',
        'platform': 'android',
      });
      expect(jsonDecode(execution['body']).containsKey('role'), isFalse);
    });

    test('loads pending requests and submits office-primary-admin decisions', () async {
      final api = FakeApi();
      final service = AppwriteAuthService.forTesting(api: api);
      await service.signIn(email: 'user@example.com', password: 'password123');

      final requests = await service.listPendingDeviceRequests(officeId: 'office_1');
      expect(requests.single['deviceId'], 'device_2');

      final approved = await service.decideDeviceRegistration(
        deviceId: 'device_2',
        approve: true,
      );
      expect(approved['deviceStatus'], 'authorized');
      expect(api.executions.last['path'], '/device-registration/device_2/approve');

      await service.decideDeviceRegistration(
        deviceId: 'device_2',
        approve: false,
        reason: 'جهاز غير معروف',
      );
      expect(api.executions.last['path'], '/device-registration/device_2/reject');
      expect(jsonDecode(api.executions.last['body']), {'reason': 'جهاز غير معروف'});
    });
  });
}
