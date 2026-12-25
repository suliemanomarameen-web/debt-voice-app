import 'dart:convert';

import 'package:sqflite/sqflite.dart';
import 'package:uuid/uuid.dart';

import '../db/database_helper.dart';
import '../services/code_service.dart';
import '../services/device_service.dart';

/// إدارة الصناديق وتوزيع السداد. لا تغيّر هذه الخدمة الرصيد الإجمالي القديم؛
/// بل تحفظ دفتر الصناديق بشكل مستقل عند تفعيل الميزة.
class CashboxService {
  CashboxService._();

  static const String enabledKey = 'cashboxes_enabled';
  static const String defaultCashboxId = 'cashbox_1';
  static const Uuid _uuid = Uuid();

  /// تسوية يدوية بين صندوق له فيه العميل رصيد دائن وصندوق عليه فيه مديونية.
  /// تُنشئ حركتين متساويتين ومتعاكستين، وتربط دفعة التسوية بالصندوق المستهدف
  /// دون تغيير الرصيد الإجمالي للعميل.
  static Future<String> createSettlement({
    required int customerId,
    required String sourceCashboxId,
    required String targetCashboxId,
    required double amount,
    required String accountant,
  }) async {
    if (!await isEnabled()) {
      throw StateError('يجب تفعيل نظام الصناديق أولاً');
    }
    if (!amount.isFinite || amount <= 0) {
      throw ArgumentError('أدخل مبلغ تسوية صحيحاً');
    }
    if (sourceCashboxId == targetCashboxId) {
      throw ArgumentError('اختر صندوقين مختلفين');
    }

    final debtCode = await CodeService.generateCode('debt');
    var paymentCode = await CodeService.generateCode('payment');
    // قد تتطابق البادئتان إذا خصص المستخدم نفس بادئة الدين والسداد.
    // لا تسمح بتوليد رمز واحد لطرفي التسوية.
    if (paymentCode != null && paymentCode == debtCode) {
      paymentCode = await CodeService.generateCode('payment');
    }
    final database = await DatabaseHelper.instance.database;
    final customerRows = await database.query(
      'customers',
      columns: ['cloud_id'],
      where: 'id = ?',
      whereArgs: [customerId],
      limit: 1,
    );
    if (customerRows.isEmpty) throw StateError('العميل غير موجود');
    final customerCloudId = customerRows.first['cloud_id'] as String?;
    final boxes = await database.query(
      'cashboxes',
      where: 'cashbox_id IN (?, ?)',
      whereArgs: [sourceCashboxId, targetCashboxId],
    );
    if (boxes.length != 2) throw StateError('أحد الصندوقين غير موجود');
    final sourceBox = boxes.firstWhere(
      (b) => b['cashbox_id'] == sourceCashboxId,
    );
    final targetBox = boxes.firstWhere(
      (b) => b['cashbox_id'] == targetCashboxId,
    );

    final settlementId = _uuid.v4();
    final debtCloudId = _uuid.v4();
    final paymentCloudId = _uuid.v4();
    final now = DateTime.now().toUtc().toIso8601String();
    final deviceId = await DeviceService.getDeviceId();

    await database.transaction((txn) async {
      final debtRows = await txn.rawQuery("""
        SELECT cashbox_id, COALESCE(SUM(amount), 0) AS total
        FROM transactions
        WHERE customer_id = ? AND type = 'debt'
          AND (is_deleted = 0 OR is_deleted IS NULL)
        GROUP BY cashbox_id
      """, [customerId]);
      final allocatedRows = await txn.rawQuery("""
        SELECT cashbox_id, COALESCE(SUM(amount), 0) AS total
        FROM payment_allocations
        WHERE is_deleted = 0
          AND (
            customer_cloud_id = ?
            OR payment_cloud_id IN (
              SELECT cloud_id FROM transactions WHERE customer_id = ?
            )
          )
        GROUP BY cashbox_id
      """, [customerCloudId, customerId]);

      final debts = <String, double>{
        for (final row in debtRows)
          (row['cashbox_id'] as String? ?? defaultCashboxId):
              (row['total'] as num).toDouble(),
      };
      final allocated = <String, double>{
        for (final row in allocatedRows)
          row['cashbox_id'] as String: (row['total'] as num).toDouble(),
      };
      final availableCredit =
          (allocated[sourceCashboxId] ?? 0) - (debts[sourceCashboxId] ?? 0);
      final outstandingDebt =
          (debts[targetCashboxId] ?? 0) - (allocated[targetCashboxId] ?? 0);
      const epsilon = 0.000001;
      if (availableCredit <= epsilon || outstandingDebt <= epsilon) {
        throw StateError('لم يعد هناك رصيد متاح للتسوية بين الصندوقين');
      }
      if (amount - availableCredit > epsilon ||
          amount - outstandingDebt > epsilon) {
        throw StateError(
          'مبلغ التسوية يتجاوز المتاح. المتاح: '
          '${(availableCredit < outstandingDebt ? availableCredit : outstandingDebt).toStringAsFixed(2)} ريال',
        );
      }

      await txn.insert('transactions', {
        'cloud_id': debtCloudId,
        'customer_id': customerId,
        'code': debtCode,
        'accountant': accountant,
        'created_from_device': deviceId,
        'source': 'cashbox_settlement',
        'cashbox_id': sourceCashboxId,
        'amount': amount,
        'currency': 'YER',
        'type': 'debt',
        'items': 'تسوية إلى ${targetBox['name']} • $settlementId',
        'updated_by': accountant,
        'updated_at': now,
        'last_modified_by': accountant,
        'last_modified_from': deviceId,
        'is_deleted': 0,
        'created_at': now,
      });
      await txn.insert('transactions', {
        'cloud_id': paymentCloudId,
        'customer_id': customerId,
        'code': paymentCode,
        'accountant': accountant,
        'created_from_device': deviceId,
        'source': 'cashbox_settlement',
        'cashbox_id': targetCashboxId,
        'original_transaction_cloud_id': debtCloudId,
        'amount': amount,
        'currency': 'YER',
        'type': 'payment',
        'items': 'تسوية من ${sourceBox['name']} • $settlementId',
        'updated_by': accountant,
        'updated_at': now,
        'last_modified_by': accountant,
        'last_modified_from': deviceId,
        'is_deleted': 0,
        'created_at': now,
      });
      if (debtCode != null && debtCode.isNotEmpty) {
        await txn.insert('used_codes', {
          'code': debtCode, 'type': 'debt', 'created_at': now,
        }, conflictAlgorithm: ConflictAlgorithm.ignore);
      }
      if (paymentCode != null && paymentCode.isNotEmpty) {
        await txn.insert('used_codes', {
          'code': paymentCode, 'type': 'payment', 'created_at': now,
        }, conflictAlgorithm: ConflictAlgorithm.ignore);
      }
      await txn.insert('payment_allocations', {
        'allocation_id': _uuid.v4(),
        'payment_cloud_id': paymentCloudId,
        'customer_cloud_id': customerCloudId,
        'cashbox_id': targetCashboxId,
        'amount': amount,
        'currency': 'YER',
        'created_at': now,
        'updated_at': now,
        'is_deleted': 0,
        'allocation_group_id': settlementId,
        'group_updated_at': now,
      });
    });

    DatabaseHelper.onDataChanged?.call();
    return settlementId;
  }

