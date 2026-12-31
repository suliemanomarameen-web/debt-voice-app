import 'package:sqflite/sqflite.dart';
import '../db/database_helper.dart';

/// Local inventory-counting ledger, separate from customer transactions.
class InventoryService {
  InventoryService._();
  static Future<Database> get _db async => DatabaseHelper.instance.database;

  static Future<List<Map<String, dynamic>>> getCategories() async {
    final db = await _db;
    return db.query('inventory_categories', orderBy: 'name COLLATE NOCASE');
  }

  static Future<int> saveCategory(String name, {int? id}) async {
    final db = await _db;
    final value = name.trim();
    if (value.isEmpty) throw ArgumentError('اسم التصنيف مطلوب');
    if (id == null) return db.insert('inventory_categories',
        {'name': value, 'created_at': DateTime.now().toIso8601String()});
    return db.update('inventory_categories', {'name': value},
        where: 'id = ?', whereArgs: [id]);
  }

  static Future<List<Map<String, dynamic>>> getProducts({bool activeOnly = false}) async {
    final db = await _db;
    return db.query('inventory_products',
        where: activeOnly ? 'is_active = 1' : null,
        orderBy: 'name COLLATE NOCASE');
  }

  static Future<int> saveProduct({
    int? id, required String name, required String unit, required int? categoryId,
  }) async {
    final db = await _db;
    final value = name.trim(), measure = unit.trim();
    if (value.isEmpty || measure.isEmpty) throw ArgumentError('اسم الصنف ووحدة القياس مطلوبان');
    final now = DateTime.now().toIso8601String();
    final data = <String, Object?>{
      'name': value, 'unit': measure, 'category_id': categoryId, 'updated_at': now,
    };
    if (id == null) {
      data['created_at'] = now;
      data['is_active'] = 1;
      final productId = await db.insert('inventory_products', data);
      await db.insert('inventory_product_units', {'product_id': productId,
        'unit_name': measure, 'conversion_factor': 1.0, 'is_base': 1,
        'sort_order': 0, 'created_at': now, 'updated_at': now});
      return productId;
    }
    return db.update('inventory_products', data, where: 'id = ?', whereArgs: [id]);
  }

  static Future<List<Map<String, dynamic>>> getProductUnits(int productId) async {
    final db = await _db;
    return db.query('inventory_product_units', where: 'product_id = ?',
      whereArgs: [productId], orderBy: 'is_base DESC, sort_order, id');
  }

  static Future<int> saveProductUnit({
    int? id, required int productId, required String unitName,
    required double conversionFactor, bool isBase = false,
  }) async {
    final db = await _db;
    final name = unitName.trim();
    if (name.isEmpty || !conversionFactor.isFinite || conversionFactor <= 0) {
      throw ArgumentError('اسم الوحدة ومعامل تحويل أكبر من صفر مطلوبان');
    }
    final now = DateTime.now().toIso8601String();
    return db.transaction((txn) async {
      final product = await txn.query('inventory_products', columns: ['unit'],
        where: 'id = ?', whereArgs: [productId], limit: 1);
      if (product.isEmpty) throw StateError('الصنف غير موجود');
      if (isBase) {
        await txn.update('inventory_product_units', {'is_base': 0},
          where: 'product_id = ?', whereArgs: [productId]);
        await txn.update('inventory_products', {'unit': name, 'updated_at': now},
          where: 'id = ?', whereArgs: [productId]);
      }
      final values = <String, Object?>{'product_id': productId, 'unit_name': name,
        'conversion_factor': isBase ? 1.0 : conversionFactor,
        'is_base': isBase ? 1 : 0, 'updated_at': now};
      if (id == null) {
        final order = await txn.rawQuery(
          'SELECT COALESCE(MAX(sort_order),-1)+1 AS n FROM inventory_product_units WHERE product_id=?',
          [productId]);
        values['sort_order'] = order.first['n'];
        values['created_at'] = now;
        return txn.insert('inventory_product_units', values);
      }
      await txn.update('inventory_product_units', values, where: 'id=? AND product_id=?',
        whereArgs: [id, productId]);
      return id;
    });
  }

  static Future<void> deleteProductUnit(int id, int productId) async {
    final db = await _db;
    final rows = await db.query('inventory_product_units', where: 'id=? AND product_id=?',
      whereArgs: [id, productId], limit: 1);
    if (rows.isEmpty) return;
    if (rows.first['is_base'] == 1) throw StateError('لا يمكن حذف الوحدة الأساسية');
    await db.delete('inventory_product_units', where: 'id=?', whereArgs: [id]);
  }

