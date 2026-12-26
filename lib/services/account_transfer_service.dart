import 'package:uuid/uuid.dart';
import 'package:sqflite/sqflite.dart';

import '../db/database_helper.dart';
import '../services/code_service.dart';
import '../services/device_service.dart';

/// Creates paired account-transfer ledger rows under one shared operation ID.
/// The outgoing row is the only row that owns the unique T code.
class AccountTransferService {
  AccountTransferService._();

  static const String source = 'account_transfer';
  static const Uuid _uuid = Uuid();

  static Future<String> createTransfer({
    required int fromCustomerId,
    required int toCustomerId,
    required double amount,
    required String accountant,
  }) async {
    if (fromCustomerId == toCustomerId) {
      throw ArgumentError('اختر حسابين مختلفين للتحويل');
    }
    if (!amount.isFinite || amount <= 0) {
      throw ArgumentError('أدخل مبلغ تحويل صحيحاً');
    }

    final db = await DatabaseHelper.instance.database;
    final rows = await db.query(
      'customers',
      where: 'id IN (?, ?) AND (is_deleted = 0 OR is_deleted IS NULL)',
      whereArgs: [fromCustomerId, toCustomerId],
    );
    if (rows.length != 2) throw StateError('أحد الحسابين غير موجود أو محذوف');
    final from = rows.firstWhere((r) => r['id'] == fromCustomerId);
    final to = rows.firstWhere((r) => r['id'] == toCustomerId);

    final code = await CodeService.generateCode('transfer');
    final operationId = _uuid.v4();
    final outCloudId = _uuid.v4();
    final inCloudId = _uuid.v4();
    final now = DateTime.now().toUtc().toIso8601String();
    final deviceId = await DeviceService.getDeviceId();

    await db.transaction((txn) async {
      // A transfer reduces the source account balance and increases the
      // destination account balance without consuming D/P/R counters.
      await txn.insert('transactions', {
        'cloud_id': outCloudId,
        'customer_id': fromCustomerId,
        'code': code,
        'accountant': accountant,
        'created_from_device': deviceId,
        'source': source,
        'operation_group_id': operationId,
        'original_transaction_cloud_id': operationId,
        'amount': amount,
        'currency': 'YER',
        'type': 'payment',
        'items': 'تحويل إلى ${to['name']} • $operationId',
        'updated_by': accountant,
        'updated_at': now,
        'last_modified_by': accountant,
        'last_modified_from': deviceId,
        'is_deleted': 0,
        'created_at': now,
      });
      await txn.insert('transactions', {
        'cloud_id': inCloudId,
        'customer_id': toCustomerId,
        'code': null,
        'accountant': accountant,
        'created_from_device': deviceId,
        'source': source,
        'operation_group_id': operationId,
        'original_transaction_cloud_id': outCloudId,
        'amount': amount,
        'currency': 'YER',
        'type': 'debt',
        'items': 'تحويل من ${from['name']} • $operationId',
        'updated_by': accountant,
        'updated_at': now,
        'last_modified_by': accountant,
        'last_modified_from': deviceId,
        'is_deleted': 0,
        'created_at': now,
      });
      if (code != null && code.isNotEmpty) {
        await txn.insert('used_codes', {
          'code': code,
          'type': 'transfer',
          'created_at': now,
        });
      }
    });

    DatabaseHelper.onDataChanged?.call();
    return operationId;
  }

  static Future<void> restoreTransfer({
    required String transactionCloudId,
    required String accountant,
  }) async {
    final db = await DatabaseHelper.instance.database;
    final now = DateTime.now().toUtc().toIso8601String();
    await db.transaction((txn) async {
      final selectedRows = await txn.query(
        'transactions',
        where: "cloud_id = ? AND source = ?",
        whereArgs: [transactionCloudId, source],
        limit: 1,
      );
      if (selectedRows.isEmpty) throw StateError('عملية التحويل غير موجودة');
      final selected = selectedRows.first;
      final selectedId = selected['cloud_id'] as String;
      final linkedId = selected['original_transaction_cloud_id'] as String?;
      if (linkedId == null || linkedId.isEmpty) {
        throw StateError('تعذر تحديد طرفي التحويل');
      }
      final pair = await txn.query(
        'transactions',
        where: "source = ? AND (cloud_id = ? OR original_transaction_cloud_id IN (?, ?))",
        whereArgs: [source, linkedId, selectedId, linkedId],
      );
      final ids = <String>{selectedId};
      for (final row in pair) {
        final id = row['cloud_id'] as String?;
        if (id != null && id.isNotEmpty) ids.add(id);
      }
      if (ids.length != 2) {
        throw StateError('لا يمكن استعادة التحويل؛ أحد طرفيه غير موجود');
      }
      final placeholders = List.filled(ids.length, '?').join(',');
      await txn.update(
        'transactions',
        {
          'is_deleted': 0,
          'deleted_at': null,
          'deleted_by': null,
          'updated_by': accountant,
          'updated_at': now,
        },
        where: 'cloud_id IN ($placeholders)',
        whereArgs: ids.toList(),
      );
    });
    DatabaseHelper.onDataChanged?.call();
  }