  /// يلغي طرفي التسوية وتوزيع السداد معاً حتى لا ينفصل القيدان.
  static Future<void> cancelSettlement({
    required String transactionCloudId,
    required String accountant,
  }) async {
    final database = await DatabaseHelper.instance.database;
    final now = DateTime.now().toUtc().toIso8601String();
    await database.transaction((txn) async {
      final selectedRows = await txn.query(
        'transactions',
        where: "cloud_id = ? AND source = 'cashbox_settlement'",
        whereArgs: [transactionCloudId],
        limit: 1,
      );
      if (selectedRows.isEmpty) throw StateError('عملية التسوية غير موجودة');
      final selected = selectedRows.first;
      final selectedType = selected['type'] as String;
      final selectedCloudId = selected['cloud_id'] as String;
      final debtCloudId = selectedType == 'debt'
          ? selectedCloudId
          : selected['original_transaction_cloud_id'] as String?;
      if (debtCloudId == null || debtCloudId.isEmpty) {
        throw StateError('تعذر العثور على طرف التسوية المقابل');
      }
      final debtRows = await txn.query(
        'transactions',
        where: "cloud_id = ? AND source = 'cashbox_settlement' AND type = 'debt'",
        whereArgs: [debtCloudId],
        limit: 1,
      );
      final paymentRows = await txn.query(
        'transactions',
        where: "original_transaction_cloud_id = ? AND source = 'cashbox_settlement' AND type = 'payment'",
        whereArgs: [debtCloudId],
        limit: 1,
      );
      if (debtRows.isEmpty || paymentRows.isEmpty) {
        throw StateError('بيانات التسوية غير مكتملة؛ لم يتم إجراء أي تغيير');
      }
      final paymentCloudId = paymentRows.first['cloud_id'] as String;
      await txn.update(
        'transactions',
        {
          'is_deleted': 1, 'deleted_at': now, 'deleted_by': accountant,
          'updated_by': accountant, 'updated_at': now,
        },
        where: 'cloud_id IN (?, ?)',
        whereArgs: [debtCloudId, paymentCloudId],
      );
      await txn.update(
        'payment_allocations',
        {'is_deleted': 1, 'updated_at': now},
        where: 'payment_cloud_id = ? AND is_deleted = 0',
        whereArgs: [paymentCloudId],
      );
    });
    DatabaseHelper.onDataChanged?.call();
  }