  static Future<void> setProductActive(int id, bool active) async {
    final db = await _db;
    await db.update('inventory_products', {'is_active': active ? 1 : 0},
        where: 'id = ?', whereArgs: [id]);
  }

  static Future<int> createSession({
    String? name, required String accountant,
    int? copyNamesUnitsFromSessionId, int? correctionOfSessionId,
  }) async {
    final db = await _db;
    final now = DateTime.now().toIso8601String();
    final debts = await DatabaseHelper.instance.totalDebts();
    return db.transaction((txn) async {
      Map<String, Object?>? originalSession;
      if (correctionOfSessionId != null) {
        final originals = await txn.query('inventory_sessions', where: 'id = ?', whereArgs: [correctionOfSessionId], limit: 1);
        if (originals.isEmpty || !['approved', 'corrected'].contains(originals.first['status'])) {
          throw StateError('لا يمكن تصحيح جرد غير معتمد');
        }
        originalSession = originals.first;
      }
      final sessionId = await txn.insert('inventory_sessions', {
        'name': name?.trim().isNotEmpty == true ? name!.trim() : null,
        'status': 'draft', 'accountant': accountant, 'started_at': now,
        'approved_at': null,
        'cash_amount': (originalSession?['cash_amount'] as num? ?? 0).toDouble(),
        'debts_total': (originalSession?['debts_total'] as num? ?? debts).toDouble(),
        'extra_due_to_us': (originalSession?['extra_due_to_us'] as num? ?? 0).toDouble(),
        'extra_due_from_us': (originalSession?['extra_due_from_us'] as num? ?? 0).toDouble(), 'total_value': 0,
        'net_position': 0, 'correction_of_id': correctionOfSessionId,
        'created_at': now, 'updated_at': now,
      });
      if (correctionOfSessionId != null) {
        final oldDebts = await txn.query('inventory_extra_debts',
            where: 'session_id = ?', whereArgs: [correctionOfSessionId]);
        for (final debt in oldDebts) {
          await txn.insert('inventory_extra_debts', {
            'session_id': sessionId,
            'person_name': debt['person_name'],
            'due_to_us': debt['due_to_us'] ?? 0,
            'due_from_us': debt['due_from_us'] ?? 0,
            'created_at': now,
            'updated_at': now,
          });
        }
      }
      List<Map<String, Object?>> sourceItems;
      if (correctionOfSessionId != null || copyNamesUnitsFromSessionId != null) {
        final sourceId = correctionOfSessionId ?? copyNamesUnitsFromSessionId!;
        sourceItems = await txn.query('inventory_items',
            where: 'session_id = ?', whereArgs: [sourceId]);
      } else {
        sourceItems = await txn.query('inventory_products',
            where: 'is_active = 1', orderBy: 'name COLLATE NOCASE');
      }
      for (final p in sourceItems) {
        final fromSession = p.containsKey('product_name');
        final productId = fromSession ? p['product_id'] : p['id'];
        final productName = fromSession ? p['product_name'] : p['name'];
        final unit = p['unit'];
        final categoryName = fromSession
            ? p['category_name'] : await _categoryName(txn, p['category_id'] as int?);
        final correction = correctionOfSessionId != null;
        double? previousCost;
        if (!correction && productId is int) {
          final previous = await txn.rawQuery('''
            SELECT i.unit_cost FROM inventory_items i
            INNER JOIN inventory_sessions s ON s.id = i.session_id
            WHERE i.product_id = ? AND i.quantity_status = 'counted'
              AND i.unit_cost IS NOT NULL AND s.status IN ('approved','corrected')
            ORDER BY COALESCE(s.approved_at,s.started_at) DESC,s.id DESC LIMIT 1
          ''', [productId]);
          if (previous.isNotEmpty && previous.first['unit_cost'] != null) {
            previousCost = (previous.first['unit_cost'] as num).toDouble();
          }
        }
        await txn.insert('inventory_items', {
          'session_id': sessionId, 'product_id': productId,
          'product_name': productName, 'unit': unit,
          'category_name': categoryName ?? 'غير مصنف',
          'quantity': correction ? p['quantity'] : null,
          'quantity_status': correction ? p['quantity_status'] : 'not_counted',
          'unit_cost': correction ? p['unit_cost'] : null,
          'previous_unit_cost': correction ? p['previous_unit_cost'] : previousCost,
          'selected_unit_id': correction ? p['selected_unit_id'] : null,
          'unit_conversion_factor': correction ? (p['unit_conversion_factor'] ?? 1) : 1,
          'unit_cost_snapshot_name': correction ? p['unit_cost_snapshot_name'] : null,
          'notes': correction ? p['notes'] : '',
          'included': p['included'] ?? 1,
          'total_value': correction ? (p['total_value'] ?? 0) : 0,
        });
      }
      return sessionId;
    });
  }

