import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:debt_voice_app/services/appwrite_auth_service.dart';

class FakeApi implements LicensingAuthApi {
  String? session;
  bool failGetUser = false;
  bool failDeleteSession = false;
  bool registrationEnabled = true;
  bool paymentEnabled = true;
  bool inactiveUser = false;
  int createAccountCalls = 0;
  int createSessionCalls = 0;
  int deleteSessionCalls = 0;
  int createJwtCalls = 0;
  int getUserCalls = 0;
  int clearSessionCalls = 0;
  final List<Map<String, dynamic>> executions = [];
  final List<Map<String, dynamic>> uploads = [];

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
  Future<void> uploadPaymentProof({
    required String bucketId,
    required String fileId,
    required String fileName,
    required String contentType,
    required String userId,
    String? path,
    List<int>? bytes,
  }) async {
    uploads.add({
      'bucketId': bucketId,
      'fileId': fileId,
      'fileName': fileName,
      'contentType': contentType,
      'userId': userId,
      'path': path,
      'bytes': bytes,
    });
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
          'officePaymentSubmission': paymentEnabled ? 'enabled' : 'disabled',
          'deviceRegistration': 'enabled',
          'deviceRegistrationApproval': 'enabled',
        }),
      );
    }
    if (path == '/office-payment-context' && method == 'GET') {
      return const LicensingFunctionResponse(
        statusCode: 200,
        body: '{"ok":true,"offices":[{"officeId":"office_1","officeName":"مكتب صنعاء"}],"plans":[{"planId":"plan_monthly","planName":"شهري","billingPeriod":"monthly","priceMinorUnits":5000,"currency":"YER","deviceLimit":3}],"paymentMethods":["bank_transfer","mobile_money","cash","other"],"maxProofBytes":10485760}',
      );
    }
    if (path == '/office-payment-upload-intents' && method == 'POST') {
      return const LicensingFunctionResponse(
        statusCode: 200,
        body: '{"ok":true,"fileId":"proof_1","bucketId":"payment-proofs","expiresAt":"2026-12-08T20:00:00.000Z","maxFileBytes":10485760}',
      );
    }
    if (path == '/office-payments' && method == 'POST') {
      return const LicensingFunctionResponse(
        statusCode: 200,
        body: '{"ok":true,"paymentId":"payment_1","subscriptionId":"subscription_1","status":"pending"}',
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

    test('loads pending-office payment context only when the server gate is enabled', () async {
      final api = FakeApi();
      final service = AppwriteAuthService.forTesting(api: api);
      await service.signIn(email: 'user@example.com', password: 'password123');

      final context = await service.getOfficePaymentContext();

      expect(context['offices'], hasLength(1));
      expect((context['plans'] as List).single['planId'], 'plan_monthly');
      expect(api.executions.last['path'], '/office-payment-context');
      expect(api.executions.last['method'], 'GET');
      expect(api.executions.last['headers']['X-Appwrite-User-JWT'], 'short-lived-user-jwt');
    });

    test('creates a payment upload intent with the authenticated user JWT', () async {
      final api = FakeApi();
      final service = AppwriteAuthService.forTesting(api: api);
      await service.signIn(email: 'user@example.com', password: 'password123');

      final intent = await service.createOfficePaymentUploadIntent(officeId: 'office_1');

      expect(intent['fileId'], 'proof_1');
      expect(intent['bucketId'], 'payment-proofs');
      expect(api.executions.last['path'], '/office-payment-upload-intents');
      expect(api.executions.last['method'], 'POST');
      expect(jsonDecode(api.executions.last['body']), {'officeId': 'office_1'});
      expect(api.executions.last['headers']['X-Appwrite-User-JWT'], 'short-lived-user-jwt');
    });

    test('uploads proof through the signed-in Appwrite session and binds it to the current user', () async {
      final api = FakeApi();
      final service = AppwriteAuthService.forTesting(api: api);
      await service.signIn(email: 'user@example.com', password: 'password123');

      await service.uploadOfficePaymentProof(
        bucketId: 'payment-proofs',
        fileId: 'proof_1',
        fileName: 'receipt.pdf',
        contentType: 'application/pdf',
        bytes: [1, 2, 3],
      );

      expect(api.uploads.single['bucketId'], 'payment-proofs');
      expect(api.uploads.single['fileId'], 'proof_1');
      expect(api.uploads.single['userId'], 'user_1');
      expect(api.uploads.single['contentType'], 'application/pdf');
      expect(api.uploads.single['bytes'], [1, 2, 3]);
    });

    test('submits payment with a JWT and idempotency key but no client role or approval', () async {
      final api = FakeApi();
      final service = AppwriteAuthService.forTesting(api: api);
      await service.signIn(email: 'user@example.com', password: 'password123');

      final result = await service.submitOfficePayment(
        officeId: 'office_1',
        planId: 'plan_monthly',
        paymentMethod: 'bank_transfer',
        paymentReference: 'TRANSFER-123',
        proofFileId: 'proof_1',
        uploadIntentId: 'proof_1',
        idempotencyKey: 'payment-submission-key-1',
      );

      expect(result['status'], 'pending');
      final execution = api.executions.last;
      expect(execution['path'], '/office-payments');
      expect(execution['method'], 'POST');
      expect(execution['headers']['X-Appwrite-User-JWT'], 'short-lived-user-jwt');
      expect(execution['headers']['X-Idempotency-Key'], 'payment-submission-key-1');
      final body = jsonDecode(execution['body']);
      expect(body, {
        'officeId': 'office_1',
        'planId': 'plan_monthly',
        'paymentMethod': 'bank_transfer',
        'paymentReference': 'TRANSFER-123',
        'proofFileId': 'proof_1',
        'uploadIntentId': 'proof_1',
      });
      expect(body.containsKey('role'), isFalse);
      expect(body.containsKey('reviewDecision'), isFalse);
    });

    test('does not load payment context or submit when the server payment gate is disabled', () async {
      final api = FakeApi()..paymentEnabled = false;
      final service = AppwriteAuthService.forTesting(api: api);
      await service.signIn(email: 'user@example.com', password: 'password123');

      await expectLater(service.getOfficePaymentContext(), throwsA(isA<Exception>()));
      expect(api.createJwtCalls, 0);
      expect(api.executions.last['path'], '/health');
    });
  });
}