  static Future<bool> isEnabled() async {
    final value = await DatabaseHelper.instance.getSetting(enabledKey);
    return value == '1';
  }

  static Future<void> setEnabled(bool enabled) async {
    final helper = DatabaseHelper.instance;
    await ensureDefaultCashbox();
    await helper.setSetting(enabledKey, enabled ? '1' : '0');
    if (enabled) await _backfillPaymentsWithoutAllocations();
  }

  /// العمليات التي أُضيفت بينما كانت الميزة متوقفة تبقى في الصندوق 1
  /// حتى لا تُفقد من دفتر الصناديق عند إعادة التفعيل.
  static Future<void> _backfillPaymentsWithoutAllocations() async {
    final db = await DatabaseHelper.instance.database;
    final transactionColumnInfo =
        await db.rawQuery('PRAGMA table_info(transactions)');
    final transactionColumnNames = transactionColumnInfo
        .map((column) => column['name'] as String)
        .toSet();
    final currencyExpression = transactionColumnNames.contains('currency')
        ? "COALESCE(t.currency, 'YER')"
        : "'YER'";
    final updatedAtExpression = transactionColumnNames.contains('updated_at')
        ? 'COALESCE(t.updated_at, t.created_at, CURRENT_TIMESTAMP)'
        : 'COALESCE(t.created_at, CURRENT_TIMESTAMP)';

    final rows = await db.rawQuery('''
      SELECT t.cloud_id, t.amount, t.created_at,
             $currencyExpression AS currency,
             $updatedAtExpression AS allocation_updated_at,
             c.cloud_id AS customer_cloud_id
      FROM transactions t
      LEFT JOIN customers c ON c.id = t.customer_id
      WHERE t.type = 'payment'
        AND t.cloud_id IS NOT NULL
        AND (t.is_deleted = 0 OR t.is_deleted IS NULL)
        AND NOT EXISTS (
          SELECT 1 FROM payment_allocations a
          WHERE a.payment_cloud_id = t.cloud_id AND a.is_deleted = 0
        )
    ''');
    await db.transaction((txn) async {
      for (final row in rows) {
        final cloudId = row['cloud_id'] as String?;
        if (cloudId == null || cloudId.isEmpty) continue;
        await txn.insert('payment_allocations', {
          'allocation_id': 'backfill-$cloudId',
          'payment_cloud_id': cloudId,
          'customer_cloud_id': row['customer_cloud_id'],
          'cashbox_id': defaultCashboxId,
          'amount': (row['amount'] as num).toDouble(),
          'currency': row['currency'] ?? 'YER',
          'created_at': row['created_at'] ?? DateTime.now().toIso8601String(),
          'updated_at': row['allocation_updated_at'] ??
              row['created_at'] ??
              DateTime.now().toIso8601String(),
          'is_deleted': 0,
          'allocation_group_id': 'backfill-group-$cloudId',
          'group_updated_at': row['allocation_updated_at'] ??
              row['created_at'] ??
              DateTime.now().toIso8601String(),
        });
      }
    });
  }