  static Future<String?> _categoryName(DatabaseExecutor db, int? id) async {
    if (id == null) return null;
    final rows = await db.query('inventory_categories',
        columns: ['name'], where: 'id = ?', whereArgs: [id], limit: 1);
    return rows.isEmpty ? null : rows.first['name'] as String?;
  }

  static Future<List<Map<String, dynamic>>> getSessions() async {
    final db = await _db;
    return db.query('inventory_sessions', orderBy: 'started_at DESC,id DESC');
  }

  static Future<Map<String, dynamic>?> getSession(int id) async {
    final db = await _db;
    final rows = await db.query('inventory_sessions',
        where: 'id = ?', whereArgs: [id], limit: 1);
    return rows.isEmpty ? null : rows.first;
  }

  static Future<List<Map<String, dynamic>>> getItems(int sessionId) async {
    final db = await _db;
    final rows = await db.query('inventory_items', where: 'session_id = ?', whereArgs: [sessionId],
      orderBy: 'category_name COLLATE NOCASE,product_name COLLATE NOCASE');
    final result = <Map<String, dynamic>>[];
    for (final sourceRow in rows) {
      // sqflite may return read-only QueryRow objects; copy before enriching.
      final row = Map<String, dynamic>.from(sourceRow);
      final productId = row['product_id'] as int?;
      row['available_units'] = productId == null ? <Map<String, dynamic>>[] :
        await db.query('inventory_product_units', where: 'product_id = ?',
          whereArgs: [productId], orderBy: 'is_base DESC, sort_order, id');
      result.add(row);
    }
    return result;
  }

  static Future<void> updateItem({
    required int itemId, required bool counted, double? quantity,
    double? unitCost, required String notes, int? selectedUnitId,
    String? selectedUnitName, double unitConversionFactor = 1,
  }) async {
    if (counted && (quantity == null || !quantity.isFinite || quantity < 0)) {
      throw ArgumentError('أدخل كمية صحيحة أو صفراً');
    }
    if (counted && unitCost == null) throw ArgumentError('سعر التكلفة مطلوب للصنف المجرد');
    if (unitCost != null && (!unitCost.isFinite || unitCost < 0)) {
      throw ArgumentError('سعر التكلفة غير صحيح');
    }
    final db = await _db;
    final existing = await db.query('inventory_items', columns: ['unit_cost'], where: 'id = ?', whereArgs: [itemId], limit: 1);
    if (existing.isEmpty) throw StateError('بند الجرد غير موجود');
    final effectiveCost = unitCost ?? (existing.first['unit_cost'] as num?)?.toDouble();
    await db.update('inventory_items', {
      'quantity': counted ? quantity : null,
      'quantity_status': counted ? 'counted' : 'not_counted',
      'unit_cost': effectiveCost, 'notes': notes,
      'selected_unit_id': selectedUnitId,
      'unit_conversion_factor': unitConversionFactor,
      'unit_cost_snapshot_name': selectedUnitName,
      'total_value': counted && effectiveCost != null ? quantity! * effectiveCost : 0,
    }, where: 'id = ?', whereArgs: [itemId]);
  }

  static Future<void> setItemIncluded(int itemId, bool included) async {
    final db = await _db;
    await db.update('inventory_items', {'included': included ? 1 : 0},
        where: 'id = ?', whereArgs: [itemId]);
  }

  static Future<int> addProductToSession({
    required int sessionId, required String name, required String unit,
    required int? categoryId,
  }) async {
    final productId = await saveProduct(name: name, unit: unit, categoryId: categoryId);
    final db = await _db;
    final category = await _categoryName(db, categoryId);
    return db.insert('inventory_items', {
      'session_id': sessionId, 'product_id': productId,
      'product_name': name.trim(), 'unit': unit.trim(),
      'category_name': category ?? 'غير مصنف', 'quantity': null,
      'quantity_status': 'not_counted', 'unit_cost': null,
      'previous_unit_cost': null, 'notes': '', 'included': 1, 'total_value': 0,
    });
  }

  static Future<void> saveFinancials({
    required int sessionId, required double cashAmount,
    required double extraDueToUs, required double extraDueFromUs,
  }) async {
    final db = await _db;
    await db.update('inventory_sessions', {
      'cash_amount': cashAmount, 'extra_due_to_us': extraDueToUs,
      'extra_due_from_us': extraDueFromUs,
      'updated_at': DateTime.now().toIso8601String(),
    }, where: 'id = ?', whereArgs: [sessionId]);
  }

