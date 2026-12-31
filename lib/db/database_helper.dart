import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart';
import 'package:sqflite/sqflite.dart' hide Transaction;
import 'package:uuid/uuid.dart';
import '../config/app_settings.dart';
import '../config/build_flavor.dart';
import '../models/customer.dart';
import '../models/transaction.dart';
import '../models/log_event.dart';
import '../services/settings_service.dart';
import '../services/device_service.dart';

class DatabaseHelper {
  static final DatabaseHelper instance = DatabaseHelper._init();
  static Database? _db;
  DatabaseHelper._init();

  static void Function()? onDataChanged;

  static const _uuid = Uuid();

  Future<Database> get database async {
    if (_db != null) return _db!;
    _db = await _initDB(
      kIsExperimentalBuild ? 'debt_book_experimental.db' : 'debt_book.db',
    );
    return _db!;
  }

  Future<Database> _initDB(String file) async {
    final path = join(await getDatabasesPath(), file);
    return openDatabase(
      path,
      version: 24,
      onCreate: _createDB,
      onUpgrade: _upgrade,
    );
  }

  // ═══════════════════════════════════════════════════════════
  // إنشاء الجداول (v16)
  // ═══════════════════════════════════════════════════════════
  Future _createDB(Database db, int v) async {
    await db.execute('''
      CREATE TABLE customers(
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        cloud_id TEXT UNIQUE,
        name TEXT NOT NULL,
        name_normalized TEXT,
        phone TEXT,
        account_type TEXT DEFAULT 'customer',
        note TEXT,
        photo_path TEXT,
        category TEXT DEFAULT 'normal',
        max_balance REAL,
        is_active INTEGER DEFAULT 1,
        created_by TEXT,
        created_from_device TEXT,
        updated_by TEXT,
        updated_at TEXT,
        is_deleted INTEGER DEFAULT 0,
        is_permanently_deleted INTEGER DEFAULT 0,
        deleted_at TEXT,
        deleted_by TEXT,
        created_at TEXT NOT NULL
      )
    ''');

    try {
      await db.execute(
          "CREATE INDEX IF NOT EXISTS idx_customers_name_normalized ON customers(name_normalized)");
    } catch (_) {}

    await db.execute('''
      CREATE TABLE transactions(
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        cloud_id TEXT UNIQUE,
        customer_id INTEGER NOT NULL,
        code TEXT UNIQUE,
        accountant TEXT,
        created_from_device TEXT,
        source TEXT,
        cashbox_id TEXT,
        original_transaction_cloud_id TEXT,
        operation_group_id TEXT,
        amount REAL NOT NULL,
        currency TEXT DEFAULT 'YER',
        type TEXT NOT NULL,
        items TEXT,
        updated_by TEXT,
        updated_at TEXT,
        last_modified_by TEXT,
        last_modified_from TEXT,
        is_deleted INTEGER DEFAULT 0,
        deleted_at TEXT,
        deleted_by TEXT,
        created_at TEXT NOT NULL,
        FOREIGN KEY(customer_id) REFERENCES customers(id)
      )
    ''');



    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_transactions_operation_group ON transactions(operation_group_id)');

    await db.execute('''
      CREATE TABLE cashboxes(
        cashbox_id TEXT PRIMARY KEY,
        name TEXT NOT NULL,
        color INTEGER NOT NULL DEFAULT 4280391411,
        sort_order INTEGER NOT NULL DEFAULT 0,
        is_enabled INTEGER NOT NULL DEFAULT 1,
        debt_keywords TEXT NOT NULL DEFAULT '[]',
        payment_keywords TEXT NOT NULL DEFAULT '[]',
        return_keywords TEXT NOT NULL DEFAULT '[]',
        updated_at TEXT NOT NULL
      )
    ''');
    await db.execute('''
      CREATE TABLE payment_allocations(
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        allocation_id TEXT NOT NULL UNIQUE,
        payment_cloud_id TEXT NOT NULL,
        customer_cloud_id TEXT,
        cashbox_id TEXT NOT NULL,
        amount REAL NOT NULL,
        currency TEXT NOT NULL DEFAULT 'YER',
        created_at TEXT NOT NULL,
        updated_at TEXT NOT NULL,
        is_deleted INTEGER NOT NULL DEFAULT 0,
        allocation_group_id TEXT,
        group_updated_at TEXT
      )
    ''');
    await db.execute("CREATE INDEX idx_payment_alloc_payment ON payment_allocations(payment_cloud_id)");
    await db.execute("CREATE INDEX idx_payment_alloc_customer ON payment_allocations(customer_cloud_id)");
    await db.execute("CREATE INDEX idx_transactions_original_cloud ON transactions(original_transaction_cloud_id)");
    await db.insert('cashboxes', {
      'cashbox_id': 'cashbox_1',
      'name': 'الصندوق 1',
      'color': 0xFF4CAF50,
      'sort_order': 0,
      'is_enabled': 1,
      'debt_keywords': '[]',
      'payment_keywords': '[]',
      'return_keywords': '[]',
      'updated_at': DateTime.now().toIso8601String(),
    });
    await db.insert('cashboxes', {
      'cashbox_id': 'cashbox_balance',
      'name': 'صندوق الرصيد',
      'color': 0xFF2196F3,
      'sort_order': 1,
      'is_enabled': 1,
      'debt_keywords': '["رصيد","باقة","باقه","باقي رصيد","باقي باقة","باقي باقه"]',
      'payment_keywords': '["نقد رصيد","حوالة رصيد","حواله رصيد","سداد رصيد"]',
      'return_keywords': '["مرتجع رصيد","مرتجع باقة","مرتجع باقه"]',
      'updated_at': DateTime.now().toIso8601String(),
    });

    await db.execute('''
      CREATE TABLE used_codes(
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        code TEXT UNIQUE NOT NULL,
        type TEXT NOT NULL,
        created_at TEXT NOT NULL
      )
    ''');

    await db.execute('''
      CREATE TABLE log_events(
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        action TEXT NOT NULL,
        description TEXT NOT NULL,
        level TEXT NOT NULL,
        category TEXT NOT NULL,
        accountant TEXT,
        related_id TEXT,
        metadata TEXT,
        audio_path TEXT,
        is_acknowledged INTEGER DEFAULT 0,
        needs_acknowledgement INTEGER DEFAULT 0,
        created_at TEXT NOT NULL
      )
    ''');

    await db.execute('''
      CREATE TABLE settings(
        key TEXT PRIMARY KEY,
        value TEXT
      )
    ''');

    await db.execute('''
      CREATE TABLE deleted_tombstones(
        cloud_id TEXT PRIMARY KEY,
        type TEXT NOT NULL,
        deleted_at TEXT NOT NULL
      )
    ''');

    await db.execute('''
      CREATE TABLE pending_duplicates(
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        type TEXT NOT NULL,
        local_cloud_id TEXT NOT NULL,
        cloud_cloud_id TEXT NOT NULL,
        similarity_score REAL DEFAULT 1.0,
        similarity_level TEXT DEFAULT 'confirmed',
        detected_at TEXT NOT NULL,
        status TEXT DEFAULT 'pending',
        resolution TEXT,
        resolved_at TEXT,
        resolved_by TEXT,
        metadata TEXT
      )
    ''');

    try {
      await db.execute(
          "CREATE INDEX IF NOT EXISTS idx_pending_duplicates_status ON pending_duplicates(status)");
      await db.execute(
          "CREATE INDEX IF NOT EXISTS idx_pending_duplicates_type ON pending_duplicates(type)");
      await db.execute(
          "CREATE INDEX IF NOT EXISTS idx_pending_duplicates_local ON pending_duplicates(local_cloud_id)");
      await db.execute(
          "CREATE INDEX IF NOT EXISTS idx_pending_duplicates_cloud ON pending_duplicates(cloud_cloud_id)");
    } catch (_) {}

    await db.execute('''
      CREATE TABLE pending_notifications(
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        type TEXT NOT NULL,
        text TEXT,
        audio_path TEXT,
        intent TEXT,
        customer_name TEXT,
        amount REAL,
        currency TEXT DEFAULT 'YER',
        items TEXT,
        account_type TEXT,
        match_type TEXT,
        matched_customer_id INTEGER,
        matched_customer_name TEXT,
        candidates TEXT,
        status TEXT DEFAULT 'pending',
        created_at TEXT NOT NULL,
        expires_at TEXT
      )
    ''');

    try {
      await db.execute(
          "CREATE INDEX IF NOT EXISTS idx_pending_notifications_status ON pending_notifications(status)");
      await db.execute(
          "CREATE INDEX IF NOT EXISTS idx_pending_notifications_expires ON pending_notifications(expires_at)");
    } catch (_) {}
    await _createInventoryTables(db);
  }