  static Future<void> ensureDefaultCashbox() async {
    final db = await DatabaseHelper.instance.database;
    await db.insert(
      'cashboxes',
      {
        'cashbox_id': defaultCashboxId,
        'name': 'الصندوق 1',
        'color': 0xFF4CAF50,
        'sort_order': 0,
        'is_enabled': 1,
        'debt_keywords': jsonEncode(<String>[]),
        'payment_keywords': jsonEncode(<String>[]),
        'return_keywords': jsonEncode(<String>[]),
        'updated_at': DateTime.now().toIso8601String(),
      },
      conflictAlgorithm: ConflictAlgorithm.ignore,
    );
    await db.insert(
      'cashboxes',
      {
        'cashbox_id': 'cashbox_balance',
        'name': 'صندوق الرصيد',
        'color': 0xFF2196F3,
        'sort_order': 1,
        'is_enabled': 1,
        'debt_keywords': jsonEncode([
          'رصيد', 'باقة', 'باقه', 'باقي رصيد',
          'باقي باقة', 'باقي باقه',
        ]),
        'payment_keywords': jsonEncode([
          'نقد رصيد', 'حوالة رصيد', 'حواله رصيد', 'سداد رصيد',
        ]),
        'return_keywords': jsonEncode([
          'مرتجع رصيد', 'مرتجع باقة', 'مرتجع باقه',
        ]),
        'updated_at': DateTime.now().toIso8601String(),
      },
      conflictAlgorithm: ConflictAlgorithm.ignore,
    );
  }

  static Future<List<Map<String, dynamic>>> getCashboxes({
    bool enabledOnly = false,
  }) async {
    await ensureDefaultCashbox();
    final db = await DatabaseHelper.instance.database;
    return db.query(
      'cashboxes',
      where: enabledOnly ? 'is_enabled = 1' : null,
      orderBy: 'sort_order ASC, cashbox_id ASC',
    );
  }