  static Future<void> hardDeleteTransfer({
    required String transactionCloudId,
  }) async {
    final db = await DatabaseHelper.instance.database;
    await db.transaction((txn) async {
      final selectedRows = await txn.query(
        'transactions',
        where: "cloud_id = ? AND source = ?",
        whereArgs: [transactionCloudId, source],
        limit: 1,
      );
      if (selectedRows.isEmpty) throw StateError('عملية التحويل غير موجودة');
      final selected = selectedRows.first;
      final selectedId = selected['cloud_id'] as String;
      final linkedId = selected['original_transaction_cloud_id'] as String?;
      if (linkedId == null || linkedId.isEmpty) {
        throw StateError('تعذر تحديد طرفي التحويل');
      }
      final pair = await txn.query(
        'transactions',
        where: "source = ? AND (cloud_id = ? OR original_transaction_cloud_id IN (?, ?))",
        whereArgs: [source, linkedId, selectedId, linkedId],
      );
      final ids = <String>{selectedId};
      final localIds = <int>{selected['id'] as int};
      for (final row in pair) {
        final id = row['cloud_id'] as String?;
        final localId = row['id'] as int?;
        if (id != null && id.isNotEmpty) ids.add(id);
        if (localId != null) localIds.add(localId);
      }
      if (ids.length != 2) {
        throw StateError('لا يمكن حذف التحويل نهائياً؛ أحد طرفيه غير موجود');
      }
      final now = DateTime.now().toUtc().toIso8601String();
      for (final id in ids) {
        await txn.insert(
          'deleted_tombstones',
          {'cloud_id': id, 'type': 'transaction', 'deleted_at': now},
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
      }
      final localPlaceholders = List.filled(localIds.length, '?').join(',');
      final cloudIds = ids.toList();
      final cloudPlaceholders = List.filled(cloudIds.length, '?').join(',');
      await txn.delete(
        'payment_allocations',
        where: 'payment_cloud_id IN ($cloudPlaceholders)',
        whereArgs: cloudIds,
      );
      await txn.delete(
        'transactions',
        where: 'id IN ($localPlaceholders)',
        whereArgs: localIds.toList(),
      );
    });
    DatabaseHelper.onDataChanged?.call();
  }

  /// Soft-deletes both sides as one operation. Passing either row's cloud ID
  /// resolves the shared pair before any changes are made.
  static Future<void> restoreTransfer({
    required String transactionCloudId,
    required String accountant,
  }) async {
    final db = await DatabaseHelper.instance.database;
    final now = DateTime.now().toUtc().toIso8601String();
    await db.transaction((txn) async {
      final selectedRows = await txn.query(
        'transactions',
        where: "cloud_id = ? AND source = ?",
        whereArgs: [transactionCloudId, source],
        limit: 1,
      );
      if (selectedRows.isEmpty) throw StateError('عملية التحويل غير موجودة');
      final selected = selectedRows.first;
      final selectedId = selected['cloud_id'] as String;
      final operationGroupId = selected['operation_group_id'] as String?;
      if (operationGroupId == null || operationGroupId.isEmpty) {
        throw StateError('تعذر تحديد طرفي التحويل');
      }
      final pair = await txn.query(
        'transactions',
        where: 'source = ? AND operation_group_id = ?',
        whereArgs: [source, operationGroupId],
      );
      final ids = <String>{selectedId};
      for (final row in pair) {
        final id = row['cloud_id'] as String?;
        if (id != null && id.isNotEmpty) ids.add(id);
      }
      if (ids.length != 2) {
        throw StateError('لا يمكن استعادة التحويل؛ أحد طرفيه غير موجود');
      }
      final placeholders = List.filled(ids.length, '?').join(',');
      await txn.update(
        'transactions',
        {
          'is_deleted': 0,
          'deleted_at': null,
          'deleted_by': null,
          'updated_by': accountant,
          'updated_at': now,
        },
        where: 'cloud_id IN ($placeholders)',
        whereArgs: ids.toList(),
      );
    });
    DatabaseHelper.onDataChanged?.call();
  }

  static Future<void> hardDeleteTransfer({
    required String transactionCloudId,
  }) async {
    final db = await DatabaseHelper.instance.database;
    await db.transaction((txn) async {
      final selectedRows = await txn.query(
        'transactions',
        where: "cloud_id = ? AND source = ?",
        whereArgs: [transactionCloudId, source],
        limit: 1,
      );
      if (selectedRows.isEmpty) throw StateError('عملية التحويل غير موجودة');
      final selected = selectedRows.first;
      final selectedId = selected['cloud_id'] as String;
      final operationGroupId = selected['operation_group_id'] as String?;
      if (operationGroupId == null || operationGroupId.isEmpty) {
        throw StateError('تعذر تحديد طرفي التحويل');
      }
      final pair = await txn.query(
        'transactions',
        where: 'source = ? AND operation_group_id = ?',
        whereArgs: [source, operationGroupId],
      );
      final ids = <String>{selectedId};
      final localIds = <int>{selected['id'] as int};
      for (final row in pair) {
        final id = row['cloud_id'] as String?;
        final localId = row['id'] as int?;
        if (id != null && id.isNotEmpty) ids.add(id);
        if (localId != null) localIds.add(localId);
      }
      if (ids.length != 2) {
        throw StateError('لا يمكن حذف التحويل نهائياً؛ أحد طرفيه غير موجود');
      }
      final now = DateTime.now().toUtc().toIso8601String();
      for (final id in ids) {
        await txn.insert(
          'deleted_tombstones',
          {'cloud_id': id, 'type': 'transaction', 'deleted_at': now},
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
      }
      final localPlaceholders = List.filled(localIds.length, '?').join(',');
      final cloudIds = ids.toList();
      final cloudPlaceholders = List.filled(cloudIds.length, '?').join(',');
      await txn.delete(
        'payment_allocations',
        where: 'payment_cloud_id IN ($cloudPlaceholders)',
        whereArgs: cloudIds,
      );
      await txn.delete(
        'transactions',
        where: 'id IN ($localPlaceholders)',
        whereArgs: localIds.toList(),
      );
    });
    DatabaseHelper.onDataChanged?.call();
  }

  /// Soft-deletes both sides as one operation. Passing either row's cloud ID
  /// resolves the shared pair before any changes are made.
  static Future<void> cancelTransfer({
    required String transactionCloudId,
    required String accountant,
  }) async {
    final db = await DatabaseHelper.instance.database;
    final now = DateTime.now().toUtc().toIso8601String();
    await db.transaction((txn) async {
      final selectedRows = await txn.query(
        'transactions',
        where: "cloud_id = ? AND source = ?",
        whereArgs: [transactionCloudId, source],
        limit: 1,
      );
      if (selectedRows.isEmpty) throw StateError('عملية التحويل غير موجودة');
      final selected = selectedRows.first;
      final selectedId = selected['cloud_id'] as String;
      final parentOrOperation = selected['original_transaction_cloud_id'] as String?;
      if (parentOrOperation == null || parentOrOperation.isEmpty) {
        throw StateError('معرّف التحويل المشترك غير موجود');
      }

      List<Map<String, Object?>> pair;
      if (selected['type'] == 'payment') {
        pair = await txn.query(
          'transactions',
          where: "source = ? AND original_transaction_cloud_id IN (?, ?)",
          whereArgs: [source, selectedId, parentOrOperation],
        );
      } else {
        pair = await txn.query(
          'transactions',
          where: "source = ? AND (original_transaction_cloud_id = ? OR cloud_id = ?)",
          whereArgs: [source, parentOrOperation, parentOrOperation],
        );
      }
      final ids = <String>{selectedId};
      for (final row in pair) {
        final id = row['cloud_id'] as String?;
        if (id != null && id.isNotEmpty) ids.add(id);
      }
      if (ids.length != 2) {
        throw StateError('طرفا التحويل غير مكتملين؛ لم يتم إجراء أي تغيير');
      }
      final placeholders = List.filled(ids.length, '?').join(',');
      await txn.update(
        'transactions',
        {
          'is_deleted': 1,
          'deleted_at': now,
          'deleted_by': accountant,
          'updated_by': accountant,
          'updated_at': now,
        },
        where: 'cloud_id IN ($placeholders)',
        whereArgs: ids.toList(),
      );
    });
    DatabaseHelper.onDataChanged?.call();
  }
}
