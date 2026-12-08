/// Validates the bounded offline lease issued by the licensing server.
///
/// The server provides the authoritative lease duration. The client stores
/// the local receipt time and a monotonic wall-clock watermark in secure
/// storage. A local clock rollback invalidates offline write access rather
/// than extending the server-issued lease.
class OfficeAccessLease {
  static const int maxLeaseMilliseconds = 24 * 60 * 60 * 1000;

  static DateTime? _parse(Object? value) {
    if (value is! String || value.isEmpty) return null;
    final parsed = DateTime.tryParse(value);
    return parsed?.toUtc();
  }

  static Map<String, dynamic> issue(
    Map<String, dynamic> serverPayload, {
    DateTime? localNow,
    int requestElapsedMilliseconds = 0,
  }) {
    final result = Map<String, dynamic>.from(serverPayload);
    if (result['access'] == 'read_only') {
      return _readOnly(result, result['code']?.toString() ?? 'read_only');
    }
    if (result['access'] == 'blocked') {
      return {
        ...result,
        'canView': false,
        'canPrint': false,
        'canViewReports': false,
        'canAdd': false,
        'canEdit': false,
        'canDelete': false,
      };
    }
    if (result['access'] != 'full') return _readOnly(result, 'offline_access_invalid');

    final serverTime = _parse(result['serverTime']);
    final serverExpiry = _parse(result['writeLeaseExpiresAt']);
    if (serverTime == null || serverExpiry == null) {
      return _readOnly(result, 'offline_write_lease_invalid');
    }

    final serverDuration = serverExpiry.difference(serverTime).inMilliseconds;
    if (requestElapsedMilliseconds < 0 ||
        requestElapsedMilliseconds >= serverDuration) {
      return _readOnly(result, 'offline_write_lease_invalid');
    }
    final duration = serverDuration - requestElapsedMilliseconds;
    if (duration <= 0 || duration > maxLeaseMilliseconds) {
      return _readOnly(result, 'offline_write_lease_invalid');
    }

    final receivedAt = (localNow ?? DateTime.now()).toUtc();
    final stamp = receivedAt.toIso8601String();
    return {
      ...result,
      '_leaseReceivedLocalAt': stamp,
      '_leaseLastObservedLocalAt': stamp,
      '_leaseDurationMs': duration,
    };
  }

  /// Returns a renewed local watermark, a read-only downgrade, or null when
  /// the supplied payload is not a usable cached lease.
  static Map<String, dynamic>? validateCached(
    Map<String, dynamic> cachedPayload, {
    DateTime? localNow,
  }) {
    final result = Map<String, dynamic>.from(cachedPayload);
    final access = result['access'];
    if (access == 'read_only') {
      return _readOnly(result, result['code']?.toString() ?? 'read_only');
    }
    if (access == 'blocked') {
      return {
        ...result,
        'canView': false,
        'canPrint': false,
        'canViewReports': false,
        'canAdd': false,
        'canEdit': false,
        'canDelete': false,
      };
    }
    if (access != 'full') return null;

    final receivedAt = _parse(result['_leaseReceivedLocalAt']);
    final lastObservedAt = _parse(result['_leaseLastObservedLocalAt']);
    final duration = result['_leaseDurationMs'];
    if (receivedAt == null ||
        lastObservedAt == null ||
        duration is! int ||
        duration <= 0 ||
        duration > maxLeaseMilliseconds) {
      return _readOnly(result, 'offline_write_lease_invalid');
    }

    final now = (localNow ?? DateTime.now()).toUtc();
    if (now.isBefore(lastObservedAt) || now.isBefore(receivedAt)) {
      return _readOnly(result, 'offline_clock_rollback');
    }

    final expiresAt = receivedAt.add(Duration(milliseconds: duration));
    if (!now.isBefore(expiresAt)) {
      return _readOnly(result, 'offline_write_lease_expired');
    }

    result['_leaseLastObservedLocalAt'] = now.toIso8601String();
    return result;
  }

  static Map<String, dynamic> _readOnly(
    Map<String, dynamic> source,
    String code,
  ) {
    return {
      ...source,
      'access': 'read_only',
      'code': code,
      'canView': true,
      'canPrint': true,
      'canViewReports': true,
      'canAdd': false,
      'canEdit': false,
      'canDelete': false,
      'writeLeaseExpiresAt': null,
    };
  }
}