  /// Adds catalogue items created after a draft was started without duplicating
  /// items already present (including items intentionally excluded from totals).
  static Future<void> ensureDraftItemsFromCatalogue(int sessionId) async {
    final db = await _db;
    await db.transaction((txn) async {
      final sessions = await txn.query('inventory_sessions',
          columns: ['status'], where: 'id = ?', whereArgs: [sessionId], limit: 1);
      if (sessions.isEmpty || sessions.first['status'] != 'draft') return;
      final products = await txn.query('inventory_products',
          where: 'is_active = 1', orderBy: 'name COLLATE NOCASE');
      for (final product in products) {
        final existing = await txn.query('inventory_items',
            columns: ['id'], where: 'session_id = ? AND product_id = ?',
            whereArgs: [sessionId, product['id']], limit: 1);
        if (existing.isNotEmpty) continue;
        await txn.insert('inventory_items', {
          'session_id': sessionId, 'product_id': product['id'],
          'product_name': product['name'], 'unit': product['unit'],
          'category_name': await _categoryName(txn, product['category_id'] as int?) ?? 'غير مصنف',
          'quantity': null, 'quantity_status': 'not_counted',
          'unit_cost': null, 'previous_unit_cost': null,
          'notes': '', 'included': 1, 'total_value': 0,
        });
      }
    });
  }

  static Future<List<Map<String, dynamic>>> getExtraDebts(int sessionId) async {
    final db = await _db;
    return db.query('inventory_extra_debts',
        where: 'session_id = ?', whereArgs: [sessionId],
        orderBy: 'person_name COLLATE NOCASE,id');
  }

  static Future<int> saveExtraDebt({
    int? id, required int sessionId, required String personName,
    required double dueToUs, required double dueFromUs,
  }) async {
    final db = await _db;
    final name = personName.trim();
    if (name.isEmpty) throw ArgumentError('اسم الشخص مطلوب');
    if (!dueToUs.isFinite || !dueFromUs.isFinite || dueToUs < 0 || dueFromUs < 0) {
      throw ArgumentError('المبالغ يجب أن تكون صفراً أو أكثر');
    }
    final sessions = await db.query('inventory_sessions',
        columns: ['status'], where: 'id = ?', whereArgs: [sessionId], limit: 1);
    if (sessions.isEmpty || sessions.first['status'] != 'draft') {
      throw StateError('يمكن تعديل الديون في المسودة فقط');
    }
    final now = DateTime.now().toIso8601String();
    final values = <String, Object?>{
      'session_id': sessionId, 'person_name': name,
      'due_to_us': dueToUs, 'due_from_us': dueFromUs, 'updated_at': now,
    };
    if (id == null) {
      values['created_at'] = now;
      return db.insert('inventory_extra_debts', values);
    }
    return db.update('inventory_extra_debts', values,
        where: 'id = ? AND session_id = ?', whereArgs: [id, sessionId]);
  }

  static Future<void> deleteExtraDebt(int id, int sessionId) async {
    final db = await _db;
    final sessions = await db.query('inventory_sessions',
        columns: ['status'], where: 'id = ?', whereArgs: [sessionId], limit: 1);
    if (sessions.isEmpty || sessions.first['status'] != 'draft') {
      throw StateError('يمكن تعديل الديون في المسودة فقط');
    }
    await db.delete('inventory_extra_debts',
        where: 'id = ? AND session_id = ?', whereArgs: [id, sessionId]);
  }

  static Future<Map<String, double>> getExtraDebtTotals(int sessionId) async {
    final db = await _db;
    final rows = await db.rawQuery('''
      SELECT COALESCE(SUM(due_to_us),0) AS due_to_us,
             COALESCE(SUM(due_from_us),0) AS due_from_us
      FROM inventory_extra_debts WHERE session_id=?
    ''', [sessionId]);
    return {
      'due_to_us': (rows.first['due_to_us'] as num).toDouble(),
      'due_from_us': (rows.first['due_from_us'] as num).toDouble(),
    };
  }