  // ═══════════════════════════════════════════════════════════
  // ترقية قاعدة البيانات
  // ═══════════════════════════════════════════════════════════
  Future _upgrade(Database db, int oldV, int newV) async {
    if (oldV < 2) {
      try {
        await db.execute(
            "ALTER TABLE customers ADD COLUMN account_type TEXT DEFAULT 'customer'");
        await db.execute("ALTER TABLE customers ADD COLUMN note TEXT");
      } catch (_) {}
    }
    if (oldV < 3) {
      try {
        await db.execute("ALTER TABLE customers ADD COLUMN photo_path TEXT");
        await db.execute(
            "ALTER TABLE customers ADD COLUMN category TEXT DEFAULT 'normal'");
      } catch (_) {}
    }
    if (oldV < 4) {
      try {
        await db.execute("ALTER TABLE transactions ADD COLUMN code TEXT");
        await db.execute('''
          CREATE TABLE IF NOT EXISTS used_codes(
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            code TEXT UNIQUE NOT NULL,
            type TEXT NOT NULL,
            created_at TEXT NOT NULL
          )
        ''');
      } catch (_) {}
    }
    if (oldV < 5) {
      try {
        await db.execute(
            "ALTER TABLE transactions ADD COLUMN accountant TEXT");
      } catch (_) {}
    }
    if (oldV < 6) {
      try {
        await db.execute(
            "ALTER TABLE customers ADD COLUMN is_active INTEGER DEFAULT 1");
      } catch (_) {}
    }
    if (oldV < 7) {
      await _ensureAllColumns(db);
    }
    if (oldV < 8) {
      try {
        await db.execute("ALTER TABLE transactions ADD COLUMN source TEXT");
      } catch (_) {}
    }
    if (oldV < 9) {
      try {
        await db.execute('''
          CREATE TABLE IF NOT EXISTS log_events(
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            action TEXT NOT NULL,
            description TEXT NOT NULL,
            level TEXT NOT NULL,
            category TEXT NOT NULL,
            accountant TEXT,
            related_id TEXT,
            metadata TEXT,
            audio_path TEXT,
            is_acknowledged INTEGER DEFAULT 0,
            created_at TEXT NOT NULL
          )
        ''');
        await db.execute('''
          CREATE TABLE IF NOT EXISTS settings(
            key TEXT PRIMARY KEY,
            value TEXT
          )
        ''');
      } catch (_) {}
    }

    if (oldV < 10) {
      try {
        await _addColumnIfMissing(db, 'customers', 'cloud_id', 'TEXT');
        await _addColumnIfMissing(db, 'customers', 'created_by', 'TEXT');
        await _addColumnIfMissing(db, 'customers', 'updated_by', 'TEXT');
        await _addColumnIfMissing(db, 'customers', 'updated_at', 'TEXT');
        await _addColumnIfMissing(db, 'customers', 'is_deleted',
            'INTEGER DEFAULT 0');
        await _addColumnIfMissing(db, 'customers', 'deleted_at', 'TEXT');
        await _addColumnIfMissing(db, 'customers', 'deleted_by', 'TEXT');

        await _addColumnIfMissing(db, 'transactions', 'cloud_id', 'TEXT');
        await _addColumnIfMissing(db, 'transactions', 'updated_by', 'TEXT');
        await _addColumnIfMissing(db, 'transactions', 'updated_at', 'TEXT');
        await _addColumnIfMissing(
            db, 'transactions', 'last_modified_by', 'TEXT');
        await _addColumnIfMissing(
            db, 'transactions', 'last_modified_from', 'TEXT');
        await _addColumnIfMissing(db, 'transactions', 'is_deleted',
            'INTEGER DEFAULT 0');
        await _addColumnIfMissing(db, 'transactions', 'deleted_at', 'TEXT');
        await _addColumnIfMissing(db, 'transactions', 'deleted_by', 'TEXT');

        try {
          await db.execute(
              "CREATE INDEX IF NOT EXISTS idx_customers_is_deleted ON customers(is_deleted)");
          await db.execute(
              "CREATE INDEX IF NOT EXISTS idx_transactions_is_deleted ON transactions(is_deleted)");
          await db.execute(
              "CREATE INDEX IF NOT EXISTS idx_customers_cloud_id ON customers(cloud_id)");
          await db.execute(
              "CREATE INDEX IF NOT EXISTS idx_transactions_cloud_id ON transactions(cloud_id)");
        } catch (_) {}

        try {
          await db.execute(
              "UPDATE customers SET updated_at = created_at WHERE updated_at IS NULL");
          await db.execute(
              "UPDATE transactions SET updated_at = created_at WHERE updated_at IS NULL");
        } catch (_) {}

        debugPrint(
            '✅ [DB] Upgraded to v10 (tracking + soft delete + cloudId)');
      } catch (e) {
        debugPrint('⚠️ [DB v10] $e');
      }
    }

    if (oldV < 11) {
      try {
        await _addColumnIfMissing(
            db, 'log_events', 'needs_acknowledgement', 'INTEGER DEFAULT 0');
        try {
          await db.execute(
              "CREATE INDEX IF NOT EXISTS idx_log_events_needs_ack ON log_events(needs_acknowledgement)");
        } catch (_) {}
        debugPrint('✅ [DB] Upgraded to v11 (needs_acknowledgement)');
      } catch (e) {
        debugPrint('⚠️ [DB v11] $e');
      }
    }

    if (oldV < 12) {
      try {
        await db.execute('''
          CREATE TABLE IF NOT EXISTS deleted_tombstones(
            cloud_id TEXT PRIMARY KEY,
            type TEXT NOT NULL,
            deleted_at TEXT NOT NULL
          )
        ''');
        debugPrint('✅ [DB] Upgraded to v12 (tombstones)');
      } catch (e) {
        debugPrint('⚠️ [DB v12] $e');
      }
    }

    if (oldV < 13) {
      try {
        await _addColumnIfMissing(
          db,
          'customers',
          'is_permanently_deleted',
          'INTEGER DEFAULT 0',
        );
        try {
          await db.execute(
              "CREATE INDEX IF NOT EXISTS idx_customers_is_perm_deleted "
              "ON customers(is_permanently_deleted)");
        } catch (_) {}
        debugPrint('✅ [DB] Upgraded to v13 (is_permanently_deleted)');
      } catch (e) {
        debugPrint('⚠️ [DB v13] $e');
      }
    }

    if (oldV < 14) {
      try {
        await db.execute('''
          CREATE TABLE IF NOT EXISTS pending_duplicates(
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            type TEXT NOT NULL,
            local_cloud_id TEXT NOT NULL,
            cloud_cloud_id TEXT NOT NULL,
            similarity_score REAL DEFAULT 1.0,
            similarity_level TEXT DEFAULT 'confirmed',
            detected_at TEXT NOT NULL,
            status TEXT DEFAULT 'pending',
            resolution TEXT,
            resolved_at TEXT,
            resolved_by TEXT,
            metadata TEXT
          )
        ''');
        try {
          await db.execute(
              "CREATE INDEX IF NOT EXISTS idx_pending_duplicates_status ON pending_duplicates(status)");
          await db.execute(
              "CREATE INDEX IF NOT EXISTS idx_pending_duplicates_type ON pending_duplicates(type)");
          await db.execute(
              "CREATE INDEX IF NOT EXISTS idx_pending_duplicates_local ON pending_duplicates(local_cloud_id)");
          await db.execute(
              "CREATE INDEX IF NOT EXISTS idx_pending_duplicates_cloud ON pending_duplicates(cloud_cloud_id)");
        } catch (_) {}
        debugPrint('✅ [DB] Upgraded to v14 (pending_duplicates)');
      } catch (e) {
        debugPrint('⚠️ [DB v14] $e');
      }
    }

    if (oldV < 15) {
      try {
        await db.execute('''
          CREATE TABLE IF NOT EXISTS pending_notifications(
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            type TEXT NOT NULL,
            text TEXT,
            audio_path TEXT,
            intent TEXT,
            customer_name TEXT,
            amount REAL,
            currency TEXT DEFAULT 'YER',
            items TEXT,
            account_type TEXT,
            match_type TEXT,
            matched_customer_id INTEGER,
            matched_customer_name TEXT,
            candidates TEXT,
            status TEXT DEFAULT 'pending',
            created_at TEXT NOT NULL,
            expires_at TEXT
          )
        ''');
        try {
          await db.execute(
              "CREATE INDEX IF NOT EXISTS idx_pending_notifications_status ON pending_notifications(status)");
          await db.execute(
              "CREATE INDEX IF NOT EXISTS idx_pending_notifications_expires ON pending_notifications(expires_at)");
        } catch (_) {}
        debugPrint('✅ [DB] Upgraded to v15 (pending_notifications)');
      } catch (e) {
        debugPrint('⚠️ [DB v15] $e');
      }
    }

    if (oldV < 17) {
      await _addColumnIfMissing(db, 'customers', 'created_from_device', 'TEXT');
      await _addColumnIfMissing(db, 'transactions', 'created_from_device', 'TEXT');

      // Verify both columns exist before allowing SQLite to advance user_version.
      final customerColumns =
          await db.rawQuery('PRAGMA table_info(customers)');
      final transactionColumns =
          await db.rawQuery('PRAGMA table_info(transactions)');
      final hasCustomerOrigin =
          customerColumns.any((column) => column['name'] == 'created_from_device');
      final hasTransactionOrigin =
          transactionColumns.any((column) => column['name'] == 'created_from_device');

      if (!hasCustomerOrigin || !hasTransactionOrigin) {
        throw StateError(
          'Database v17 migration failed: created_from_device column is missing',
        );
      }

      debugPrint('✅ [DB] Upgraded to v17 (created_from_device verified)');
    }

    if (oldV < 16) {
      try {
        await _addColumnIfMissing(
            db, 'customers', 'name_normalized', 'TEXT');

        // املأ العمود للصفوف الموجودة
        try {
          final rows = await db.query('customers', columns: ['id', 'name']);
          for (final row in rows) {
            final name = row['name'] as String? ?? '';
            final id = row['id'] as int;
            final normalized = normalizeArabicName(name);
            await db.update(
              'customers',
              {'name_normalized': normalized},
              where: 'id = ?',
              whereArgs: [id],
            );
          }
        } catch (e) {
          debugPrint('⚠️ [DB v16] fill normalized: $e');
        }

        try {
          await db.execute(
              "CREATE INDEX IF NOT EXISTS idx_customers_name_normalized ON customers(name_normalized)");
        } catch (_) {}

        debugPrint('✅ [DB] Upgraded to v16 (name_normalized)');
      } catch (e) {
        debugPrint('⚠️ [DB v16] $e');
      }
    }
    if (oldV < 18) {
      await _addColumnIfMissing(db, 'transactions', 'cashbox_id', 'TEXT');
      await db.execute('''
        CREATE TABLE IF NOT EXISTS cashboxes(
          cashbox_id TEXT PRIMARY KEY,
          name TEXT NOT NULL,
          color INTEGER NOT NULL DEFAULT 4280391411,
          sort_order INTEGER NOT NULL DEFAULT 0,
          is_enabled INTEGER NOT NULL DEFAULT 1,
          debt_keywords TEXT NOT NULL DEFAULT '[]',
          payment_keywords TEXT NOT NULL DEFAULT '[]',
          return_keywords TEXT NOT NULL DEFAULT '[]',
          updated_at TEXT NOT NULL
        )
      ''');
      await db.execute('''
        CREATE TABLE IF NOT EXISTS payment_allocations(
          id INTEGER PRIMARY KEY AUTOINCREMENT,
          allocation_id TEXT NOT NULL UNIQUE,
          payment_cloud_id TEXT NOT NULL,
          customer_cloud_id TEXT,
          cashbox_id TEXT NOT NULL,
          amount REAL NOT NULL,
          currency TEXT NOT NULL DEFAULT 'YER',
          created_at TEXT NOT NULL,
          updated_at TEXT NOT NULL,
          is_deleted INTEGER NOT NULL DEFAULT 0,
          allocation_group_id TEXT,
          group_updated_at TEXT
        )
      ''');
      await db.execute("CREATE INDEX IF NOT EXISTS idx_payment_alloc_payment ON payment_allocations(payment_cloud_id)");
      await db.execute("CREATE INDEX IF NOT EXISTS idx_payment_alloc_customer ON payment_allocations(customer_cloud_id)");
      await db.insert('cashboxes', {
        'cashbox_id': 'cashbox_1', 'name': 'الصندوق 1',
        'color': 0xFF4CAF50, 'sort_order': 0, 'is_enabled': 1,
        'debt_keywords': '[]', 'payment_keywords': '[]',
        'return_keywords': '[]', 'updated_at': DateTime.now().toIso8601String(),
      }, conflictAlgorithm: ConflictAlgorithm.ignore);
      await db.insert('cashboxes', {
        'cashbox_id': 'cashbox_balance', 'name': 'صندوق الرصيد',
        'color': 0xFF2196F3, 'sort_order': 1, 'is_enabled': 1,
        'debt_keywords': '["رصيد","باقة","باقه","باقي رصيد","باقي باقة","باقي باقه"]',
        'payment_keywords': '["نقد رصيد","حوالة رصيد","حواله رصيد","سداد رصيد"]',
        'return_keywords': '["مرتجع رصيد","مرتجع باقة","مرتجع باقه"]',
        'updated_at': DateTime.now().toIso8601String(),
      }, conflictAlgorithm: ConflictAlgorithm.ignore);
      await db.update('transactions', {'cashbox_id': 'cashbox_1'},
          where: 'cashbox_id IS NULL OR cashbox_id = ?', whereArgs: ['']);
      // احتفظ بعملة العملية ووقت آخر تعديل الأصليين متى كانا موجودين.
      // بعض قواعد البيانات القديمة جداً لا تحتوي على هذين العمودين؛
      // في هذه الحالة فقط نستخدم القيم الافتراضية المتوافقة مع مخططها.
      final transactionColumnInfo =
          await db.rawQuery('PRAGMA table_info(transactions)');
      final transactionColumnNames = transactionColumnInfo
          .map((column) => column['name'] as String)
          .toSet();
      final currencyExpression = transactionColumnNames.contains('currency')
          ? "COALESCE(t.currency, 'YER')"
          : "'YER'";
      final updatedAtExpression =
          transactionColumnNames.contains('updated_at')
              ? 'COALESCE(t.updated_at, t.created_at, CURRENT_TIMESTAMP)'
              : 'COALESCE(t.created_at, CURRENT_TIMESTAMP)';

      await db.execute('''
        INSERT OR IGNORE INTO payment_allocations(
          allocation_id, payment_cloud_id, customer_cloud_id, cashbox_id,
          amount, currency, created_at, updated_at, is_deleted
        )
        SELECT
          'legacy-' || COALESCE(t.cloud_id, t.id),
          COALESCE(t.cloud_id, 'legacy-' || t.id),
          c.cloud_id,
          'cashbox_1',
          t.amount,
          $currencyExpression,
          COALESCE(t.created_at, CURRENT_TIMESTAMP),
          $updatedAtExpression,
          COALESCE(t.is_deleted, 0)
        FROM transactions t
        LEFT JOIN customers c ON c.id = t.customer_id
        WHERE t.type = 'payment'
      ''');
      debugPrint('✅ [DB] Upgraded to v18 (cashboxes and payment allocations)');
    }

    if (oldV < 19) {
      await _addColumnIfMissing(
        db,
        'transactions',
        'original_transaction_cloud_id',
        'TEXT',
      );
      await db.execute(
        "CREATE INDEX IF NOT EXISTS idx_transactions_original_cloud ON transactions(original_transaction_cloud_id)",
      );
      debugPrint('✅ [DB] Upgraded to v19 (original transaction link)');
    }
    if (oldV < 21) {
      try {
        await _addColumnIfMissing(
          db, 'transactions', 'operation_group_id', 'TEXT');
        await db.execute(
          "CREATE INDEX IF NOT EXISTS idx_transactions_operation_group ON transactions(operation_group_id)");
        debugPrint('✅ [DB] Upgraded to v21 (linked operation groups)');
      } catch (e) {
        debugPrint('⚠️ [DB v21] $e');
      }
    }

    if (oldV < 20) {
      await _addColumnIfMissing(db, 'payment_allocations', 'allocation_group_id', 'TEXT');
      await _addColumnIfMissing(db, 'payment_allocations', 'group_updated_at', 'TEXT');
      await db.execute("""
        UPDATE payment_allocations
        SET allocation_group_id = 'legacy-group-' || payment_cloud_id
        WHERE allocation_group_id IS NULL OR allocation_group_id = ''
      """);
      await db.execute('''
        UPDATE payment_allocations
        SET group_updated_at = COALESCE(
          (SELECT MAX(a2.updated_at) FROM payment_allocations a2
           WHERE a2.payment_cloud_id = payment_allocations.payment_cloud_id),
          updated_at
        )
        WHERE group_updated_at IS NULL OR group_updated_at = ''
      ''');
    }
    if (oldV < 22) {
      await _createInventoryTables(db);
      debugPrint('✅ [DB] Upgraded to v22 (inventory count module)');
    }
    if (oldV < 23) {
      await db.execute('''
        CREATE TABLE IF NOT EXISTS inventory_extra_debts(
          id INTEGER PRIMARY KEY AUTOINCREMENT,
          session_id INTEGER NOT NULL,
          person_name TEXT NOT NULL,
          due_to_us REAL NOT NULL DEFAULT 0,
          due_from_us REAL NOT NULL DEFAULT 0,
          created_at TEXT NOT NULL,
          updated_at TEXT NOT NULL
        )
      ''');
      await db.execute('''
        INSERT INTO inventory_extra_debts(
          session_id, person_name, due_to_us, due_from_us, created_at, updated_at
        )
        SELECT id, 'مبالغ سابقة غير مفصلة',
          COALESCE(extra_due_to_us,0), COALESCE(extra_due_from_us,0),
          COALESCE(created_at,started_at), COALESCE(updated_at,started_at)
        FROM inventory_sessions
        WHERE COALESCE(extra_due_to_us,0) != 0 OR COALESCE(extra_due_from_us,0) != 0
      ''');
      await db.execute('CREATE INDEX IF NOT EXISTS idx_inventory_extra_debts_session ON inventory_extra_debts(session_id)');
      debugPrint('✅ [DB] Upgraded to v23 (per-person inventory debts)');
    }

    if (oldV < 24) {
      await db.execute('''
        CREATE TABLE IF NOT EXISTS inventory_product_units(
          id INTEGER PRIMARY KEY AUTOINCREMENT,
          product_id INTEGER NOT NULL,
          unit_name TEXT NOT NULL,
          conversion_factor REAL NOT NULL DEFAULT 1,
          is_base INTEGER NOT NULL DEFAULT 0,
          sort_order INTEGER NOT NULL DEFAULT 0,
          created_at TEXT NOT NULL,
          updated_at TEXT NOT NULL
        )
      ''');
      await _addColumnIfMissing(db, 'inventory_items', 'selected_unit_id', 'INTEGER');
      await _addColumnIfMissing(db, 'inventory_items', 'unit_conversion_factor', 'REAL NOT NULL DEFAULT 1');
      await _addColumnIfMissing(db, 'inventory_items', 'unit_cost_snapshot_name', 'TEXT');
      final products = await db.query('inventory_products');
      for (final product in products) {
        final existing = await db.query('inventory_product_units',
          columns: ['id'], where: 'product_id = ?', whereArgs: [product['id']], limit: 1);
        if (existing.isEmpty) {
          final now = DateTime.now().toIso8601String();
          await db.insert('inventory_product_units', {
            'product_id': product['id'], 'unit_name': product['unit'],
            'conversion_factor': 1, 'is_base': 1, 'sort_order': 0,
            'created_at': now, 'updated_at': now,
          });
        }
      }
      await db.execute('CREATE INDEX IF NOT EXISTS idx_inventory_product_units_product ON inventory_product_units(product_id)');
      debugPrint('✅ [DB] Upgraded to v24 (multiple product units)');
    }
  }