  static Future<void> saveCashbox({
    required String id,
    required String name,
    required int color,
    required int sortOrder,
    required bool isEnabled,
    required List<String> debtKeywords,
    required List<String> paymentKeywords,
    required List<String> returnKeywords,
  }) async {
    if (id.trim().isEmpty || name.trim().isEmpty) {
      throw ArgumentError('معرف الصندوق واسمه مطلوبان');
    }
    final db = await DatabaseHelper.instance.database;
    await db.insert(
      'cashboxes',
      {
        'cashbox_id': id.trim(),
        'name': name.trim(),
        'color': color,
        'sort_order': sortOrder,
        'is_enabled': isEnabled ? 1 : 0,
        'debt_keywords': jsonEncode(_cleanKeywords(debtKeywords)),
        'payment_keywords': jsonEncode(_cleanKeywords(paymentKeywords)),
        'return_keywords': jsonEncode(_cleanKeywords(returnKeywords)),
        'updated_at': DateTime.now().toIso8601String(),
      },
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  static List<String> _cleanKeywords(List<String> values) {
    final result = <String>[];
    final seen = <String>{};
    for (final raw in values) {
      final value = _normalize(raw);
      if (value.isNotEmpty && seen.add(value)) result.add(value);
    }
    return result;
  }

  static String _normalize(String value) {
    return value
        .trim()
        .replaceAll(RegExp(r'[\u064B-\u065F\u0670]'), '')
        .replaceAll('\u0640', '')
        .replaceAll(RegExp(r'[أإآ]'), 'ا')
        .replaceAll('ة', 'ه')
        .replaceAll('ى', 'ي')
        .replaceAll(RegExp(r'\s+'), ' ')
        .toLowerCase();
  }

  static Future<List<Map<String, dynamic>>> getCustomerBalances(
    int customerId,
  ) async {
    if (!await isEnabled()) return [];
    final db = await DatabaseHelper.instance.database;
    final customerRows = await db.query(
      'customers',
      columns: ['cloud_id'],
      where: 'id = ?',
      whereArgs: [customerId],
      limit: 1,
    );
    final customerCloudId = customerRows.isEmpty
        ? null
        : customerRows.first['cloud_id'] as String?;

    final boxes = await getCashboxes();
    final debts = await db.rawQuery('''
      SELECT cashbox_id, COALESCE(SUM(amount), 0) AS total
      FROM transactions
      WHERE customer_id = ?
        AND type = 'debt'
        AND (is_deleted = 0 OR is_deleted IS NULL)
      GROUP BY cashbox_id
    ''', [customerId]);
    final allocations = await db.rawQuery('''
      SELECT cashbox_id, COALESCE(SUM(amount), 0) AS total
      FROM payment_allocations
      WHERE is_deleted = 0
        AND (
          customer_cloud_id = ?
          OR payment_cloud_id IN (
            SELECT cloud_id FROM transactions WHERE customer_id = ?
          )
        )
      GROUP BY cashbox_id
    ''', [customerCloudId, customerId]);

    final debtByBox = <String, double>{};
    final paidByBox = <String, double>{};
    for (final row in debts) {
      debtByBox[row['cashbox_id'] as String? ?? defaultCashboxId] =
          (row['total'] as num).toDouble();
    }
    for (final row in allocations) {
      paidByBox[row['cashbox_id'] as String] =
          (row['total'] as num).toDouble();
    }

    return boxes.map((box) {
      final id = box['cashbox_id'] as String;
      return {
        ...box,
        'balance': (debtByBox[id] ?? 0) - (paidByBox[id] ?? 0),
      };
    }).toList();
  }

  /// يطابق بداية البيان فقط، ويعيد الصندوق الافتراضي عند غياب المطابقة.
  static Future<String> detectCashbox(String? text, String transactionType) async {
    if (!await isEnabled()) return defaultCashboxId;
    var input = _normalize(text ?? '');
    if (input.isEmpty) return defaultCashboxId;
    if (transactionType == 'return') {
      input = input.replaceFirst(
        RegExp(r'^مرتجع\s+(?:له|عليه|على|لها)\s*:?\s*'),
        '',
      );
      if (!input.startsWith('مرتجع ')) input = 'مرتجع $input';
    }

    final field = switch (transactionType) {
      'debt' => 'debt_keywords',
      'payment' => 'payment_keywords',
      'return' => 'return_keywords',
      _ => 'debt_keywords',
    };

    final boxes = await getCashboxes(enabledOnly: true);
    final matches = <({String id, int length, int order})>[];
    for (final box in boxes) {
      final raw = box[field] as String? ?? '[]';
      List<dynamic> keywords;
      try {
        keywords = jsonDecode(raw) as List<dynamic>;
      } catch (_) {
        keywords = const [];
      }
      for (final keyword in keywords.whereType<String>()) {
        final normalized = _normalize(keyword);
        if (normalized.isNotEmpty &&
            (input == normalized || input.startsWith('$normalized '))) {
          matches.add((
            id: box['cashbox_id'] as String,
            length: normalized.length,
            order: (box['sort_order'] as int?) ?? 0,
          ));
        }
      }
    }
    if (matches.isEmpty) return defaultCashboxId;
    matches.sort((a, b) {
      final byLength = b.length.compareTo(a.length);
      return byLength != 0 ? byLength : a.order.compareTo(b.order);
    });
    return matches.first.id;
  }

  static Future<void> reallocatePayment({
    required int transactionId,
    required String preferredCashboxId,
  }) async {
    if (!await isEnabled()) return;
    await _replaceAllocationSet(
      transactionId: transactionId,
      replacement: (txn, payment, customerCloudId, cloudId, groupId, now) async {
        final amount = (payment['amount'] as num).toDouble();
        if (amount <= 0) return;
        final boxes = await txn.query('cashboxes',
            orderBy: 'sort_order ASC, cashbox_id ASC');
        if (boxes.isEmpty) throw StateError('لا يوجد صندوق');
        final ids = boxes.map((b) => b['cashbox_id'] as String).toList();
        final preferred = ids.contains(preferredCashboxId)
            ? preferredCashboxId
            : (ids.contains(defaultCashboxId) ? defaultCashboxId : ids.first);
        final order = <String>[preferred, ...ids.where((id) => id != preferred)];
        final customerId = payment['customer_id'] as int;
        final debts = await txn.rawQuery("""
          SELECT cashbox_id, COALESCE(SUM(amount),0) AS total
          FROM transactions WHERE customer_id=? AND type='debt'
          AND (is_deleted=0 OR is_deleted IS NULL) GROUP BY cashbox_id
        """, [customerId]);
        final paid = await txn.rawQuery("""
          SELECT cashbox_id, COALESCE(SUM(amount),0) AS total
          FROM payment_allocations WHERE is_deleted=0
          AND payment_cloud_id IN (SELECT cloud_id FROM transactions WHERE customer_id=?)
          GROUP BY cashbox_id
        """, [customerId]);
        final debtByBox = {for (final r in debts) (r['cashbox_id'] as String? ?? defaultCashboxId): (r['total'] as num).toDouble()};
        final paidByBox = {for (final r in paid) r['cashbox_id'] as String: (r['total'] as num).toDouble()};
        Future<void> add(String box, double value) async {
          if (value <= 0) return;
          await txn.insert('payment_allocations', {
            'allocation_id': _uuid.v4(), 'payment_cloud_id': cloudId,
            'customer_cloud_id': customerCloudId, 'cashbox_id': box,
            'amount': value, 'currency': payment['currency'] ?? 'YER',
            'created_at': now, 'updated_at': now, 'is_deleted': 0,
            'allocation_group_id': groupId, 'group_updated_at': now,
          });
        }
        var remaining = amount;
        for (final id in order) {
          if (remaining <= 0) break;
          final outstanding = (debtByBox[id] ?? 0) - (paidByBox[id] ?? 0);
          if (outstanding <= 0) continue;
          final applied = remaining < outstanding ? remaining : outstanding;
          await add(id, applied);
          remaining -= applied;
        }
        if (remaining > 0) await add(defaultCashboxId, remaining);
      },
    );
  }

  static Future<void> reallocateReturnCredit({
    required int transactionId,
    required String cashboxId,
  }) async {
    if (!await isEnabled()) return;
    await _replaceAllocationSet(
      transactionId: transactionId,
      replacement: (txn, payment, customerCloudId, cloudId, groupId, now) async {
        await txn.insert('payment_allocations', {
          'allocation_id': _uuid.v4(), 'payment_cloud_id': cloudId,
          'customer_cloud_id': customerCloudId, 'cashbox_id': cashboxId,
          'amount': (payment['amount'] as num).toDouble(),
          'currency': payment['currency'] ?? 'YER',
          'created_at': now, 'updated_at': now, 'is_deleted': 0,
          'allocation_group_id': groupId, 'group_updated_at': now,
        });
      },
    );
  }

  static Future<void> _replaceAllocationSet({
    required int transactionId,
    required Future<void> Function(
      dynamic txn, Map<String, dynamic> payment, String? customerCloudId,
      String cloudId, String groupId, String now,
    ) replacement,
  }) async {
    final database = await DatabaseHelper.instance.database;
    await database.transaction((txn) async {
      final rows = await txn.query('transactions',
        where: "id=? AND type='payment' AND (is_deleted=0 OR is_deleted IS NULL)",
        whereArgs: [transactionId], limit: 1);
      if (rows.isEmpty) return;
      final payment = rows.first;
      final cloudId = payment['cloud_id'] as String?;
      if (cloudId == null || cloudId.isEmpty) return;
      final customerRows = await txn.query('customers', columns: ['cloud_id'],
        where: 'id=?', whereArgs: [payment['customer_id']], limit: 1);
      final customerCloudId = customerRows.isEmpty ? null : customerRows.first['cloud_id'] as String?;
      final now = DateTime.now().toUtc().toIso8601String();
      final groupId = _uuid.v4();
      await txn.update('payment_allocations', {
        'is_deleted': 1, 'updated_at': now,
        'allocation_group_id': groupId, 'group_updated_at': now,
      }, where: 'payment_cloud_id=?', whereArgs: [cloudId]);
      await replacement(txn, payment, customerCloudId, cloudId, groupId, now);
    });
  }

  /// يسجل مرتجعاً لصالح العميل في صندوقه فقط؛ لا يعاد توزيعه على صناديق أخرى.
  static Future<void> recordReturnCredit({
    required int transactionId,
    required String cashboxId,
  }) async {
    if (!await isEnabled()) return;
    final database = await DatabaseHelper.instance.database;
    final rows = await database.query(
      'transactions',
      where: 'id = ? AND type = ? AND (is_deleted = 0 OR is_deleted IS NULL)',
      whereArgs: [transactionId, 'payment'],
      limit: 1,
    );
    if (rows.isEmpty) return;
    final payment = rows.first;
    final cloudId = payment['cloud_id'] as String?;
    if (cloudId == null || cloudId.isEmpty) return;
    final customerRows = await database.query(
      'customers',
      columns: ['cloud_id'],
      where: 'id = ?',
      whereArgs: [payment['customer_id']],
      limit: 1,
    );
    final customerCloudId = customerRows.isEmpty
        ? null
        : customerRows.first['cloud_id'] as String?;
    final existing = await database.query(
      'payment_allocations',
      columns: ['id'],
      where: 'payment_cloud_id = ? AND is_deleted = 0',
      whereArgs: [cloudId],
      limit: 1,
    );
    if (existing.isNotEmpty) return;
    final now = DateTime.now().toIso8601String();
    await database.insert('payment_allocations', {
      'allocation_id': _uuid.v4(),
      'payment_cloud_id': cloudId,
      'customer_cloud_id': customerCloudId,
      'cashbox_id': cashboxId,
      'amount': (payment['amount'] as num).toDouble(),
      'currency': payment['currency'] ?? 'YER',
      'created_at': now,
      'updated_at': now,
      'is_deleted': 0,
      'allocation_group_id': _uuid.v4(),
      'group_updated_at': now,
    });
  }

  /// يحفظ توزيع دفعة على مديونية الصناديق. أي فائض يذهب دائماً للصندوق 1.
  static Future<void> allocatePayment({
    required int paymentTransactionId,
    required String preferredCashboxId,
  }) async {
    if (!await isEnabled()) return;
    final database = await DatabaseHelper.instance.database;

    await database.transaction((txn) async {
      final rows = await txn.query(
        'transactions',
        where: 'id = ? AND type = ? AND (is_deleted = 0 OR is_deleted IS NULL)',
        whereArgs: [paymentTransactionId, 'payment'],
        limit: 1,
      );
      if (rows.isEmpty) return;
      final payment = rows.first;
      final paymentCloudId = payment['cloud_id'] as String?;
      if (paymentCloudId == null || paymentCloudId.isEmpty) {
        throw StateError('معرف عملية السداد غير موجود');
      }

      final existing = await txn.query(
        'payment_allocations',
        columns: ['id'],
        where: 'payment_cloud_id = ? AND is_deleted = 0',
        whereArgs: [paymentCloudId],
        limit: 1,
      );
      if (existing.isNotEmpty) return;

      final customerId = payment['customer_id'] as int;
      final customerRows = await txn.query(
        'customers',
        columns: ['cloud_id'],
        where: 'id = ?',
        whereArgs: [customerId],
        limit: 1,
      );
      final customerCloudId = customerRows.isEmpty
          ? null
          : customerRows.first['cloud_id'] as String?;
      final amount = (payment['amount'] as num).toDouble();
      if (amount <= 0) return;

      // الصندوق المعطّل لا يستقبل عمليات جديدة، لكن مديونيته القديمة
      // تبقى قابلة للسداد ولا يجوز أن تصبح عالقة.
      final boxes = await txn.query(
        'cashboxes',
        orderBy: 'sort_order ASC, cashbox_id ASC',
      );
      if (boxes.isEmpty) {
        throw StateError('لا يوجد صندوق مفعّل');
      }
      final validPreferred = boxes.any(
        (b) => b['cashbox_id'] == preferredCashboxId,
      )
          ? preferredCashboxId
          : (boxes.any((b) => b['cashbox_id'] == defaultCashboxId)
              ? defaultCashboxId
              : boxes.first['cashbox_id'] as String);
      // احسب الصندوق المختار أولاً ثم أضف كل صندوق آخر مرة واحدة فقط.
      // هذا يمنع تكرار الصندوق 1 إذا وصل معرف صندوق قديم أو غير صالح.
      final orderedIds = boxes
          .map((b) => b['cashbox_id'] as String)
          .where((id) => id != validPreferred)
          .toList();
      final order = <String>[validPreferred, ...orderedIds];

      final debtRows = await txn.rawQuery('''
        SELECT cashbox_id, COALESCE(SUM(amount), 0) AS total
        FROM transactions
        WHERE customer_id = ? AND type = 'debt'
          AND (is_deleted = 0 OR is_deleted IS NULL)
        GROUP BY cashbox_id
      ''', [customerId]);
      final debtByBox = <String, double>{};
      for (final row in debtRows) {
        debtByBox[row['cashbox_id'] as String? ?? defaultCashboxId] =
            (row['total'] as num).toDouble();
      }

      final allocatedRows = await txn.rawQuery('''
        SELECT cashbox_id, COALESCE(SUM(amount), 0) AS total
        FROM payment_allocations
        WHERE is_deleted = 0
          AND (
            customer_cloud_id = ?
            OR payment_cloud_id IN (
              SELECT cloud_id FROM transactions WHERE customer_id = ?
            )
          )
        GROUP BY cashbox_id
      ''', [customerCloudId, customerId]);
      final paidByBox = <String, double>{};
      for (final row in allocatedRows) {
        paidByBox[row['cashbox_id'] as String] =
            (row['total'] as num).toDouble();
      }

      var remaining = amount;
      final now = DateTime.now().toUtc().toIso8601String();
      final groupId = _uuid.v4();
      Future<void> addAllocation(String boxId, double value) async {
        if (value <= 0) return;
        await txn.insert('payment_allocations', {
          'allocation_id': _uuid.v4(),
          'payment_cloud_id': paymentCloudId,
          'customer_cloud_id': customerCloudId,
          'cashbox_id': boxId,
          'amount': value,
          'currency': payment['currency'] ?? 'YER',
          'created_at': now,
          'updated_at': now,
          'is_deleted': 0,
          'allocation_group_id': groupId,
          'group_updated_at': now,
        });
      }

      for (final boxId in order) {
        if (remaining <= 0) break;
        final outstanding =
            (debtByBox[boxId] ?? 0) - (paidByBox[boxId] ?? 0);
        if (outstanding <= 0) continue;
        final applied = remaining < outstanding ? remaining : outstanding;
        await addAllocation(boxId, applied);
        remaining -= applied;
      }

      if (remaining > 0) {
        await addAllocation(defaultCashboxId, remaining);
      }
    });
  }
}
