import 'package:flutter_test/flutter_test.dart';
import 'package:debt_voice_app/services/office_access_lease.dart';

void main() {
  final localStart = DateTime.utc(2026, 12, 8, 12);
  final serverStart = DateTime.utc(2026, 12, 8, 9);

  Map<String, dynamic> serverPayload({
    String access = 'full',
    String? serverTime,
    String? expiry,
  }) =>
      {
        'ok': true,
        'access': access,
        'officeId': 'office_1',
        'deviceInstallationId': '123e4567-e89b-42d3-a456-426614174000',
        'serverTime': serverTime ?? serverStart.toIso8601String(),
        'writeLeaseExpiresAt':
            expiry ?? serverStart.add(const Duration(hours: 24)).toIso8601String(),
        'canView': true,
        'canPrint': true,
        'canViewReports': true,
        'canAdd': true,
        'canEdit': true,
        'canDelete': true,
      };

  test('uses the server-issued duration and anchors it to local receipt time', () {
    final issued = OfficeAccessLease.issue(
      serverPayload(),
      localNow: localStart,
    );

    expect(issued['access'], 'full');
    expect(issued['_leaseReceivedLocalAt'], localStart.toIso8601String());
    expect(issued['_leaseLastObservedLocalAt'], localStart.toIso8601String());
    expect(issued['_leaseDurationMs'], const Duration(hours: 24).inMilliseconds);
  });

  test('subtracts request latency so response transit cannot extend the lease', () {
    final issued = OfficeAccessLease.issue(
      serverPayload(),
      localNow: localStart,
      requestElapsedMilliseconds: const Duration(minutes: 10).inMilliseconds,
    );

    expect(issued['access'], 'full');
    expect(
      issued['_leaseDurationMs'],
      const Duration(hours: 23, minutes: 50).inMilliseconds,
    );
  });

  test('fails closed to read-only when server lease timestamps are missing', () {
    final issued = OfficeAccessLease.issue(
      serverPayload()..remove('serverTime'),
      localNow: localStart,
    );

    expect(issued['access'], 'read_only');
    expect(issued['code'], 'offline_write_lease_invalid');
    expect(issued['canView'], true);
    expect(issued['canPrint'], true);
    expect(issued['canAdd'], false);
    expect(issued['canEdit'], false);
    expect(issued['canDelete'], false);
  });

  test('rejects a server lease longer than 24 hours', () {
    final issued = OfficeAccessLease.issue(
      serverPayload(
        expiry: serverStart.add(const Duration(hours: 24, seconds: 1)).toIso8601String(),
      ),
      localNow: localStart,
    );

    expect(issued['access'], 'read_only');
    expect(issued['code'], 'offline_write_lease_invalid');
    expect(issued['canAdd'], false);
  });

  test('accepts a valid cached lease and advances the local clock watermark', () {
    final issued = OfficeAccessLease.issue(serverPayload(), localNow: localStart);
    final checkedAt = localStart.add(const Duration(hours: 2));
    final validated = OfficeAccessLease.validateCached(issued, localNow: checkedAt);

    expect(validated?['access'], 'full');
    expect(validated?['canAdd'], true);
    expect(validated?['_leaseLastObservedLocalAt'], checkedAt.toIso8601String());
  });

  test('downgrades to read-only after the device clock moves backwards', () {
    final issued = OfficeAccessLease.issue(serverPayload(), localNow: localStart);
    final observed = OfficeAccessLease.validateCached(
      issued,
      localNow: localStart.add(const Duration(hours: 3)),
    )!;
    final rolledBack = OfficeAccessLease.validateCached(
      observed,
      localNow: localStart.add(const Duration(hours: 2)),
    );

    expect(rolledBack?['access'], 'read_only');
    expect(rolledBack?['code'], 'offline_clock_rollback');
    expect(rolledBack?['canView'], true);
    expect(rolledBack?['canPrint'], true);
    expect(rolledBack?['canAdd'], false);
    expect(rolledBack?['canEdit'], false);
    expect(rolledBack?['canDelete'], false);
  });

  test('downgrades to read-only at the exact local lease expiry', () {
    final issued = OfficeAccessLease.issue(serverPayload(), localNow: localStart);
    final expired = OfficeAccessLease.validateCached(
      issued,
      localNow: localStart.add(const Duration(hours: 24)),
    );

    expect(expired?['access'], 'read_only');
    expect(expired?['code'], 'offline_write_lease_expired');
    expect(expired?['canAdd'], false);
  });

  test('fails closed when local lease metadata is missing or malformed', () {
    final issued = OfficeAccessLease.issue(serverPayload(), localNow: localStart)
      ..remove('_leaseDurationMs');
    final validated = OfficeAccessLease.validateCached(issued, localNow: localStart);

    expect(validated?['access'], 'read_only');
    expect(validated?['code'], 'offline_write_lease_invalid');
    expect(validated?['canDelete'], false);
  });

  test('preserves explicit server read-only decisions', () {
    final issued = OfficeAccessLease.issue(
      serverPayload(access: 'read_only'),
      localNow: localStart,
    );

    expect(issued['access'], 'read_only');
    expect(issued['canView'], true);
    expect(issued['canPrint'], true);
    expect(issued['canAdd'], false);
  });
}