  Future<void> _createInventoryTables(Database db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS inventory_categories(
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        name TEXT NOT NULL,
        created_at TEXT NOT NULL
      )
    ''');
    await db.execute('''
      CREATE TABLE IF NOT EXISTS inventory_products(
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        name TEXT NOT NULL,
        unit TEXT NOT NULL,
        category_id INTEGER,
        is_active INTEGER NOT NULL DEFAULT 1,
        created_at TEXT NOT NULL,
        updated_at TEXT NOT NULL
      )
    ''');
    await db.execute('''
      CREATE TABLE IF NOT EXISTS inventory_product_units(
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        product_id INTEGER NOT NULL,
        unit_name TEXT NOT NULL,
        conversion_factor REAL NOT NULL DEFAULT 1,
        is_base INTEGER NOT NULL DEFAULT 0,
        sort_order INTEGER NOT NULL DEFAULT 0,
        created_at TEXT NOT NULL,
        updated_at TEXT NOT NULL
      )
    ''');
    await db.execute('''
      CREATE TABLE IF NOT EXISTS inventory_sessions(
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        name TEXT,
        status TEXT NOT NULL DEFAULT 'draft',
        accountant TEXT,
        started_at TEXT NOT NULL,
        approved_at TEXT,
        cash_amount REAL NOT NULL DEFAULT 0,
        debts_total REAL NOT NULL DEFAULT 0,
        extra_due_to_us REAL NOT NULL DEFAULT 0,
        extra_due_from_us REAL NOT NULL DEFAULT 0,
        total_value REAL NOT NULL DEFAULT 0,
        net_position REAL NOT NULL DEFAULT 0,
        correction_of_id INTEGER,
        created_at TEXT NOT NULL,
        updated_at TEXT NOT NULL
      )
    ''');
    await db.execute('''
      CREATE TABLE IF NOT EXISTS inventory_items(
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        session_id INTEGER NOT NULL,
        product_id INTEGER,
        product_name TEXT NOT NULL,
        unit TEXT NOT NULL,
        category_name TEXT NOT NULL DEFAULT 'غير مصنف',
        quantity REAL,
        quantity_status TEXT NOT NULL DEFAULT 'not_counted',
        unit_cost REAL,
        previous_unit_cost REAL,
        selected_unit_id INTEGER,
        unit_conversion_factor REAL NOT NULL DEFAULT 1,
        unit_cost_snapshot_name TEXT,
        notes TEXT,
        included INTEGER NOT NULL DEFAULT 1,
        total_value REAL NOT NULL DEFAULT 0
      )
    ''');
    await db.execute('''
      CREATE TABLE IF NOT EXISTS inventory_extra_debts(
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        session_id INTEGER NOT NULL,
        person_name TEXT NOT NULL,
        due_to_us REAL NOT NULL DEFAULT 0,
        due_from_us REAL NOT NULL DEFAULT 0,
        created_at TEXT NOT NULL,
        updated_at TEXT NOT NULL
      )
    ''');
    await db.execute('CREATE INDEX IF NOT EXISTS idx_inventory_extra_debts_session ON inventory_extra_debts(session_id)');
    await db.execute('CREATE INDEX IF NOT EXISTS idx_inventory_products_active ON inventory_products(is_active)');
    await db.execute('CREATE INDEX IF NOT EXISTS idx_inventory_product_units_product ON inventory_product_units(product_id)');
    await db.execute('CREATE INDEX IF NOT EXISTS idx_inventory_items_session ON inventory_items(session_id)');
    await db.execute('CREATE INDEX IF NOT EXISTS idx_inventory_items_product ON inventory_items(product_id)');
    await db.execute('CREATE INDEX IF NOT EXISTS idx_inventory_sessions_status ON inventory_sessions(status)');
  }

  // ═══════════════════════════════════════════════════════════
  // 🆕 تطبيع الاسم العربي — للبحث الذكي
  // ═══════════════════════════════════════════════════════════

  /// توحيد الهمزات والتاء المربوطة والتنوين والألف المقصورة
  ///
  /// أمثلة:
  /// - "أحمد" = "احمد" = "أحمَد"
  /// - "فاطمة" = "فاطمه"
  /// - "مصطفى" = "مصطفي"
  /// - "عبد الله" = "عبدالله" (بعد حذف المسافات المتعددة)
  static String normalizeArabicName(String input) {
    String n = input.trim();
    if (n.isEmpty) return '';

    // 1. حذف التشكيل (فتحة، ضمة، كسرة، سكون، شدة، تنوين)
    n = n.replaceAll(RegExp(r'[\u064B-\u065F\u0670]'), '');

    // 2. حذف التطويل (الكشيدة)
    n = n.replaceAll('\u0640', '');

    // 3. توحيد الهمزات (أ إ آ → ا)
    n = n.replaceAll(RegExp(r'[أإآ]'), 'ا');

    // 4. توحيد الألف المقصورة (ى → ي)
    n = n.replaceAll('ى', 'ي');

    // 5. توحيد التاء المربوطة (ة → ه)
    n = n.replaceAll('ة', 'ه');

    // 6. توحيد الهمزة على ياء (ئ → ي)
    n = n.replaceAll('ئ', 'ي');

    // 7. توحيد الهمزة على واو (ؤ → و)
    n = n.replaceAll('ؤ', 'و');

    // 8. توحيد المسافات المتعددة
    n = n.replaceAll(RegExp(r'\s+'), ' ');

    return n.toLowerCase().trim();
  }

  Future<void> _addColumnIfMissing(
    Database db,
    String table,
    String column,
    String type,
  ) async {
    try {
      final info = await db.rawQuery('PRAGMA table_info($table)');
      final cols = info.map((c) => c['name'] as String).toSet();
      if (!cols.contains(column)) {
        await db.execute('ALTER TABLE $table ADD COLUMN $column $type');
      }
    } catch (e) {
      debugPrint('⚠️ _addColumnIfMissing $table.$column: $e');
    }
  }

  Future<void> _ensureAllColumns(Database db) async {
    try {
      final customersInfo = await db.rawQuery('PRAGMA table_info(customers)');
      final customersCols =
          customersInfo.map((c) => c['name'] as String).toSet();

      final transactionsInfo =
          await db.rawQuery('PRAGMA table_info(transactions)');
      final transactionsCols =
          transactionsInfo.map((c) => c['name'] as String).toSet();

      if (!customersCols.contains('is_active')) {
        await db.execute(
            "ALTER TABLE customers ADD COLUMN is_active INTEGER DEFAULT 1");
      }
      if (!customersCols.contains('max_balance')) {
        await db.execute("ALTER TABLE customers ADD COLUMN max_balance REAL");
      }
      if (!transactionsCols.contains('code')) {
        await db.execute("ALTER TABLE transactions ADD COLUMN code TEXT");
      }
      if (!transactionsCols.contains('accountant')) {
        await db.execute(
            "ALTER TABLE transactions ADD COLUMN accountant TEXT");
      }
      if (!transactionsCols.contains('source')) {
        await db.execute("ALTER TABLE transactions ADD COLUMN source TEXT");
      }
    } catch (e) {
      debugPrint('❌ [DB] Error: $e');
    }
  }

  void _notifyChanged() {
    try {
      onDataChanged?.call();
    } catch (_) {}
  }

  String _now() => DateTime.now().toIso8601String();

  /// Counts active records created by this device since its last successful sync.
  Future<Map<String, int>> getLocalCreatedCounts({
    required String deviceId,
    DateTime? after,
  }) async {
    final db = await database;
    final customerWhere = StringBuffer(
      "created_from_device = ? AND (is_deleted = 0 OR is_deleted IS NULL) "
      "AND (is_permanently_deleted = 0 OR is_permanently_deleted IS NULL)",
    );
    final transactionWhere = StringBuffer(
      "created_from_device = ? AND (is_deleted = 0 OR is_deleted IS NULL)",
    );
    final customerArgs = <Object?>[deviceId];
    final transactionArgs = <Object?>[deviceId];
    if (after != null) {
      final cutoff = after.toIso8601String();
      customerWhere.write(' AND created_at > ?');
      transactionWhere.write(' AND created_at > ?');
      customerArgs.add(cutoff);
      transactionArgs.add(cutoff);
    }
    final customers = await db.rawQuery(
      'SELECT COUNT(*) AS c FROM customers WHERE $customerWhere',
      customerArgs,
    );
    final transactions = await db.rawQuery(
      'SELECT COUNT(*) AS c FROM transactions WHERE $transactionWhere',
      transactionArgs,
    );
    return {
      'customers': (customers.first['c'] as int?) ?? 0,
      'transactions': (transactions.first['c'] as int?) ?? 0,
    };
  }

  String _generateCloudId() => _uuid.v4();

  Future<Map<String, dynamic>> _sanitizeForTable(
    String table,
    Map<String, dynamic> row,
  ) async {
    try {
      final db = await database;
      final info = await db.rawQuery('PRAGMA table_info($table)');
      if (info.isEmpty) return row;

      final validCols = info.map((c) => c['name'] as String).toSet();
      final filtered = <String, dynamic>{};
      final skipped = <String>[];

      for (final entry in row.entries) {
        if (validCols.contains(entry.key)) {
          filtered[entry.key] = entry.value;
        } else {
          skipped.add(entry.key);
        }
      }

      if (skipped.isNotEmpty) {
        debugPrint(
          '⚠️ [DB] Ignored unknown columns in "$table": ${skipped.join(", ")}',
        );
      }

      return filtered;
    } catch (e) {
      debugPrint('❌ [DB] _sanitizeForTable($table): $e');
      return row;
    }
  }

  // ═══════════════════════════════════════════════════════════
  // 🆕 التكرارات (pending_duplicates) — من المرحلة 1
  // ═══════════════════════════════════════════════════════════

  Future<int> insertPendingDuplicate(Map<String, dynamic> data) async {
    final db = await database;
    final now = _now();
    data['detected_at'] = data['detected_at'] ?? now;
    data['status'] = data['status'] ?? 'pending';
    data['similarity_score'] = data['similarity_score'] ?? 1.0;
    data['similarity_level'] = data['similarity_level'] ?? 'confirmed';

    final sanitized = await _sanitizeForTable('pending_duplicates', data);
    final id = await db.insert('pending_duplicates', sanitized);
    _notifyChanged();
    return id;
  }

  Future<List<Map<String, dynamic>>> getPendingDuplicatesRaw({
    String? status,
    String? type,
  }) async {
    final db = await database;
    final where = <String>[];
    final args = <dynamic>[];

    if (status != null) {
      where.add('status = ?');
      args.add(status);
    }
    if (type != null) {
      where.add('type = ?');
      args.add(type);
    }

    return db.query(
      'pending_duplicates',
      where: where.isEmpty ? null : where.join(' AND '),
      whereArgs: args.isEmpty ? null : args,
      orderBy: 'similarity_score DESC, detected_at DESC',
    );
  }

  Future<List<Map<String, dynamic>>> getUnresolvedDuplicatesRaw() async {
    final db = await database;
    return db.query(
      'pending_duplicates',
      where: "status IN ('pending', 'skipped')",
      orderBy: 'similarity_score DESC, detected_at DESC',
    );
  }

  Future<List<Map<String, dynamic>>> getResolvedDuplicatesRaw() async {
    final db = await database;
    return db.query(
      'pending_duplicates',
      where: "status = 'resolved'",
      orderBy: 'resolved_at DESC',
    );
  }

  Future<Map<String, dynamic>?> getDuplicateByIdRaw(int id) async {
    final db = await database;
    final r = await db.query('pending_duplicates',
        where: 'id = ?', whereArgs: [id], limit: 1);
    if (r.isEmpty) return null;
    return r.first;
  }

  Future<bool> duplicateExists({
    required String localCloudId,
    required String cloudCloudId,
    required String type,
  }) async {
    final db = await database;
    final r = await db.query(
      'pending_duplicates',
      where: 'local_cloud_id = ? AND cloud_cloud_id = ? AND type = ?',
      whereArgs: [localCloudId, cloudCloudId, type],
      limit: 1,
    );
    return r.isNotEmpty;
  }

  Future<int> updateDuplicateStatus(
    int id,
    String status, {
    String? resolution,
    String? resolvedBy,
  }) async {
    try {
      final db = await database;
      final now = _now();
      final data = <String, dynamic>{
        'status': status,
      };
      if (status == 'resolved') {
        data['resolved_at'] = now;
        data['resolved_by'] = resolvedBy;
        if (resolution != null) data['resolution'] = resolution;
      }
      final r = await db.update('pending_duplicates', data,
          where: 'id = ?', whereArgs: [id]);
      if (r > 0) _notifyChanged();
      return r;
    } catch (e) {
      debugPrint('❌ updateDuplicateStatus: $e');
      return 0;
    }
  }

  Future<int> markDuplicateResolved(
    int id,
    String resolution, {
    String? by,
  }) async {
    return updateDuplicateStatus(id, 'resolved',
        resolution: resolution, resolvedBy: by);
  }

  Future<int> markDuplicateSkipped(int id, {String? by}) async {
    return updateDuplicateStatus(id, 'skipped', resolvedBy: by);
  }

  Future<int> deleteDuplicate(int id) async {
    final db = await database;
    final r =
        await db.delete('pending_duplicates', where: 'id = ?', whereArgs: [id]);
    if (r > 0) _notifyChanged();
    return r;
  }

  Future<int> clearResolvedDuplicates() async {
    final db = await database;
    final r = await db
        .delete('pending_duplicates', where: "status = 'resolved'");
    if (r > 0) _notifyChanged();
    return r;
  }

  Future<int> clearAllDuplicates() async {
    final db = await database;
    final r = await db.delete('pending_duplicates');
    if (r > 0) _notifyChanged();
    return r;
  }

  Future<int> countPendingDuplicates() async {
    try {
      final db = await database;
      final r = await db.rawQuery(
          "SELECT COUNT(*) AS c FROM pending_duplicates WHERE status IN ('pending', 'skipped')");
      return (r.first['c'] as int?) ?? 0;
    } catch (_) {
      return 0;
    }
  }

  Future<Map<String, int>> getDuplicatesStats() async {
    try {
      final db = await database;
      final total = await db
          .rawQuery('SELECT COUNT(*) AS c FROM pending_duplicates');
      final pending = await db.rawQuery(
          "SELECT COUNT(*) AS c FROM pending_duplicates WHERE status = 'pending'");
      final skipped = await db.rawQuery(
          "SELECT COUNT(*) AS c FROM pending_duplicates WHERE status = 'skipped'");
      final resolved = await db.rawQuery(
          "SELECT COUNT(*) AS c FROM pending_duplicates WHERE status = 'resolved'");
      final customers = await db.rawQuery(
          "SELECT COUNT(*) AS c FROM pending_duplicates WHERE type = 'customer'");
      final transactions = await db.rawQuery(
          "SELECT COUNT(*) AS c FROM pending_duplicates WHERE type = 'transaction'");

      return {
        'total': (total.first['c'] as int?) ?? 0,
        'pending': (pending.first['c'] as int?) ?? 0,
        'skipped': (skipped.first['c'] as int?) ?? 0,
        'resolved': (resolved.first['c'] as int?) ?? 0,
        'customers': (customers.first['c'] as int?) ?? 0,
        'transactions': (transactions.first['c'] as int?) ?? 0,
      };
    } catch (e) {
      debugPrint('❌ getDuplicatesStats: $e');
      return {
        'total': 0,
        'pending': 0,
        'skipped': 0,
        'resolved': 0,
        'customers': 0,
        'transactions': 0,
      };
    }
  }

  // ═══════════════════════════════════════════════════════════
  // 🆕 إشعارات الصوت المعلّقة (pending_notifications)
  // ═══════════════════════════════════════════════════════════

  Future<int> insertPendingNotification(Map<String, dynamic> data) async {
    final db = await database;
    data['created_at'] = data['created_at'] ?? _now();
    data['status'] = data['status'] ?? 'pending';
    final id = await db.insert('pending_notifications', data);
    _notifyChanged();
    return id;
  }

  Future<Map<String, dynamic>?> getPendingNotification(int id) async {
    final db = await database;
    final r = await db.query('pending_notifications',
        where: 'id = ?', whereArgs: [id], limit: 1);
    if (r.isEmpty) return null;
    return r.first;
  }

  Future<List<Map<String, dynamic>>> getPendingNotifications({
    String? status,
    String? matchType,
    int? limit,
  }) async {
    final db = await database;
    final where = <String>[];
    final args = <dynamic>[];

    if (status != null) {
      where.add('status = ?');
      args.add(status);
    }
    if (matchType != null) {
      where.add('match_type = ?');
      args.add(matchType);
    }

    return db.query(
      'pending_notifications',
      where: where.isEmpty ? null : where.join(' AND '),
      whereArgs: args.isEmpty ? null : args,
      orderBy: 'created_at DESC',
      limit: limit,
    );
  }

  Future<List<Map<String, dynamic>>> getReplayableNotifications() async {
    final db = await database;
    final now = _now();
    return db.query(
      'pending_notifications',
      where: "status = 'pending' "
          "AND (expires_at IS NULL OR expires_at > ?)",
      whereArgs: [now],
      orderBy: 'created_at DESC',
    );
  }

  Future<List<Map<String, dynamic>>> getExpiredUnclear() async {
    final db = await database;
    final now = _now();
    return db.query(
      'pending_notifications',
      where: "status = 'pending' "
          "AND match_type IN ('unclear', 'no_account') "
          "AND expires_at IS NOT NULL "
          "AND expires_at <= ?",
      whereArgs: [now],
    );
  }

  Future<int> updatePendingNotificationStatus(
    int id,
    String status, {
    String? by,
  }) async {
    try {
      final db = await database;
      final r = await db.update(
        'pending_notifications',
        {'status': status},
        where: 'id = ?',
        whereArgs: [id],
      );
      if (r > 0) _notifyChanged();
      return r;
    } catch (e) {
      debugPrint('❌ updatePendingNotificationStatus: $e');
      return 0;
    }
  }

  Future<int> markNotificationSaved(int id, {String? by}) async {
    return updatePendingNotificationStatus(id, 'saved', by: by);
  }

  Future<int> markNotificationCancelled(int id, {String? by}) async {
    return updatePendingNotificationStatus(id, 'cancelled', by: by);
  }

  Future<int> markNotificationDismissed(int id, {String? by}) async {
    return updatePendingNotificationStatus(id, 'dismissed', by: by);
  }

  Future<int> markNotificationExpired(int id) async {
    return updatePendingNotificationStatus(id, 'expired');
  }

  Future<int> expireUnclearNotifications() async {
    try {
      final db = await database;
      final now = _now();
      final r = await db.update(
        'pending_notifications',
        {'status': 'expired'},
        where: "status = 'pending' "
            "AND match_type IN ('unclear', 'no_account') "
            "AND expires_at IS NOT NULL "
            "AND expires_at <= ?",
        whereArgs: [now],
      );
      if (r > 0) {
        _notifyChanged();
        debugPrint('⏰ [DB] Expired $r unclear notifications');
      }
      return r;
    } catch (e) {
      debugPrint('❌ expireUnclearNotifications: $e');
      return 0;
    }
  }

  Future<int> deletePendingNotification(int id) async {
    final db = await database;
    final r = await db.delete('pending_notifications',
        where: 'id = ?', whereArgs: [id]);
    if (r > 0) _notifyChanged();
    return r;
  }

  Future<int> deleteOldNotifications({int days = 7}) async {
    try {
      final db = await database;
      final cutoff =
          DateTime.now().subtract(Duration(days: days)).toIso8601String();
      final r = await db.delete(
        'pending_notifications',
        where: "status IN ('saved', 'cancelled', 'dismissed', 'expired') "
            "AND created_at < ?",
        whereArgs: [cutoff],
      );
      if (r > 0) {
        _notifyChanged();
        debugPrint('🧹 [DB] Deleted $r old notifications');
      }
      return r;
    } catch (e) {
      debugPrint('❌ deleteOldNotifications: $e');
      return 0;
    }
  }

  Future<List<Map<String, dynamic>>> getAllNotifications({
    int limit = 200,
    int offset = 0,
    String? status,
    String? matchType,
  }) async {
    final db = await database;
    final where = <String>[];
    final args = <dynamic>[];

    if (status != null) {
      where.add('status = ?');
      args.add(status);
    }
    if (matchType != null) {
      where.add('match_type = ?');
      args.add(matchType);
    }

    return db.query(
      'pending_notifications',
      where: where.isEmpty ? null : where.join(' AND '),
      whereArgs: args.isEmpty ? null : args,
      orderBy: 'created_at DESC',
      limit: limit,
      offset: offset,
    );
  }

  Future<Map<String, int>> getNotificationsStats() async {
    try {
      final db = await database;
      final total = await db
          .rawQuery('SELECT COUNT(*) AS c FROM pending_notifications');
      final pending = await db.rawQuery(
          "SELECT COUNT(*) AS c FROM pending_notifications WHERE status = 'pending'");
      final saved = await db.rawQuery(
          "SELECT COUNT(*) AS c FROM pending_notifications WHERE status = 'saved'");
      final cancelled = await db.rawQuery(
          "SELECT COUNT(*) AS c FROM pending_notifications WHERE status = 'cancelled'");
      final dismissed = await db.rawQuery(
          "SELECT COUNT(*) AS c FROM pending_notifications WHERE status = 'dismissed'");
      final expired = await db.rawQuery(
          "SELECT COUNT(*) AS c FROM pending_notifications WHERE status = 'expired'");

      return {
        'total': (total.first['c'] as int?) ?? 0,
        'pending': (pending.first['c'] as int?) ?? 0,
        'saved': (saved.first['c'] as int?) ?? 0,
        'cancelled': (cancelled.first['c'] as int?) ?? 0,
        'dismissed': (dismissed.first['c'] as int?) ?? 0,
        'expired': (expired.first['c'] as int?) ?? 0,
      };
    } catch (e) {
      return {
        'total': 0,
        'pending': 0,
        'saved': 0,
        'cancelled': 0,
        'dismissed': 0,
        'expired': 0,
      };
    }
  }

  Future<int> applyNotificationsRetention() async {
    try {
      final db = await database;
      int deleted = 0;

      final mode = SettingsService.getString(
        AppSettings.notificationsRetentionMode,
        defaultValue: 'days',
      );
      final keepPending = SettingsService.getBool(
        AppSettings.notificationsKeepPending,
        defaultValue: true,
      );
      final deleteAudio = SettingsService.getBool(
        AppSettings.notificationsDeleteAudio,
        defaultValue: true,
      );

      List<Map<String, dynamic>> toDelete = [];

      if (mode == 'days') {
        final days = SettingsService.getInt(
          AppSettings.notificationsRetentionDays,
          defaultValue: 30,
        );
        final cutoff = DateTime.now()
            .subtract(Duration(days: days))
            .toIso8601String();
        final where = keepPending
            ? "status IN ('saved', 'cancelled', 'dismissed', 'expired') AND created_at < ?"
            : "status != 'pending' AND created_at < ?";

        toDelete = await db.query(
          'pending_notifications',
          columns: ['id', 'audio_path'],
          where: where,
          whereArgs: [cutoff],
        );
      } else if (mode == 'count') {
        final maxCount = SettingsService.getInt(
          AppSettings.notificationsRetentionCount,
          defaultValue: 100,
        );

        final whereStatus = keepPending
            ? "status IN ('saved', 'cancelled', 'dismissed', 'expired')"
            : "status != 'pending'";

        toDelete = await db.rawQuery('''
          SELECT id, audio_path FROM pending_notifications
          WHERE $whereStatus
          ORDER BY created_at ASC
          LIMIT -1 OFFSET ?
        ''', [maxCount]);
      }

      if (toDelete.isEmpty) return 0;

      if (deleteAudio) {
        for (final row in toDelete) {
          final audioPath = row['audio_path'] as String?;
          if (audioPath != null && audioPath.isNotEmpty) {
            try {
              final f = File(audioPath);
              if (await f.exists()) await f.delete();
            } catch (e) {
              debugPrint('⚠️ [DB] Delete audio: $e');
            }
          }
        }
      }

      final ids = toDelete.map((r) => r['id']).whereType<int>().toList();
      if (ids.isEmpty) return 0;

      final placeholders = List.filled(ids.length, '?').join(',');
      deleted = await db.delete(
        'pending_notifications',
        where: 'id IN ($placeholders)',
        whereArgs: ids,
      );

      if (deleted > 0) {
        _notifyChanged();
        debugPrint(
            '🧹 [DB] Retention: deleted $deleted notifications (mode=$mode)');
      }

      return deleted;
    } catch (e) {
      debugPrint('❌ applyNotificationsRetention: $e');
      return 0;
    }
  }

  // ═══════════════════════════════════════════════════════════
  // شواهد القبور (Tombstones)
  // ═══════════════════════════════════════════════════════════

  Future<void> addTombstone({
    required String cloudId,
    required String type,
  }) async {
    try {
      final db = await database;
      await db.insert(
        'deleted_tombstones',
        {
          'cloud_id': cloudId,
          'type': type,
          'deleted_at': _now(),
        },
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
    } catch (e) {
      debugPrint('❌ addTombstone: $e');
    }
  }

  Future<bool> hasTombstone(String cloudId) async {
    try {
      final db = await database;
      final r = await db.query('deleted_tombstones',
          where: 'cloud_id = ?', whereArgs: [cloudId], limit: 1);
      return r.isNotEmpty;
    } catch (_) {
      return false;
    }
  }

  Future<List<Map<String, dynamic>>> allTombstonesRaw() async {
    final db = await database;
    return db.query('deleted_tombstones');
  }

  Future<int> clearOldTombstones({int days = 90}) async {
    try {
      final db = await database;
      final cutoff =
          DateTime.now().subtract(Duration(days: days)).toIso8601String();
      return db.delete('deleted_tombstones',
          where: 'deleted_at < ?', whereArgs: [cutoff]);
    } catch (_) {
      return 0;
    }
  }

  // ═══════════════════════════════════════════════════════════
  // الزبائن
  // ═══════════════════════════════════════════════════════════

  Future<int> insertCustomer(Customer c) async {
    final db = await database;
    final map = c.toMap();
    map['created_from_device'] ??= await DeviceService.getDeviceId();

    // 🆕 تطبيع الاسم
    if (map['name'] != null && (map['name'] as String).isNotEmpty) {
      map['name_normalized'] = normalizeArabicName(map['name'] as String);
    }

    if (map['cloud_id'] == null || (map['cloud_id'] as String).isEmpty) {
      map['cloud_id'] = _generateCloudId();
    }
    map['updated_at'] = map['updated_at'] ?? map['created_at'] ?? _now();

    final sanitized = await _sanitizeForTable('customers', map);
    final id = await db.insert('customers', sanitized);
    _notifyChanged();
    return id;
  }

  Future<int> insertCustomerRaw(Map<String, dynamic> data) async {
    final db = await database;
    if (data['cloud_id'] == null || (data['cloud_id'] as String).isEmpty) {
      data['cloud_id'] = _generateCloudId();
    }
    data['updated_at'] = data['updated_at'] ?? data['created_at'] ?? _now();

    // 🆕 تطبيع الاسم
    if (data['name'] != null && (data['name'] as String).isNotEmpty) {
      data['name_normalized'] =
          normalizeArabicName(data['name'] as String);
    }

    final sanitized = await _sanitizeForTable('customers', data);
    return db.insert('customers', sanitized);
  }

  Future<int> updateCustomer(Customer c, {String? by}) async {
    final db = await database;
    final data = c.toMap();
    data['updated_at'] = _now();
    if (by != null && by.isNotEmpty) data['updated_by'] = by;

    // 🆕 تطبيع الاسم
    if (data['name'] != null && (data['name'] as String).isNotEmpty) {
      data['name_normalized'] =
          normalizeArabicName(data['name'] as String);
    }

    final sanitized = await _sanitizeForTable('customers', data);
    final r = await db.update('customers', sanitized,
        where: 'id = ?', whereArgs: [c.id]);
    _notifyChanged();
    return r;
  }

  Future<int> updateCustomerFields(
      int id, Map<String, dynamic> fields, {String? by}) async {
    if (fields.isEmpty) return 0;
    try {
      final db = await database;
      final data = Map<String, dynamic>.from(fields);
      data['updated_at'] = _now();
      if (by != null && by.isNotEmpty) {
        data['updated_by'] = by;
      }

      // 🆕 تطبيع الاسم إذا تغيّر
      if (data.containsKey('name') && data['name'] is String) {
        final name = data['name'] as String;
        data['name_normalized'] =
            name.isEmpty ? null : normalizeArabicName(name);
      }

      final sanitized = await _sanitizeForTable('customers', data);
      final r = await db.update('customers', sanitized,
          where: 'id = ?', whereArgs: [id]);
      _notifyChanged();
      return r;
    } catch (e) {
      debugPrint('❌ updateCustomerFields error: $e');
      return 0;
    }
  }

  Future<int> softDeleteCustomer(int id, {String? by}) async {
    try {
      final db = await database;
      final now = _now();

      final r = await db.update(
        'customers',
        {
          'is_deleted': 1,
          'deleted_at': now,
          'deleted_by': by,
          'updated_at': now,
          if (by != null && by.isNotEmpty) 'updated_by': by,
        },
        where: 'id = ?',
        whereArgs: [id],
      );

      await db.update(
        'transactions',
        {
          'is_deleted': 1,
          'deleted_at': now,
          'deleted_by': by,
          'updated_at': now,
          if (by != null && by.isNotEmpty) 'updated_by': by,
        },
        where: 'customer_id = ?',
        whereArgs: [id],
      );

      _notifyChanged();
      return r;
    } catch (e) {
      debugPrint('❌ softDeleteCustomer: $e');
      return 0;
    }
  }

  Future<int> restoreCustomer(int id, {String? by}) async {
    try {
      final db = await database;
      final now = _now();

      final r = await db.update(
        'customers',
        {
          'is_deleted': 0,
          'is_permanently_deleted': 0,
          'deleted_at': null,
          'deleted_by': null,
          'updated_at': now,
          if (by != null && by.isNotEmpty) 'updated_by': by,
        },
        where: 'id = ?',
        whereArgs: [id],
      );

      await db.update(
        'transactions',
        {
          'is_deleted': 0,
          'deleted_at': null,
          'deleted_by': null,
          'updated_at': now,
          if (by != null && by.isNotEmpty) 'updated_by': by,
        },
        where: 'customer_id = ?',
        whereArgs: [id],
      );

      _notifyChanged();
      return r;
    } catch (e) {
      debugPrint('❌ restoreCustomer: $e');
      return 0;
    }
  }

  Future<void> restoreCustomerWithCloudFields({
    required int localId,
    required Map<String, dynamic> cloudRow,
    String? by,
  }) async {
    final db = await database;
    final now = _now();

    final data = <String, dynamic>{
      'is_deleted': 0,
      'is_permanently_deleted': 0,
      'deleted_at': null,
      'deleted_by': null,
      'updated_at': now,
      if (by != null && by.isNotEmpty) 'updated_by': by,
    };

    const fields = [
      'name',
      'phone',
      'account_type',
      'note',
      'photo_path',
      'category',
      'max_balance',
      'is_active',
    ];

    for (final f in fields) {
      if (cloudRow.containsKey(f)) {
        data[f] = cloudRow[f];
      }
    }

    // 🆕 تطبيع الاسم إذا تغيّر
    if (data.containsKey('name') && data['name'] is String) {
      final name = data['name'] as String;
      data['name_normalized'] =
          name.isEmpty ? null : normalizeArabicName(name);
    }

    final sanitized = await _sanitizeForTable('customers', data);
    await db.update('customers', sanitized,
        where: 'id = ?', whereArgs: [localId]);

    await db.update(
      'transactions',
      {
        'is_deleted': 0,
        'deleted_at': null,
        'deleted_by': null,
        'updated_at': now,
        if (by != null && by.isNotEmpty) 'updated_by': by,
      },
      where: 'customer_id = ?',
      whereArgs: [localId],
    );

    _notifyChanged();
  }

  Future<int> hardDeleteCustomer(int id) async {
    try {
      final db = await database;
      final rows = await db.query('customers',
          where: 'id = ?', whereArgs: [id], limit: 1);
      String? cloudId;
      if (rows.isNotEmpty) {
        cloudId = rows.first['cloud_id'] as String?;
      }

      final now = _now();

      final r = await db.update(
        'customers',
        {
          'is_permanently_deleted': 1,
          'is_deleted': 1,
          'deleted_at': now,
          'updated_at': now,
        },
        where: 'id = ?',
        whereArgs: [id],
      );

      await db.update(
        'transactions',
        {
          'is_deleted': 1,
          'deleted_at': now,
          'updated_at': now,
        },
        where: 'customer_id = ?',
        whereArgs: [id],
      );

      if (cloudId != null && cloudId.isNotEmpty) {
        await addTombstone(cloudId: cloudId, type: 'customer');
      }

      _notifyChanged();
      return r;
    } catch (e) {
      debugPrint('❌ hardDeleteCustomer: $e');
      return 0;
    }
  }

  Future<int> deleteCustomer(int id, {String? by}) async {
    return softDeleteCustomer(id, by: by);
  }

  Future<List<Customer>> allCustomers() async {
    final db = await database;
    final r = await db.query(
      'customers',
      where: '(is_deleted = 0 OR is_deleted IS NULL) '
          'AND (is_permanently_deleted = 0 OR is_permanently_deleted IS NULL)',
      orderBy: 'name ASC',
    );
    return r.map((e) => Customer.fromMap(e)).toList();
  }

  Future<List<Customer>> activeCustomers() async {
    final db = await database;
    try {
      final r = await db.query(
        'customers',
        where: '(is_active = 1 OR is_active IS NULL) '
            'AND (is_deleted = 0 OR is_deleted IS NULL) '
            'AND (is_permanently_deleted = 0 OR is_permanently_deleted IS NULL)',
        orderBy: 'name ASC',
      );
      return r.map((e) => Customer.fromMap(e)).toList();
    } catch (e) {
      return allCustomers();
    }
  }

  Future<List<Customer>> inactiveCustomers() async {
    final db = await database;
    try {
      final r = await db.query(
        'customers',
        where: 'is_active = 0 '
            'AND (is_deleted = 0 OR is_deleted IS NULL) '
            'AND (is_permanently_deleted = 0 OR is_permanently_deleted IS NULL)',
        orderBy: 'name ASC',
      );
      return r.map((e) => Customer.fromMap(e)).toList();
    } catch (e) {
      return [];
    }
  }

  Future<List<Customer>> allCustomersWithDeleted() async {
    final db = await database;
    final r = await db.query('customers', orderBy: 'name ASC');
    return r.map((e) => Customer.fromMap(e)).toList();
  }

  Future<List<Customer>> getDeletedCustomers() async {
    final db = await database;
    final r = await db.query(
      'customers',
      where: 'is_deleted = 1 '
          'AND (is_permanently_deleted = 0 OR is_permanently_deleted IS NULL)',
      orderBy: 'deleted_at DESC',
    );
    return r.map((e) => Customer.fromMap(e)).toList();
  }

  Future<Customer?> getCustomer(int id) async {
    final db = await database;
    final r = await db.query('customers',
        where: 'id = ?', whereArgs: [id], limit: 1);
    if (r.isEmpty) return null;
    return Customer.fromMap(r.first);
  }

  // 🆕 البحث الدقيق بالتطبيع العربي
  Future<Customer?> findExactCustomer(String name) async {
    final db = await database;
    final normalized = normalizeArabicName(name);

    // 1. محاولة البحث العمودي (normalized = normalized)
    final r = await db.query(
      'customers',
      where: 'name_normalized = ? '
          'AND (is_deleted = 0 OR is_deleted IS NULL) '
          'AND (is_permanently_deleted = 0 OR is_permanently_deleted IS NULL)',
      whereArgs: [normalized],
      limit: 1,
    );
    if (r.isNotEmpty) return Customer.fromMap(r.first);

    // 2. fallback: البحث بالنص الأصلي (للصفوف القديمة قبل v16)
    final r2 = await db.query(
      'customers',
      where: 'name = ? '
          'AND (is_deleted = 0 OR is_deleted IS NULL) '
          'AND (is_permanently_deleted = 0 OR is_permanently_deleted IS NULL)',
      whereArgs: [name],
      limit: 1,
    );
    if (r2.isNotEmpty) return Customer.fromMap(r2.first);

    return null;
  }

  // 🆕 البحث عن كل الحسابات المتطابقة بالاسم (للتعامل مع التكرار)
  Future<List<Customer>> findAllByExactName(String name) async {
    final db = await database;
    final normalized = normalizeArabicName(name);

    // 1. البحث العمودي (يجد كل المطابقات)
    final r = await db.query(
      'customers',
      where: 'name_normalized = ? '
          'AND (is_deleted = 0 OR is_deleted IS NULL) '
          'AND (is_permanently_deleted = 0 OR is_permanently_deleted IS NULL)',
      whereArgs: [normalized],
      orderBy: 'name ASC',
    );

    if (r.isNotEmpty) {
      return r.map((e) => Customer.fromMap(e)).toList();
    }

    // 2. fallback: البحث بالنص الأصلي
    final r2 = await db.query(
      'customers',
      where: 'name = ? '
          'AND (is_deleted = 0 OR is_deleted IS NULL) '
          'AND (is_permanently_deleted = 0 OR is_permanently_deleted IS NULL)',
      whereArgs: [name],
      orderBy: 'name ASC',
    );
    return r2.map((e) => Customer.fromMap(e)).toList();
  }

  // 🆕 البحث الجزئي بالتطبيع العربي
  Future<List<Customer>> findCustomersContaining(String name) async {
    final db = await database;
    final normalized = normalizeArabicName(name);

    // 1. البحث العمودي (normalized LIKE %normalized%)
    final r = await db.query(
      'customers',
      where: 'name_normalized LIKE ? '
          'AND (is_deleted = 0 OR is_deleted IS NULL) '
          'AND (is_permanently_deleted = 0 OR is_permanently_deleted IS NULL)',
      whereArgs: ['%$normalized%'],
      orderBy: 'name ASC',
    );

    if (r.isNotEmpty) {
      return r.map((e) => Customer.fromMap(e)).toList();
    }

    // 2. fallback: البحث بالنص الأصلي
    final r2 = await db.query(
      'customers',
      where: 'name LIKE ? '
          'AND (is_deleted = 0 OR is_deleted IS NULL) '
          'AND (is_permanently_deleted = 0 OR is_permanently_deleted IS NULL)',
      whereArgs: ['%$name%'],
      orderBy: 'name ASC',
    );
    return r2.map((e) => Customer.fromMap(e)).toList();
  }

  // 🆕 البحث بالاسم + التاريخ (للاستعادة من النسخ)
  Future<int?> findCustomerIdByNameAndDate(
      String name, String createdAt) async {
    final db = await database;
    final normalized = normalizeArabicName(name);

    // 1. البحث العمودي
    final r = await db.query('customers',
        where: 'name_normalized = ? AND created_at = ?',
        whereArgs: [normalized, createdAt],
        limit: 1);
    if (r.isNotEmpty) return r.first['id'] as int?;

    // 2. fallback
    final r2 = await db.query('customers',
        where: 'name = ? AND created_at = ?',
        whereArgs: [name, createdAt],
        limit: 1);
    if (r2.isNotEmpty) return r2.first['id'] as int?;

    return null;
  }

  Future<int> setCustomerActive(int id, bool active, {String? by}) async {
    final db = await database;
    try {
      final now = _now();
      final r = await db.update(
        'customers',
        {
          'is_active': active ? 1 : 0,
          'updated_at': now,
          if (by != null && by.isNotEmpty) 'updated_by': by,
        },
        where: 'id = ?',
        whereArgs: [id],
      );
      _notifyChanged();
      return r;
    } catch (e) {
      try {
        await db.execute(
            "ALTER TABLE customers ADD COLUMN is_active INTEGER DEFAULT 1");
        final r = await db.update(
          'customers',
          {'is_active': active ? 1 : 0},
          where: 'id = ?',
          whereArgs: [id],
        );
        _notifyChanged();
        return r;
      } catch (e2) {
        return 0;
      }
    }
  }

  // ═══════════════════════════════════════════════════════════
  // المعاملات
  // ═══════════════════════════════════════════════════════════

  Future<int> insertTransaction(Transaction t) async {
    final db = await database;
    final map = t.toMap();
    map['created_from_device'] ??= await DeviceService.getDeviceId();

    if (map['cloud_id'] == null || (map['cloud_id'] as String).isEmpty) {
      map['cloud_id'] = _generateCloudId();
    }
    map['updated_at'] = map['updated_at'] ?? map['created_at'] ?? _now();

    final id = await db.insert('transactions', map);

    if (t.code != null && t.code!.isNotEmpty) {
      try {
        await db.insert('used_codes', {
          'code': t.code,
          'type': t.type,
          'created_at': t.createdAt,
        });
      } catch (_) {}
    }
    _notifyChanged();
    return id;
  }

  Future<int> insertTransactionRaw(Map<String, dynamic> data) async {
    final db = await database;

    if (data['cloud_id'] == null ||
        (data['cloud_id'] as String?)?.isEmpty == true) {
      data['cloud_id'] = _generateCloudId();
    }
    data['updated_at'] = data['updated_at'] ?? data['created_at'] ?? _now();

    final sanitized = await _sanitizeForTable('transactions', data);
    final id = await db.insert('transactions', sanitized);

    final code = data['code'] as String?;
    if (code != null && code.isNotEmpty) {
      try {
        await db.insert('used_codes', {
          'code': code,
          'type': data['type'] ?? 'debt',
          'created_at': data['created_at'] ?? _now(),
        });
      } catch (_) {}
    }
    return id;
  }

  Future<int> updateTransaction(Transaction t, {String? by}) async {
    final db = await database;
    final now = _now();

    final data = t.toMap();
    data['updated_at'] = now;
    if (by != null && by.isNotEmpty) {
      data['updated_by'] = by;
      data['last_modified_by'] = by;
    }

    final r = await db.update('transactions', data,
        where: 'id = ?', whereArgs: [t.id]);
    _notifyChanged();
    return r;
  }

  Future<int> updateTransactionFields(
      int id, Map<String, dynamic> fields, {String? by}) async {
    if (fields.isEmpty) return 0;
    try {
      final db = await database;
      final now = _now();
      final data = Map<String, dynamic>.from(fields);
      data['updated_at'] = now;
      if (by != null && by.isNotEmpty) {
        data['updated_by'] = by;
        data['last_modified_by'] = by;
      }

      final sanitized = await _sanitizeForTable('transactions', data);
      final r = await db.update('transactions', sanitized,
          where: 'id = ?', whereArgs: [id]);
      _notifyChanged();
      return r;
    } catch (e) {
      debugPrint('❌ updateTransactionFields error: $e');
      return 0;
    }
  }

  Future<int> softDeleteTransaction(int id, {String? by}) async {
    try {
      final db = await database;
      final now = _now();
      final rows = await db.query(
        'transactions',
        columns: ['cloud_id'],
        where: 'id = ?',
        whereArgs: [id],
        limit: 1,
      );
      final cloudId = rows.isEmpty ? null : rows.first['cloud_id'] as String?;
      final r = await db.update(
        'transactions',
        {
          'is_deleted': 1,
          'deleted_at': now,
          'deleted_by': by,
          'updated_at': now,
          if (by != null && by.isNotEmpty) 'updated_by': by,
        },
        where: 'id = ?',
        whereArgs: [id],
      );
      if (cloudId != null) {
        // لا نعدّل التوزيعات المحذوفة سابقاً بسبب إعادة التوزيع؛
        // نضع علامة الحذف على التوزيعات النشطة فقط.
        await db.update(
          'payment_allocations',
          {'is_deleted': 1, 'updated_at': now},
          where: 'payment_cloud_id = ? AND is_deleted = 0',
          whereArgs: [cloudId],
        );
      }
      _notifyChanged();
      return r;
    } catch (e) {
      debugPrint('❌ softDeleteTransaction: $e');
      return 0;
    }
  }

  Future<int> restoreTransaction(int id, {String? by}) async {
    try {
      final db = await database;
      final now = _now();
      final r = await db.transaction((txn) async {
        final rows = await txn.query(
          'transactions',
          where: 'id = ?',
          whereArgs: [id],
          limit: 1,
        );
        if (rows.isEmpty) return 0;
        final selected = rows.first;
        if (selected['source'] == 'cashbox_settlement') {
          final selectedCloudId = selected['cloud_id'] as String?;
          final debtCloudId = selected['type'] == 'debt'
              ? selectedCloudId
              : selected['original_transaction_cloud_id'] as String?;
          if (debtCloudId == null || debtCloudId.isEmpty) {
            throw StateError('تعذر تحديد طرفي التسوية للاستعادة');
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
            throw StateError('بيانات التسوية غير مكتملة؛ لم تتم الاستعادة');
          }
          final paymentCloudId = paymentRows.first['cloud_id'] as String?;
          final paymentDeletedAt = paymentRows.first['deleted_at'] as String?;
          final restored = await txn.update(
            'transactions',
            {
              'is_deleted': 0,
              'deleted_at': null,
              'deleted_by': null,
              'updated_at': now,
              if (by != null && by.isNotEmpty) 'updated_by': by,
            },
            where: 'cloud_id IN (?, ?)',
            whereArgs: [debtCloudId, paymentCloudId],
          );
          if (paymentCloudId != null && paymentDeletedAt != null) {
            await txn.update(
              'payment_allocations',
              {'is_deleted': 0, 'updated_at': now},
              where: 'payment_cloud_id = ? AND is_deleted = 1 AND updated_at = ?',
              whereArgs: [paymentCloudId, paymentDeletedAt],
            );
          }
          return restored;
        }

        final cloudId = selected['cloud_id'] as String?;
        final deletedAt = selected['deleted_at'] as String?;
        final restored = await txn.update(
          'transactions',
          {
            'is_deleted': 0,
            'deleted_at': null,
            'deleted_by': null,
            'updated_at': now,
            if (by != null && by.isNotEmpty) 'updated_by': by,
          },
          where: 'id = ?',
          whereArgs: [id],
        );
        if (cloudId != null && deletedAt != null) {
          // استعد فقط التوزيعات التي حُذفت مع هذه العملية تحديداً.
          await txn.update(
            'payment_allocations',
            {'is_deleted': 0, 'updated_at': now},
            where: 'payment_cloud_id = ? AND is_deleted = 1 AND updated_at = ?',
            whereArgs: [cloudId, deletedAt],
          );
        }
        return restored;
      });
      _notifyChanged();
      return r;
    } catch (e) {
      debugPrint('❌ restoreTransaction: $e');
      return 0;
    }
  }

  Future<void> restoreTransactionWithCloudFields({
    required int localId,
    required Map<String, dynamic> cloudRow,
    String? by,
  }) async {
    final db = await database;
    final now = _now();

    await db.transaction((txn) async {
      // Capture the local deletion timestamp before clearing it. Only the
      // allocations tombstoned by this exact deletion may be reactivated.
      final localRows = await txn.query(
        'transactions',
        columns: ['cloud_id', 'deleted_at'],
        where: 'id = ?',
        whereArgs: [localId],
        limit: 1,
      );
      final localDeletedAt = localRows.isEmpty
          ? null
          : localRows.first['deleted_at'] as String?;
      final localCloudId = localRows.isEmpty
          ? null
          : localRows.first['cloud_id'] as String?;

      final data = <String, dynamic>{
        'is_deleted': 0,
        'deleted_at': null,
        'deleted_by': null,
        'updated_at': now,
        if (by != null && by.isNotEmpty) 'updated_by': by,
      };

      const fields = [
        'amount',
        'items',
        'type',
        'currency',
        'cashbox_id',
        'original_transaction_cloud_id',
      ];

      for (final f in fields) {
        if (cloudRow.containsKey(f)) {
          data[f] = cloudRow[f];
        }
      }

      final sanitized = await _sanitizeForTable('transactions', data);
      await txn.update(
        'transactions',
        sanitized,
        where: 'id = ?',
        whereArgs: [localId],
      );

      final cloudId = cloudRow['cloud_id'] as String? ?? localCloudId;
      if (cloudId != null &&
          cloudId.isNotEmpty &&
          localDeletedAt != null &&
          localDeletedAt.isNotEmpty) {
        await txn.update(
          'payment_allocations',
          {'is_deleted': 0, 'updated_at': now},
          where: 'payment_cloud_id = ? AND is_deleted = 1 AND updated_at = ?',
          whereArgs: [cloudId, localDeletedAt],
        );
      }
    });

    _notifyChanged();
  }

  Future<int> hardDeleteTransaction(int id) async {
    try {
      final db = await database;
      final rows = await db.query(
        'transactions',
        where: 'id = ?',
        whereArgs: [id],
        limit: 1,
      );
      if (rows.isEmpty) return 0;
      final selected = rows.first;
      final now = _now();

      // التسوية وحدة واحدة: الحذف النهائي يزيل طرفيها وتوزيعها معاً.
      final deleted = await db.transaction((txn) async {
        if (selected['source'] == 'cashbox_settlement') {
          final selectedCloudId = selected['cloud_id'] as String?;
          final debtCloudId = selected['type'] == 'debt'
              ? selectedCloudId
              : selected['original_transaction_cloud_id'] as String?;
          if (debtCloudId == null || debtCloudId.isEmpty) {
            throw StateError('تعذر تحديد طرفي التسوية للحذف النهائي');
          }
          final debtRows = await txn.query(
            'transactions',
            columns: ['cloud_id'],
            where: "cloud_id = ? AND source = 'cashbox_settlement' AND type = 'debt'",
            whereArgs: [debtCloudId],
            limit: 1,
          );
          final paymentRows = await txn.query(
            'transactions',
            columns: ['cloud_id'],
            where: "original_transaction_cloud_id = ? AND source = 'cashbox_settlement' AND type = 'payment'",
            whereArgs: [debtCloudId],
            limit: 1,
          );
          if (debtRows.isEmpty || paymentRows.isEmpty) {
            throw StateError('بيانات التسوية غير مكتملة؛ لم يتم الحذف');
          }
          final paymentCloudId = paymentRows.first['cloud_id'] as String?;
          final cloudIds = [debtCloudId, paymentCloudId!];
          for (final cloudId in cloudIds) {
            await txn.insert(
              'deleted_tombstones',
              {'cloud_id': cloudId, 'type': 'transaction', 'deleted_at': now},
              conflictAlgorithm: ConflictAlgorithm.replace,
            );
          }
          await txn.delete(
            'payment_allocations',
            where: 'payment_cloud_id = ?',
            whereArgs: [paymentCloudId],
          );
          return txn.delete(
            'transactions',
            where: 'cloud_id IN (?, ?)',
            whereArgs: cloudIds,
          );
        }

        final cloudId = selected['cloud_id'] as String?;
        if (cloudId != null && cloudId.isNotEmpty) {
          await txn.insert(
            'deleted_tombstones',
            {'cloud_id': cloudId, 'type': 'transaction', 'deleted_at': now},
            conflictAlgorithm: ConflictAlgorithm.replace,
          );
          await txn.delete(
            'payment_allocations',
            where: 'payment_cloud_id = ?',
            whereArgs: [cloudId],
          );
        }
        return txn.delete('transactions', where: 'id = ?', whereArgs: [id]);
      });

      if (deleted > 0) _notifyChanged();
      return deleted;
    } catch (e) {
      debugPrint('❌ hardDeleteTransaction: $e');
      return 0;
    }
  }

  Future<int> deleteTransaction(int id, {String? by}) async {
    return softDeleteTransaction(id, by: by);
  }

  Future<Transaction?> getTransaction(int id) async {
    final db = await database;
    final r = await db.query('transactions',
        where: 'id = ?', whereArgs: [id], limit: 1);
    if (r.isEmpty) return null;
    return Transaction.fromMap(r.first);
  }

  Future<List<Transaction>> customerTransactions(int customerId) async {
    final db = await database;
    final r = await db.query('transactions',
        where: 'customer_id = ? AND (is_deleted = 0 OR is_deleted IS NULL)',
        whereArgs: [customerId],
        orderBy: 'created_at DESC');
    return r.map((e) => Transaction.fromMap(e)).toList();
  }

  Future<List<Transaction>> allTransactionsWithDeleted() async {
    final db = await database;
    final r = await db.query('transactions', orderBy: 'created_at DESC');
    return r.map((e) => Transaction.fromMap(e)).toList();
  }

  Future<List<Transaction>> getDeletedTransactions() async {
    final db = await database;
    final r = await db.query(
      'transactions',
      where: 'is_deleted = 1',
      orderBy: 'deleted_at DESC',
    );
    return r.map((e) => Transaction.fromMap(e)).toList();
  }

  Future<double> customerBalance(int customerId) async {
    final db = await database;
    final r = await db.rawQuery('''
      SELECT
        COALESCE(SUM(CASE WHEN type='debt' THEN amount ELSE 0 END),0) AS d,
        COALESCE(SUM(CASE WHEN type='payment' THEN amount ELSE 0 END),0) AS p
      FROM transactions
      WHERE customer_id = ?
        AND (is_deleted = 0 OR is_deleted IS NULL)
    ''', [customerId]);
    final row = r.first;
    return (row['d'] as num).toDouble() - (row['p'] as num).toDouble();
  }

  Future<double> totalDebts() async {
    final db = await database;
    final r = await db.rawQuery('''
      SELECT
        COALESCE(SUM(CASE WHEN t.type='debt' THEN t.amount ELSE 0 END),0) AS d,
        COALESCE(SUM(CASE WHEN t.type='payment' THEN t.amount ELSE 0 END),0) AS p
      FROM transactions t
      LEFT JOIN customers c ON t.customer_id = c.id
      WHERE (t.is_deleted = 0 OR t.is_deleted IS NULL)
        AND (c.is_deleted = 0 OR c.is_deleted IS NULL)
        AND (c.is_permanently_deleted = 0 OR c.is_permanently_deleted IS NULL)
    ''');
    final row = r.first;
    return (row['d'] as num).toDouble() - (row['p'] as num).toDouble();
  }

  Future<bool> transactionExistsRecent({
    required int customerId,
    required double amount,
    required String type,
    Duration window = const Duration(seconds: 30),
  }) async {
    final db = await database;
    final since = DateTime.now().subtract(window).toIso8601String();
    final r = await db.query(
      'transactions',
      where:
          'customer_id = ? AND amount = ? AND type = ? AND created_at > ? AND (is_deleted = 0 OR is_deleted IS NULL)',
      whereArgs: [customerId, amount, type, since],
      limit: 1,
    );
    return r.isNotEmpty;
  }

  Future<bool> transactionExists({
    required int customerId,
    required double amount,
    required String type,
    required String createdAt,
  }) async {
    final db = await database;
    final r = await db.query('transactions',
        where: 'customer_id = ? AND amount = ? AND type = ? AND created_at = ?',
        whereArgs: [customerId, amount, type, createdAt],
        limit: 1);
    return r.isNotEmpty;
  }

  Future<int> countCustomerTransactions(int customerId) async {
    final db = await database;
    final r = await db.rawQuery('''
      SELECT COUNT(*) AS c FROM transactions
      WHERE customer_id = ? AND (is_deleted = 0 OR is_deleted IS NULL)
    ''', [customerId]);
    return (r.first['c'] as int?) ?? 0;
  }

  Future<Map<String, int>> cleanupDeleted({
    int days = 30,
    bool deleteCustomers = true,
    bool deleteTransactions = true,
  }) async {
    int customersDeleted = 0;
    int transactionsDeleted = 0;

    try {
      final db = await database;
      final cutoff =
          DateTime.now().subtract(Duration(days: days)).toIso8601String();

      if (deleteTransactions) {
        transactionsDeleted = await db.delete(
          'transactions',
          where: 'is_deleted = 1 AND deleted_at < ?',
          whereArgs: [cutoff],
        );
      }

      if (deleteCustomers) {
        customersDeleted = await db.delete(
          'customers',
          where: 'is_deleted = 1 AND deleted_at < ? '
              'AND (is_permanently_deleted = 0 OR is_permanently_deleted IS NULL)',
          whereArgs: [cutoff],
        );
      }

      if (customersDeleted > 0 || transactionsDeleted > 0) {
        _notifyChanged();
        debugPrint(
            '✅ [DB] Cleanup: $customersDeleted customers, $transactionsDeleted transactions');
      }
    } catch (e) {
      debugPrint('❌ cleanupDeleted: $e');
    }

    return {
      'customers': customersDeleted,
      'transactions': transactionsDeleted,
    };
  }

  Future<Map<String, int>> getDeletedCount() async {
    try {
      final db = await database;
      final c = await db.rawQuery(
          'SELECT COUNT(*) AS c FROM customers '
          'WHERE is_deleted = 1 '
          'AND (is_permanently_deleted = 0 OR is_permanently_deleted IS NULL)');
      final t = await db.rawQuery(
          'SELECT COUNT(*) AS c FROM transactions WHERE is_deleted = 1');
      return {
        'customers': (c.first['c'] as int?) ?? 0,
        'transactions': (t.first['c'] as int?) ?? 0,
      };
    } catch (e) {
      return {'customers': 0, 'transactions': 0};
    }
  }

  Future<bool> codeExists(String code) async {
    final db = await database;
    final r = await db.query('used_codes',
        where: 'code = ?', whereArgs: [code], limit: 1);
    return r.isNotEmpty;
  }

  Future<void> addUsedCode({
    required String code,
    required String type,
  }) async {
    final db = await database;
    try {
      await db.insert('used_codes', {
        'code': code,
        'type': type,
        'created_at': _now(),
      });
    } catch (_) {}
  }

  Future<int> getMaxCodeSequence(String prefix) async {
    try {
      final db = await database;
      final prefixWithDash = '$prefix-';
      final r = await db.rawQuery('''
        SELECT MAX(
          CAST(
            SUBSTR(code, ?) AS INTEGER
          )
        ) AS max_seq
        FROM used_codes
        WHERE code LIKE ?
      ''', [prefixWithDash.length + 1, '$prefixWithDash%']);

      if (r.isEmpty) return 0;
      final v = r.first['max_seq'];
      if (v == null) return 0;
      if (v is int) return v;
      if (v is num) return v.toInt();
      return int.tryParse(v.toString()) ?? 0;
    } catch (e) {
      debugPrint('❌ getMaxCodeSequence error: $e');
      return 0;
    }
  }

  Future<int> updateCodesPrefix({
    required String oldPrefix,
    required String newPrefix,
  }) async {
    if (oldPrefix.isEmpty || newPrefix.isEmpty) return 0;
    if (oldPrefix == newPrefix) return 0;

    final db = await database;
    int updatedCount = 0;

    try {
      final transactions = await db.query(
        'transactions',
        where: 'code LIKE ?',
        whereArgs: ['$oldPrefix-%'],
      );

      for (final row in transactions) {
        final oldCode = row['code'] as String?;
        if (oldCode == null || oldCode.isEmpty) continue;

        final newCode = newPrefix + oldCode.substring(oldPrefix.length);

        final exists = await db.query(
          'transactions',
          where: 'code = ? AND id != ?',
          whereArgs: [newCode, row['id']],
          limit: 1,
        );
        if (exists.isNotEmpty) continue;

        await db.update(
          'transactions',
          {'code': newCode},
          where: 'id = ?',
          whereArgs: [row['id']],
        );
        updatedCount++;

        try {
          await db.delete('used_codes',
              where: 'code = ?', whereArgs: [oldCode]);
          await db.insert('used_codes', {
            'code': newCode,
            'type': row['type'] ?? 'debt',
            'created_at': row['created_at'] ?? _now(),
          });
        } catch (_) {}
      }
    } catch (e) {
      debugPrint('❌ updateCodesPrefix error: $e');
    }

    _notifyChanged();
    return updatedCount;
  }

  Future<Map<String, int>> getCodesStats() async {
    final db = await database;
    final all = await db.query('used_codes', columns: ['type']);
    final stats = <String, int>{'debt': 0, 'payment': 0, 'return': 0};
    for (final row in all) {
      final t = row['type'] as String? ?? 'debt';
      stats[t] = (stats[t] ?? 0) + 1;
    }
    return stats;
  }

  Future<List<String>> getAllAccountants() async {
    final db = await database;
    try {
      final r = await db.rawQuery('''
        SELECT DISTINCT accountant
        FROM transactions
        WHERE accountant IS NOT NULL AND accountant != ''
        ORDER BY accountant ASC
      ''');
      return r
          .map((row) => row['accountant'] as String?)
          .where((s) => s != null && s.isNotEmpty)
          .cast<String>()
          .toList();
    } catch (e) {
      return [];
    }
  }

  Future<int> insertLog(Map<String, dynamic> data) async {
    final db = await database;
    return db.insert('log_events', data);
  }

  Future<int> insertLogEventRaw(Map<String, dynamic> data) async {
    final db = await database;
    final sanitized = await _sanitizeForTable('log_events', data);
    return db.insert('log_events', sanitized);
  }

  /// Reads only the columns used by sync duplicate detection.
  /// This replaces one SELECT per cloud event with one bounded projection.
  Future<List<Map<String, dynamic>>> getLogEventSyncKeys() async {
    final db = await database;
    return db.query(
      'log_events',
      columns: ['action', 'created_at', 'accountant'],
    );
  }

  /// Inserts imported sync events in one SQLite batch after applying the
  /// same table-column sanitization used by insertLogEventRaw.
  Future<int> insertLogEventsRawBatch(
    List<Map<String, dynamic>> rows,
  ) async {
    if (rows.isEmpty) return 0;

    final db = await database;
    final info = await db.rawQuery('PRAGMA table_info(log_events)');
    final validCols = info.map((c) => c['name'] as String).toSet();
    final batch = db.batch();

    for (final row in rows) {
      final sanitized = <String, dynamic>{};
      for (final entry in row.entries) {
        final isValid = info.isEmpty || validCols.contains(entry.key);
        if (entry.key != 'id' && isValid) {
          sanitized[entry.key] = entry.value;
        }
      }
      batch.insert('log_events', sanitized);
    }

    await batch.commit(noResult: true);
    return rows.length;
  }

  Future<bool> logEventExists({
    required String action,
    required String createdAt,
    String? accountant,
  }) async {
    try {
      final db = await database;
      final where = StringBuffer('action = ? AND created_at = ?');
      final args = <dynamic>[action, createdAt];

      if (accountant != null && accountant.isNotEmpty) {
        where.write(' AND accountant = ?');
        args.add(accountant);
      }

      final r = await db.query(
        'log_events',
        where: where.toString(),
        whereArgs: args,
        limit: 1,
      );
      return r.isNotEmpty;
    } catch (e) {
      debugPrint('❌ logEventExists error: $e');
      return false;
    }
  }

  Future<List<Map<String, dynamic>>> allLogEventsRaw() async {
    final db = await database;
    return db.query('log_events', orderBy: 'created_at ASC');
  }

  Future<int> clearAllLogEvents() async {
    final db = await database;
    return db.delete('log_events');
  }

  Future<List<Map<String, dynamic>>> getLogsRaw({
    String? level,
    String? category,
    String? fromDate,
    String? toDate,
    String? searchQuery,
    bool onlyPending = false,
    int limit = 500,
    int offset = 0,
  }) async {
    final db = await database;
    final where = <String>[];
    final args = <dynamic>[];

    if (level != null) {
      where.add('level = ?');
      args.add(level);
    }
    if (category != null) {
      where.add('category = ?');
      args.add(category);
    }
    if (fromDate != null) {
      where.add('created_at >= ?');
      args.add(fromDate);
    }
    if (toDate != null) {
      where.add('created_at <= ?');
      args.add(toDate);
    }
    if (onlyPending) {
      where.add('is_acknowledged = 0');
      where.add("(level = 'error' OR level = 'warning')");
    }
    if (searchQuery != null && searchQuery.trim().isNotEmpty) {
      where.add('(action LIKE ? OR description LIKE ? OR accountant LIKE ?)');
      final q = '%${searchQuery.trim()}%';
      args.add(q);
      args.add(q);
      args.add(q);
    }

    return db.query(
      'log_events',
      where: where.isEmpty ? null : where.join(' AND '),
      whereArgs: args.isEmpty ? null : args,
      orderBy: 'created_at DESC',
      limit: limit,
      offset: offset,
    );
  }

  Future<int> deleteLog(int id) async {
    final db = await database;
    return db.delete('log_events', where: 'id = ?', whereArgs: [id]);
  }

  Future<int> deleteLogsOlderThan(String cutoffIso) async {
    final db = await database;
    return db.delete('log_events',
        where: 'created_at < ?', whereArgs: [cutoffIso]);
  }

  Future<int> clearAllLogs() async {
    final db = await database;
    return db.delete('log_events');
  }

  Future<int> acknowledgeLog(int id) async {
    final db = await database;
    return db.update(
      'log_events',
      {'is_acknowledged': 1},
      where: 'id = ?',
      whereArgs: [id],
    );
  }

  Future<int> acknowledgeAllLogs() async {
    final db = await database;
    return db.update(
      'log_events',
      {'is_acknowledged': 1},
      where: 'is_acknowledged = 0',
    );
  }

  Future<int> getPendingLogsCount() async {
    final db = await database;
    final r = await db.rawQuery('''
      SELECT COUNT(*) AS c FROM log_events
      WHERE is_acknowledged = 0
        AND (level = 'error' OR level = 'warning')
    ''');
    return (r.first['c'] as int?) ?? 0;
  }

  Future<Map<String, dynamic>> getLogsStats() async {
    final db = await database;
    final total = await db.rawQuery('SELECT COUNT(*) AS c FROM log_events');
    final errors = await db.rawQuery(
        "SELECT COUNT(*) AS c FROM log_events WHERE level = 'error'");
    final warnings = await db.rawQuery(
        "SELECT COUNT(*) AS c FROM log_events WHERE level = 'warning'");
    final today = await db.rawQuery(
        "SELECT COUNT(*) AS c FROM log_events WHERE created_at >= ?",
        [
          DateTime(
                  DateTime.now().year,
                  DateTime.now().month,
                  DateTime.now().day)
              .toIso8601String()
        ]);
    final pending = await db.rawQuery('''
      SELECT COUNT(*) AS c FROM log_events
      WHERE is_acknowledged = 0
        AND (level = 'error' OR level = 'warning')
    ''');

    return {
      'total': (total.first['c'] as int?) ?? 0,
      'errors': (errors.first['c'] as int?) ?? 0,
      'warnings': (warnings.first['c'] as int?) ?? 0,
      'today': (today.first['c'] as int?) ?? 0,
      'pending': (pending.first['c'] as int?) ?? 0,
    };
  }

  Future<int> countLogs() async {
    final db = await database;
    final r = await db.rawQuery('SELECT COUNT(*) AS c FROM log_events');
    return (r.first['c'] as int?) ?? 0;
  }

  Future<List<Map<String, dynamic>>> getOldestLogs(int count) async {
    final db = await database;
    return db.query('log_events', orderBy: 'created_at ASC', limit: count);
  }

  Future<int> getPendingAckCount() async {
    try {
      final db = await database;
      final r = await db.rawQuery('''
        SELECT COUNT(*) AS c FROM log_events
        WHERE needs_acknowledgement = 1
          AND is_acknowledged = 0
      ''');
      return (r.first['c'] as int?) ?? 0;
    } catch (e) {
      debugPrint('❌ getPendingAckCount: $e');
      return 0;
    }
  }

  Future<List<Map<String, dynamic>>> getAllPendingAck({
    int limit = 100,
  }) async {
    try {
      final db = await database;
      return db.query(
        'log_events',
        where: 'needs_acknowledgement = 1 AND is_acknowledged = 0',
        orderBy: 'created_at DESC',
        limit: limit,
      );
    } catch (e) {
      debugPrint('❌ getAllPendingAck: $e');
      return [];
    }
  }

  Future<int> acknowledgeLogEvent(int id) async {
    try {
      final db = await database;
      final r = await db.update(
        'log_events',
        {'is_acknowledged': 1},
        where: 'id = ?',
        whereArgs: [id],
      );
      if (r > 0) _notifyChanged();
      return r;
    } catch (e) {
      debugPrint('❌ acknowledgeLogEvent: $e');
      return 0;
    }
  }

  Future<int> acknowledgeAllLogEvents() async {
    try {
      final db = await database;
      final r = await db.update(
        'log_events',
        {'is_acknowledged': 1},
        where: 'is_acknowledged = 0 AND needs_acknowledgement = 1',
      );
      if (r > 0) _notifyChanged();
      return r;
    } catch (e) {
      debugPrint('❌ acknowledgeAllLogEvents: $e');
      return 0;
    }
  }

  Future<void> setSetting(String key, String value) async {
    final db = await database;
    await db.insert(
      'settings',
      {'key': key, 'value': value},
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  Future<String?> getSetting(String key) async {
    final db = await database;
    final r = await db.query('settings',
        where: 'key = ?', whereArgs: [key], limit: 1);
    if (r.isEmpty) return null;
    return r.first['value'] as String?;
  }

  Future<Map<String, String>> getAllSettings() async {
    final db = await database;
    final r = await db.query('settings');
    final map = <String, String>{};
    for (final row in r) {
      final k = row['key'] as String?;
      final v = row['value'] as String?;
      if (k != null && v != null) map[k] = v;
    }
    return map;
  }

  Future<void> clearAll() async {
    final db = await database;
    await db.delete('transactions');
    await db.delete('customers');
    await db.delete('used_codes');
    await db.delete('pending_duplicates');
    await db.delete('pending_notifications');
    _notifyChanged();
  }

  Future<List<Map<String, dynamic>>> allTransactionsRaw() async {
    final db = await database;
    return db.query('transactions');
  }

  Future<List<Map<String, dynamic>>> allCustomersRaw() async {
    final db = await database;
    return db.query('customers');
  }

  Future<List<Map<String, dynamic>>> allUsedCodesRaw() async {
    final db = await database;
    return db.query('used_codes');
  }

  Future<List<Map<String, dynamic>>> getAllTransactionsWithCustomer() async {
    final db = await database;
    return db.rawQuery('''
      SELECT t.*, c.name AS customer_name, c.phone AS customer_phone
      FROM transactions t
      LEFT JOIN customers c ON t.customer_id = c.id
      WHERE (t.is_deleted = 0 OR t.is_deleted IS NULL)
        AND (c.is_deleted = 0 OR c.is_deleted IS NULL)
        AND (c.is_permanently_deleted = 0 OR c.is_permanently_deleted IS NULL)
      ORDER BY t.created_at DESC
    ''');
  }
}

// قاعدة البيانات v13: إصلاح فشل المزامنة بإضافة عمود is_permanently_deleted
// قاعدة البيانات v13.1: إضافة دالتي استعادة بنسخ حقول السحابة (restore*WithCloudFields)
// قاعدة البيانات v14: إضافة جدول pending_duplicates + 14 دالة لإدارة التكرارات
// قاعدة البيانات v15: إضافة جدول pending_notifications + 14 دالة CRUD
// قاعدة البيانات v15.1: إعادة إدراج دوال pending_duplicates (كانت مفقودة من إصدار v15 الأصلي) + applyNotificationsRetention
// قاعدة البيانات v16: إضافة name_normalized + التطبيع العربي للبحث عن الحسابات
// قاعدة البيانات v16.1: إضافة findAllByExactName لجلب كل الحسابات المتطابقة بالاسم
