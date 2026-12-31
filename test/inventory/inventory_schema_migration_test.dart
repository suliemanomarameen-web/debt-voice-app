import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite/sqflite.dart' as sqflite;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:debt_voice_app/db/database_helper.dart';
import 'package:debt_voice_app/services/inventory_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('inventory migration, unit loading from read-only rows, snapshot totals and historic comparison', () async {
    sqfliteFfiInit();
    sqflite.databaseFactory = databaseFactoryFfi;
    final dir = await Directory.systemTemp.createTemp('inventory_module_test_');
    await sqflite.databaseFactory.setDatabasesPath(dir.path);
    final path = p.join(await sqflite.getDatabasesPath(), 'debt_book.db');

    final old = await sqflite.openDatabase(path, version: 21, onCreate: (db, version) async {
      await db.execute('CREATE TABLE customers(id INTEGER PRIMARY KEY, is_deleted INTEGER DEFAULT 0, is_permanently_deleted INTEGER DEFAULT 0)');
      await db.execute('CREATE TABLE transactions(id INTEGER PRIMARY KEY, customer_id INTEGER, amount REAL, type TEXT, is_deleted INTEGER DEFAULT 0)');
    });
    await old.insert('customers', {'id': 1, 'is_deleted': 0, 'is_permanently_deleted': 0});
    await old.insert('transactions', {'customer_id': 1, 'amount': 100, 'type': 'debt', 'is_deleted': 0});
    await old.insert('transactions', {'customer_id': 1, 'amount': 20, 'type': 'payment', 'is_deleted': 0});
    await old.close();

    final db = await DatabaseHelper.instance.database;
    final tables = await db.rawQuery("SELECT name FROM sqlite_master WHERE type='table'");
    final names = tables.map((r) => r['name']).toSet();
    expect(names, containsAll(['inventory_categories', 'inventory_products', 'inventory_sessions', 'inventory_items']));

    final categoryId = await InventoryService.saveCategory('مواد غذائية');
    final productId = await InventoryService.saveProduct(name: 'سكر', unit: 'كيلو', categoryId: categoryId);
    final baseUnits = await InventoryService.getProductUnits(productId);
    expect(baseUnits, hasLength(1));
    expect(baseUnits.single['unit_name'], 'كيلو');
    await InventoryService.saveProductUnit(productId: productId, unitName: 'كيس', conversionFactor: 25);
    expect((await InventoryService.getProductUnits(productId)), hasLength(2));
    final first = await InventoryService.createSession(name: 'الجرد الأول', accountant: 'محاسب');
    var items = await InventoryService.getItems(first);
    expect(items, hasLength(1));
    expect(items.single['available_units'], hasLength(2));
    await InventoryService.updateItem(itemId: items.single['id'] as int, counted: true, quantity: 3.5, unitCost: 2000, notes: 'سليم');
    await InventoryService.saveFinancials(sessionId: first, cashAmount: 100, extraDueToUs: 50, extraDueFromUs: 10);
    await InventoryService.saveExtraDebt(sessionId: first, personName: 'مورد أول', dueToUs: 50, dueFromUs: 10);
    await InventoryService.approveSession(first);

    final approved = await InventoryService.getSession(first);
    expect((approved!['total_value'] as num).toDouble(), 7000);
    expect((approved['debts_total'] as num).toDouble(), 80);
    expect((approved['net_position'] as num).toDouble(), 7220);
    expect((await InventoryService.getExtraDebts(first)).single['person_name'], 'مورد أول');

    final second = await InventoryService.createSession(name: 'الجرد الثاني', accountant: 'محاسب');
    items = await InventoryService.getItems(second);
    expect(items.single['product_id'], productId);
    final bag = (await InventoryService.getProductUnits(productId)).firstWhere((u) => u['unit_name'] == 'كيس');
    await InventoryService.updateItem(itemId: items.single['id'] as int, counted: true, quantity: 4, unitCost: 2500, notes: '', selectedUnitId: bag['id'] as int, selectedUnitName: 'كيس', unitConversionFactor: 25);
    final secondItems = await InventoryService.getItems(second);
    expect(secondItems.single['unit_cost_snapshot_name'], 'كيس');
    expect((secondItems.single['unit_conversion_factor'] as num).toDouble(), 25);
    expect((secondItems.single['total_value'] as num).toDouble(), 10000);
    await InventoryService.approveSession(second);

    final comparison = await InventoryService.compare(first, second);
    final row = (comparison['items'] as List<Map<String, dynamic>>).single;
    expect((row['quantity_difference'] as double), 0.5);
    expect((row['value_difference'] as double), 3000);
    final stillOriginal = await InventoryService.getSession(first);
    expect((stillOriginal!['total_value'] as num).toDouble(), 7000);
    expect((stillOriginal['net_position'] as num).toDouble(), 7220);

    await db.insert('transactions', {'customer_id': 1, 'amount': 500, 'type': 'debt', 'is_deleted': 0});
    final correction = await InventoryService.createSession(name: 'تصحيح الجرد الأول', accountant: 'محاسب', correctionOfSessionId: first);
    final correctionSnapshot = await InventoryService.getSession(correction);
    expect((correctionSnapshot!['cash_amount'] as num).toDouble(), 100);
    expect((correctionSnapshot['debts_total'] as num).toDouble(), 80);
    await InventoryService.approveSession(correction);
    final corrected = await InventoryService.getSession(correction);
    expect(corrected!['status'], 'corrected');
    expect((corrected['debts_total'] as num).toDouble(), 80);
    expect((corrected['net_position'] as num).toDouble(), 7220);
    expect((await InventoryService.getExtraDebts(correction)).single['person_name'], 'مورد أول');

    await db.close();
    await dir.delete(recursive: true);
  });
}