  static Future<Map<String, dynamic>> getSummary(int sessionId) async {
    final db = await _db;
    final rows = await db.rawQuery('''
      SELECT COUNT(CASE WHEN included=1 THEN 1 END) AS total_items,
        COUNT(CASE WHEN included=1 AND quantity_status='counted' THEN 1 END) AS counted_items,
        COUNT(CASE WHEN included=1 AND quantity_status!='counted' THEN 1 END) AS uncounted_items,
        COALESCE(SUM(CASE WHEN included=1 AND quantity_status='counted' THEN total_value ELSE 0 END),0) AS total_value
      FROM inventory_items WHERE session_id=?
    ''', [sessionId]);
    final categories = await db.rawQuery('''
      SELECT category_name,COUNT(*) AS item_count,
        COALESCE(SUM(CASE WHEN quantity_status='counted' THEN total_value ELSE 0 END),0) AS total_value
      FROM inventory_items WHERE session_id=? AND included=1
      GROUP BY category_name ORDER BY category_name COLLATE NOCASE
    ''', [sessionId]);
    return {...rows.first, 'categories': categories};
  }

  static Future<void> approveSession(int sessionId) async {
    final db = await _db;
    final session = await getSession(sessionId);
    if (session == null || session['status'] != 'draft') {
      throw StateError('هذه المسودة غير متاحة للاعتماد');
    }
    final debts = session['correction_of_id'] == null
        ? await DatabaseHelper.instance.totalDebts()
        : (session['debts_total'] as num? ?? 0).toDouble();
    final summary = await getSummary(sessionId);
    final cash = (session['cash_amount'] as num? ?? 0).toDouble();
    final extraTotals = await getExtraDebtTotals(sessionId);
    final extraToUs = extraTotals['due_to_us'] ?? 0;
    final extraFromUs = extraTotals['due_from_us'] ?? 0;
    final stock = (summary['total_value'] as num).toDouble();
    final now = DateTime.now().toIso8601String();
    await db.update('inventory_sessions', {
      'status': session['correction_of_id'] == null ? 'approved' : 'corrected',
      'approved_at': now, 'debts_total': debts, 'total_value': stock,
      'net_position': stock + cash + debts + extraToUs - extraFromUs,
      'updated_at': now,
    }, where: 'id = ?', whereArgs: [sessionId]);
  }

  static Future<void> deleteDraft(int sessionId) async {
    final db = await _db;
    await db.transaction((txn) async {
      final rows = await txn.query('inventory_sessions', columns: ['status'],
          where: 'id = ?', whereArgs: [sessionId], limit: 1);
      if (rows.isEmpty || rows.first['status'] != 'draft') {
        throw StateError('يمكن حذف المسودات فقط');
      }
      await txn.delete('inventory_items', where: 'session_id = ?', whereArgs: [sessionId]);
      await txn.delete('inventory_extra_debts', where: 'session_id = ?', whereArgs: [sessionId]);
      await txn.delete('inventory_sessions', where: 'id = ?', whereArgs: [sessionId]);
    });
  }

  static Future<Map<String, dynamic>> compare(int firstId, int secondId) async {
    final first = (await getItems(firstId)).where((item) => item['included'] == 1).toList();
    final second = (await getItems(secondId)).where((item) => item['included'] == 1).toList();
    final pairs = <String, Map<String, dynamic>>{};
    for (final item in first) {
      final key = item['product_id']?.toString() ??
          (item['product_name'].toString() + '|' + item['unit'].toString());
      pairs[key] = {'first': item, 'second': null};
    }
    for (final item in second) {
      final key = item['product_id']?.toString() ??
          (item['product_name'].toString() + '|' + item['unit'].toString());
      pairs.putIfAbsent(key, () => {'first': null, 'second': null});
      pairs[key]!['second'] = item;
    }
    final result = <Map<String, dynamic>>[];
    for (final pair in pairs.values) {
      final a = pair['first'] as Map<String, dynamic>?;
      final b = pair['second'] as Map<String, dynamic>?;
      if (a == null || b == null) {
        result.add({'name': (a ?? b)!['product_name'],
          'state': a == null ? 'جديد في الجرد الثاني' : 'غير موجود في الجرد الثاني',
          'quantity_difference': null, 'value_difference': null});
      } else {
        final ac = a['quantity_status'] == 'counted';
        final bc = b['quantity_status'] == 'counted';
        result.add({'name': a['product_name'],
          'state': !ac || !bc ? 'لم يكتمل الجرد في أحدهما' : 'مقارن',
          'quantity_difference': ac && bc
              ? (b['quantity'] as num).toDouble() - (a['quantity'] as num).toDouble() : null,
          'value_difference': ac && bc
              ? (b['total_value'] as num).toDouble() - (a['total_value'] as num).toDouble() : null});
      }
    }
    result.sort((a,b) => (a['name'] as String).compareTo(b['name'] as String));
    return {'items': result};
  }
}
