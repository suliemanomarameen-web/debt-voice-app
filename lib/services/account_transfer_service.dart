import 'package:uuid/uuid.dart';
import 'package:sqflite/sqflite.dart';

import '../db/database_helper.dart';
import '../services/code_service.dart';
import '../services/device_service.dart';
import '../services/cashbox_service.dart';

/// Creates paired account-transfer ledger rows under one shared operation ID.
/// The outgoing row is the only row that owns the unique T code.
class AccountTransferService {
  AccountTransferService._();

  static const String source = 'account_transfer';
  static const Uuid _uuid = Uuid();

  static Future<String> createTransfer({
    required int fromCustomerId,
    required int toCustomerId,
    required String sourceCashboxId,
    required String targetCashboxId,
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
    if (!await CashboxService.isEnabled()) {
      throw StateError('يجب تفعيل نظام الصناديق أولاً');
    }
    if (sourceCashboxId.trim().isEmpty || targetCashboxId.trim().isEmpty) {
      throw ArgumentError('حدد صندوق المصدر وصندوق الوجهة');
    }
    final boxes = await db.query(
      'cashboxes',
      where: 'cashbox_id IN (?, ?) AND is_enabled = 1',
      whereArgs: [sourceCashboxId, targetCashboxId],
    );
    if (!boxes.any((b) => b['cashbox_id'] == sourceCashboxId) ||
        !boxes.any((b) => b['cashbox_id'] == targetCashboxId)) {
      throw StateError('أحد الصندوقين غير موجود أو غير مفعّل');
    }

    final code = await CodeService.generateCode('transfer');
    final operationId = _uuid.v4();
    final outCloudId = _uuid.v4();
    final inCloudId = _uuid.v4();
    // Match debt/payment/return creation: save the device-local creation time.
    final now = DateTime.now().toIso8601String();
    final deviceId = await DeviceService.getDeviceId();

    await db.transaction((txn) async {
      // الرصيد المتاح للتحويل يُحسب من الصندوق المحدد وحده، لا من إجمالي الحساب.
      final sourceDebtRows = await txn.rawQuery(
        """
        SELECT COALESCE(SUM(amount), 0) AS total
        FROM transactions
        WHERE customer_id = ?
          AND COALESCE(cashbox_id, 'cashbox_1') = ?
          AND type = 'debt'
          AND (is_deleted = 0 OR is_deleted IS NULL)
        """,
        [fromCustomerId, sourceCashboxId],
      );
      final sourcePaidRows = await txn.rawQuery(
        """
        SELECT COALESCE(SUM(amount), 0) AS total
        FROM payment_allocations
        WHERE cashbox_id = ?
          AND is_deleted = 0
          AND (
            customer_cloud_id = ?
            OR payment_cloud_id IN (
              SELECT cloud_id FROM transactions WHERE customer_id = ?
            )
          )
        """,
        [sourceCashboxId, from['cloud_id'], fromCustomerId],
      );
      final sourceDebt =
          (sourceDebtRows.first['total'] as num?)?.toDouble() ?? 0.0;
      final sourcePaid =
          (sourcePaidRows.first['total'] as num?)?.toDouble() ?? 0.0;
      final sourceBalance = sourceDebt - sourcePaid;
      const epsilon = 0.000001;
      if (sourceBalance.abs() <= epsilon) {
        throw StateError('لا يوجد رصيد متاح في صندوق المصدر المحدد');
      }
      if (amount - sourceBalance.abs() > epsilon) {
        throw StateError(
          'مبلغ التحويل أكبر من رصيد صندوق المصدر المتاح: '
          '${sourceBalance.abs().toStringAsFixed(2)} ريال',
        );
      }
      final outgoingType = sourceBalance > 0 ? 'payment' : 'debt';
      final incomingType = sourceBalance > 0 ? 'debt' : 'payment';

      await txn.insert('transactions', {
        'cloud_id': outCloudId,
        'customer_id': fromCustomerId,
        'code': code,
        'accountant': accountant,
        'created_from_device': deviceId,
        'source': source,
        'operation_group_id': operationId,
        'original_transaction_cloud_id': operationId,
        'cashbox_id': sourceCashboxId,
        'amount': amount,
        'currency': 'YER',
        'type': outgoingType,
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
        'cashbox_id': targetCashboxId,
        'amount': amount,
        'currency': 'YER',
        'type': incomingType,
        'items': 'تحويل من ${from['name']} • $operationId',
        'updated_by': accountant,
        'updated_at': now,
        'last_modified_by': accountant,
        'last_modified_from': deviceId,
        'is_deleted': 0,
        'created_at': now,
      });
      // توزيع طرف السداد على صندوقه المحدد، لمنع إعادته تلقائياً إلى الصندوق الافتراضي.
      final paymentCloudId = outgoingType == 'payment' ? outCloudId : inCloudId;
      final paymentCustomerCloudId = outgoingType == 'payment'
          ? from['cloud_id'] as String?
          : to['cloud_id'] as String?;
      final paymentCashboxId = outgoingType == 'payment'
          ? sourceCashboxId
          : targetCashboxId;
      await txn.insert('payment_allocations', {
        'allocation_id': _uuid.v4(),
        'payment_cloud_id': paymentCloudId,
        'customer_cloud_id': paymentCustomerCloudId,
        'cashbox_id': paymentCashboxId,
        'amount': amount,
        'currency': 'YER',
        'created_at': now,
        'updated_at': now,
        'is_deleted': 0,
        'allocation_group_id': operationId,
        'group_updated_at': now,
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
      final deletedAt = selected['deleted_at'] as String?;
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
      if (deletedAt != null) {
        await txn.update(
          'payment_allocations',
          {
            'is_deleted': 0,
            'updated_at': now,
            'allocation_group_id': _uuid.v4(),
            'group_updated_at': now,
          },
          where: 'payment_cloud_id IN ($placeholders) AND is_deleted = 1 AND updated_at = ?',
          whereArgs: [...ids, deletedAt],
        );
      }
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
      final operationGroupId = selected['operation_group_id'] as String?;
      if (operationGroupId == null || operationGroupId.isEmpty) {
        throw StateError('معرّف التحويل المشترك غير موجود');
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
      await txn.update(
        'payment_allocations',
        {
          'is_deleted': 1,
          'updated_at': now,
          'allocation_group_id': _uuid.v4(),
          'group_updated_at': now,
        },
        where: 'payment_cloud_id IN ($placeholders) AND is_deleted = 0',
        whereArgs: ids.toList(),
      );
    });
    DatabaseHelper.onDataChanged?.call();
  }
}
