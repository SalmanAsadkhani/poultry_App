import 'package:sqflite/sqflite.dart';
import '../models/breeding_cycle.dart';
import '../models/daily_report.dart';
import '../models/feed_consumption.dart';
import '../models/expense.dart';
import '../models/income.dart';
import 'dart:io';
import 'package:flutter/scheduler.dart';
import 'package:path/path.dart';
import 'dart:typed_data';
import '../models/feed.dart';

class DatabaseHelper {
  static const _databaseName = "PoultryApp.db";
  static const _databaseVersion = 3;
  static const tableCycles = 'breeding_cycles';

  DatabaseHelper._privateConstructor();
  static final DatabaseHelper instance = DatabaseHelper._privateConstructor();
  static Database? _database;

  Future<Database> get database async {
    if (_database != null) return _database!;
    _database = await _initDatabase();
    return _database!;
  }

  _initDatabase() async {
    String path = join(await getDatabasesPath(), _databaseName);

    return await openDatabase(
      path,
      version: _databaseVersion,
      onCreate: _onCreate,
      onUpgrade: _onUpgrade,
    );
  }


  Future<void> _onUpgrade(Database db, int oldVersion, int newVersion) async {
    if (oldVersion < 2) {
      await db.execute(
        'ALTER TABLE breeding_cycles ADD COLUMN parent_cycle_id INTEGER');
      await db.execute(
        'ALTER TABLE breeding_cycles ADD COLUMN hall_number INTEGER DEFAULT 0');
      await db.execute(
        'ALTER TABLE breeding_cycles ADD COLUMN hall_count INTEGER DEFAULT 1');
    }

    if (oldVersion < 3) {
      final cycles = await db.query('breeding_cycles', columns: ['id']);
      for (final cycle in cycles) {
        final cycleId = cycle['id'] as int;
        try {
          await _validateFeedConsumptionStock(db, cycleId);
          await _recalculateFeedsForCycle(db, cycleId);
        } on StateError catch (error) {
          print('بازسازی دان دوره $cycleId انجام نشد: $error');
        }
      }
    }
  }

  Future _onCreate(Database db, int version) async {
    await db.execute('''
        CREATE TABLE $tableCycles (
          id INTEGER PRIMARY KEY AUTOINCREMENT,
          name TEXT NOT NULL,
          start_date TEXT NOT NULL,
          end_date TEXT,
          chick_count INTEGER NOT NULL,
          isActive INTEGER NOT NULL DEFAULT 1,
          parent_cycle_id INTEGER,
          hall_number INTEGER DEFAULT 0,
          hall_count INTEGER DEFAULT 1
        )
      ''');



    await db.execute('''
        CREATE TABLE daily_reports (
          id INTEGER PRIMARY KEY AUTOINCREMENT,
          cycle_id INTEGER NOT NULL,
          report_date TEXT NOT NULL,
          mortality INTEGER NOT NULL DEFAULT 0,
          medicine TEXT,
          notes TEXT,
          FOREIGN KEY (cycle_id) REFERENCES $tableCycles (id) ON DELETE CASCADE
        )
      ''');

    await db.execute('''
        CREATE TABLE feed_consumptions (
          id INTEGER PRIMARY KEY AUTOINCREMENT,
          report_id INTEGER NOT NULL,
          feed_type TEXT NOT NULL,
          quantity REAL NOT NULL,
          bag_count INTEGER NOT NULL DEFAULT 0,
          FOREIGN KEY (report_id) REFERENCES daily_reports (id) ON DELETE CASCADE
        )
      ''');

    await db.execute('''
        CREATE TABLE expenses (
          id INTEGER PRIMARY KEY AUTOINCREMENT,
          cycle_id INTEGER NOT NULL,
          category TEXT NOT NULL,
          title TEXT NOT NULL,
          date TEXT NOT NULL,
          quantity INTEGER,
          unit_price REAL,
          description TEXT,
          bag_count INTEGER,
          weight REAL,
          FOREIGN KEY (cycle_id) REFERENCES breeding_cycles (id) ON DELETE CASCADE
        )
      ''');

    await db.execute('''
        CREATE TABLE incomes (
          id INTEGER PRIMARY KEY AUTOINCREMENT,
          cycle_id INTEGER NOT NULL,
          category TEXT NOT NULL,
          title TEXT NOT NULL,
          date TEXT NOT NULL,
          quantity INTEGER,
          weight REAL,
          unit_price REAL,
          description TEXT,
          FOREIGN KEY (cycle_id) REFERENCES breeding_cycles (id) ON DELETE CASCADE
        )
      ''');

    await db.execute('''
        CREATE TABLE feeds (
          id INTEGER PRIMARY KEY AUTOINCREMENT,
          expense_id INTEGER,
          name TEXT NOT NULL,
          quantity REAL NOT NULL,
          bag_count INTEGER NOT NULL,
          remaining_bags INTEGER NOT NULL DEFAULT 0,
          created_at TEXT NOT NULL,
          FOREIGN KEY (expense_id) REFERENCES expenses (id) ON DELETE SET NULL
        )
      ''');
  }


// ================== CRUD برای cycles ==================

  Future<int> insertCycle(BreedingCycle cycle) async {
    final db = await database;
    print('========================================================');
    print('دوره ذخیره شد: ${cycle.toMap()}');
    print('========================================================');

    return await db.insert(tableCycles, {
      'name': cycle.name,
      'start_date': cycle.startDate,
      'end_date': cycle.endDate,
      'chick_count': cycle.chickCount,
      'isActive':        cycle.isActive ? 1 : 0,
      'parent_cycle_id': cycle.parentCycleId,   // ← کلید اصلی
      'hall_number':     cycle.hallNumber,
      'hall_count':      cycle.hallCount,
    });
  }
  

  Future<List<BreedingCycle>> getAllCycles() async {
    final db = await instance.database;
    final maps = await db.query(tableCycles, orderBy: "id ASC");
    return List.generate(maps.length, (i) => BreedingCycle.fromMap(maps[i]));
  }

  Future<int> updateCycle(BreedingCycle cycle) async {
    final db = await instance.database;
    
    // استفاده از تو‌مپ که خودش بولین را به ۰ و ۱ تبدیل می‌کند
    final map = cycle.toMap(); 

    return await db.update(
      tableCycles,
      map,
      where: "id = ?",
      whereArgs: [cycle.id],
    );
  }

Future<int> deleteCycle(int id) async {
  final db = await database;
  // اول سالن‌های زیرمجموعه رو حذف کن
  await db.delete(
    tableCycles,
    where: 'parent_cycle_id = ?',
    whereArgs: [id],
  );
  // بعد دوره اصلی رو حذف کن
  return await db.delete(
    tableCycles,
    where: 'id = ?',
    whereArgs: [id],
  );
}



  Future<bool> hasRelatedData(int cycleId) async {
    final db = await instance.database;
    final reportsResult = await db.query(
      'daily_reports',
      where: "cycle_id = ?",
      whereArgs: [cycleId],
      limit: 1,
    );
    if (reportsResult.isNotEmpty) return true;
    final expensesResult = await db.query(
      'expenses',
      where: "cycle_id = ?",
      whereArgs: [cycleId],
      limit: 1,
    );
    if (expensesResult.isNotEmpty) return true;
    return false;
  }







  // ================== گزارش روزانه ==================
  Future<void> insertDailyReport(
    DailyReport report,
    List<FeedConsumption> feeds,
  ) async {
    final db = await instance.database;

    // بررسی وضعیت دوره
    final cycle = await db.query(
      'breeding_cycles',
      where: 'id = ?',
      whereArgs: [report.cycleId],
    );
    if (cycle.isEmpty || cycle.first['isActive'] == 0) {
      throw Exception('نمی‌توانید برای دوره غیرفعال گزارش ثبت کنید.');
    }
    await db.transaction((txn) async {
      final reportId = await txn.insert('daily_reports', report.toMap());
      for (final feed in feeds) {
        final feedMap = Map<String, dynamic>.from(feed.toMap());
        feedMap['report_id'] = reportId;
        await txn.insert('feed_consumptions', feedMap);
      }
      await _validateFeedConsumptionStock(txn, report.cycleId);
      await _recalculateFeedsForCycle(txn, report.cycleId);
    });
  }

  Future<void> updateDailyReport(
    DailyReport report,
    List<FeedConsumption> feeds,
  ) async {
    final db = await instance.database;
    await db.transaction((txn) async {
      await txn.update(
        'daily_reports',
        report.toMap(),
        where: 'id = ?',
        whereArgs: [report.id],
      );
      await txn.delete(
        'feed_consumptions',
        where: 'report_id = ?',
        whereArgs: [report.id],
      );
      for (final feed in feeds) {
        final feedMap = Map<String, dynamic>.from(feed.toMap());
        feedMap['report_id'] = report.id;
        await txn.insert('feed_consumptions', feedMap);
      }
      await _validateFeedConsumptionStock(txn, report.cycleId);
      await _recalculateFeedsForCycle(txn, report.cycleId);
    });
  }

  Future<void> deleteDailyReport(int reportId) async {
    final db = await instance.database;
    await db.transaction((txn) async {
      final reports = await txn.query(
        'daily_reports',
        columns: ['cycle_id'],
        where: 'id = ?',
        whereArgs: [reportId],
        limit: 1,
      );
      await txn.delete(
        'feed_consumptions',
        where: 'report_id = ?',
        whereArgs: [reportId],
      );
      await txn.delete('daily_reports', where: 'id = ?', whereArgs: [reportId]);
      if (reports.isNotEmpty) {
        final cycleId = reports.first['cycle_id'] as int;
        await _validateFeedConsumptionStock(txn, cycleId);
        await _recalculateFeedsForCycle(txn, cycleId);
      }
    });
  }

  Future<List<DailyReport>> getAllReportsForCycle(int cycleId) async {
    final db = await instance.database;
    final reportMaps = await db.query(
      'daily_reports',
      where: 'cycle_id = ?',
      whereArgs: [cycleId],
      orderBy: 'report_date ASC',
    );

    if (reportMaps.isEmpty) return [];
    final List<DailyReport> reports = [];
    for (var reportMap in reportMaps) {
      final feedMaps = await db.query(
        'feed_consumptions',
        where: 'report_id = ?',
        whereArgs: [reportMap['id']],
      );
      final feeds = feedMaps
          .map((feed) => FeedConsumption.fromMap(feed))
          .toList();

      final report = DailyReport.fromMap(reportMap);
      reports.add(
        DailyReport(
          id: report.id,
          cycleId: report.cycleId,
          reportDate: report.reportDate,
          mortality: report.mortality,
          medicine: report.medicine,
          notes: report.notes,
          feedConsumed: feeds,
        ),
      );
    }
    return reports;
  }

  // ================== هزینه‌ها و درآمد ==================
  Future<int> insertExpense(Expense expense) async {
    final db = await instance.database;
    return db.transaction((txn) async {
      final expenseId = await txn.insert(
        'expenses',
        expense.toMap(),
        conflictAlgorithm: ConflictAlgorithm.replace,
      );

      if (expense.category == 'دان') {
        final feed = Feed(
          expenseId: expenseId,
          name: expense.title,
          quantity: expense.weight,
          bagCount: expense.bagCount,
        );
        final feedMap = Map<String, dynamic>.from(feed.toMap())
          ..['remaining_bags'] = feed.bagCount ?? 0
          ..['created_at'] = DateTime.now().toIso8601String();
        await txn.insert('feeds', feedMap);
        await _validateFeedConsumptionStock(txn, expense.cycleId);
        await _recalculateFeedsForCycle(txn, expense.cycleId);
      }
      return expenseId;
    });
  }

  Future<int> updateExpense(Expense expense) async {
    final db = await instance.database;
    return db.transaction((txn) async {
      final oldRows = await txn.query(
        'expenses',
        columns: ['category', 'cycle_id'],
        where: 'id = ?',
        whereArgs: [expense.id],
        limit: 1,
      );
      if (oldRows.isEmpty) return 0;
      final oldCategory = oldRows.first['category'] as String;
      final oldCycleId = oldRows.first['cycle_id'] as int;

      final updated = await txn.update(
        'expenses',
        expense.toMap(),
        where: 'id = ?',
        whereArgs: [expense.id],
      );

      if (oldCategory == 'دان' || expense.category == 'دان') {
        if (expense.category == 'دان') {
          final feedValues = {
            'name': expense.title,
            'quantity': expense.weight,
            'bag_count': expense.bagCount,
          };
          final feedCount = await txn.update(
            'feeds',
            feedValues,
            where: 'expense_id = ?',
            whereArgs: [expense.id],
          );
          if (feedCount == 0) {
            final feed = Feed(
              expenseId: expense.id,
              name: expense.title,
              quantity: expense.weight,
              bagCount: expense.bagCount,
            );
            final feedMap = Map<String, dynamic>.from(feed.toMap())
              ..['remaining_bags'] = feed.bagCount ?? 0
              ..['created_at'] = DateTime.now().toIso8601String();
            await txn.insert('feeds', feedMap);
          }
        } else {
          await txn.delete(
            'feeds',
            where: 'expense_id = ?',
            whereArgs: [expense.id],
          );
        }

        await _validateFeedConsumptionStock(txn, oldCycleId);
        await _recalculateFeedsForCycle(txn, oldCycleId);
        if (expense.cycleId != oldCycleId) {
          await _validateFeedConsumptionStock(txn, expense.cycleId);
          await _recalculateFeedsForCycle(txn, expense.cycleId);
        }
      }
      return updated;
    });
  }

  Future<int> deleteExpense(int id) async {
    final db = await instance.database;
    return db.transaction((txn) async {
      final maps = await txn.query(
        'expenses',
        where: 'id = ?',
        whereArgs: [id],
        limit: 1,
      );
      if (maps.isEmpty) return 0;

      final expense = Expense.fromMap(maps.first);
      if (expense.category == 'دان') {
        await txn.delete('feeds', where: 'expense_id = ?', whereArgs: [id]);
      }
      final deleted = await txn.delete(
        'expenses',
        where: 'id = ?',
        whereArgs: [id],
      );
      if (expense.category == 'دان') {
        await _validateFeedConsumptionStock(txn, expense.cycleId);
        await _recalculateFeedsForCycle(txn, expense.cycleId);
      }
      return deleted;
    });
  }

  Future<List<Expense>> getExpensesForCycle(
    int cycleId, {
    String? category,
  }) async {
    final db = await instance.database;
    List<Map<String, dynamic>> maps;
    if (category != null) {
      maps = await db.query(
        'expenses',
        where: 'cycle_id = ? AND category = ?',
        whereArgs: [cycleId, category],
        orderBy: 'id ASC',
      );
    } else {
      maps = await db.query(
        'expenses',
        where: 'cycle_id = ?',
        whereArgs: [cycleId],
        orderBy: 'id ASC',
      );
    }
    return List.generate(maps.length, (i) => Expense.fromMap(maps[i]));
  }

  Future<int> insertIncome(Income income) async {
    final db = await database;
    return await db.insert(
      'incomes',
      income.toMap(),
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  Future<int> updateIncome(Income income) async {
    final db = await database;
    return await db.update(
      'incomes',
      income.toMap(),
      where: 'id = ?',
      whereArgs: [income.id],
    );
  }

  Future<int> deleteIncome(int id) async {
    final db = await database;
    return await db.delete('incomes', where: 'id = ?', whereArgs: [id]);
  }

  Future<List<Income>> getIncomesForCycle(
    int cycleId, {
    String? category,
  }) async {
    final db = await database;
    List<Map<String, dynamic>> maps;
    if (category != null) {
      maps = await db.query(
        'incomes',
        where: 'cycle_id = ? AND category = ?',
        whereArgs: [cycleId, category],
        orderBy: 'id ASC',
      );
    } else {
      maps = await db.query(
        'incomes',
        where: 'cycle_id = ?',
        whereArgs: [cycleId],
        orderBy: 'id ASC',
      );
    }
    return List.generate(maps.length, (i) => Income.fromMap(maps[i]));
  }

// ================== پشتیبان‌گیری ==================

Future<Uint8List> exportDatabase() async {
  if (_database != null && _database!.isOpen) {
    await _database!.close();
    _database = null;
  }
  final dbFolder = await getDatabasesPath();
  final dbPath   = join(dbFolder, _databaseName);
  final dbFile   = File(dbPath);

  // باز شدن دوباره دیتابیس بعد از بکاپ
  SchedulerBinding.instance
      .addPostFrameCallback((_) async => await database);

  return dbFile.readAsBytes();
}

Future<void> importDatabase(Uint8List backupBytes) async {
  if (_database != null && _database!.isOpen) {
    await _database!.close();
    _database = null;
  }

  final tempDir  = Directory.systemTemp;
  final tempPath = join(
    tempDir.path,
    'temp_backup_${DateTime.now().millisecondsSinceEpoch}.db',
  );

  await File(tempPath).writeAsBytes(backupBytes);
  final tempDb = await openDatabase(tempPath);

  try {
    // ── دریافت تمام دوره‌ها از بکاپ (اصلی + سالن‌ها) ──────────
    final List<Map<String, dynamic>> allTempCycles =
        await tempDb.query('breeding_cycles');

    if (allTempCycles.isEmpty) {
      throw Exception('هیچ دوره‌ای در فایل پشتیبان یافت نشد');
    }

    // جداسازی دوره‌های اصلی و سالن‌ها
    final topLevelCycles = allTempCycles
        .where((c) => c['parent_cycle_id'] == null)
        .toList();
    final hallCycles = allTempCycles
        .where((c) => c['parent_cycle_id'] != null)
        .toList();


    final mainDb = await database;
    await mainDb.execute('PRAGMA foreign_keys = OFF;');

    // نقشه: ID قدیمی (بکاپ) → ID جدید (دیتابیس اصلی)
    final Map<int, int> cycleIdMap = {};

    // ─── مرحله ۱: پردازش دوره‌های اصلی ──────────────────────────
    for (final tempCycle in topLevelCycles) {
      final oldCycleId = tempCycle['id'] as int;
      final cycleName  = tempCycle['name'] as String?;

      if (cycleName == null) {
        print('هشدار: دوره‌ای بدون نام در بکاپ یافت شد، نادیده گرفته می‌شود');
        continue;
      }

      // حذف دوره موجود با نام مشابه (به‌همراه وابستگی‌ها)
      final existingCycles = await mainDb.query(
        'breeding_cycles',
        where: 'name = ? AND parent_cycle_id IS NULL',
        whereArgs: [cycleName],
      );

      if (existingCycles.isNotEmpty) {
        final existingId = existingCycles.first['id'] as int;

        // حذف feeds مربوط به expenses این دوره
        final existingExpenses = await mainDb.query(
          'expenses',
          where: 'cycle_id = ?',
          whereArgs: [existingId],
        );
        for (final exp in existingExpenses) {
          await mainDb.delete(
            'feeds',
            where: 'expense_id = ?',
            whereArgs: [exp['id']],
          );
        }

        // حذف سالن‌های زیرمجموعه موجود و وابستگی‌هایشان
        final existingHalls = await mainDb.query(
          'breeding_cycles',
          where: 'parent_cycle_id = ?',
          whereArgs: [existingId],
        );
        for (final hall in existingHalls) {
          final hallId = hall['id'] as int;
          final hallExpenses = await mainDb.query(
            'expenses',
            where: 'cycle_id = ?',
            whereArgs: [hallId],
          );
          for (final exp in hallExpenses) {
            await mainDb.delete(
              'feeds',
              where: 'expense_id = ?',
              whereArgs: [exp['id']],
            );
          }
          await mainDb.delete(
            'breeding_cycles',
            where: 'id = ?',
            whereArgs: [hallId],
          );
        }

        // حذف دوره اصلی
        await mainDb.delete(
          'breeding_cycles',
          where: 'id = ?',
          whereArgs: [existingId],
        );
      }

      // درج دوره اصلی جدید (بدون id)
      final cycleInsert = Map<String, dynamic>.from(tempCycle)
        ..remove('id');
      await mainDb.insert('breeding_cycles', cycleInsert);

      final newCycleId = Sqflite.firstIntValue(
        await mainDb.rawQuery('SELECT last_insert_rowid()'),
      )!;

      // ثبت نقشه ID
      cycleIdMap[oldCycleId] = newCycleId;

      print('دوره "$cycleName": ID قدیمی=$oldCycleId → ID جدید=$newCycleId');

      // درج daily_reports
      await _importDailyReports(tempDb, mainDb, oldCycleId, newCycleId);

      // درج expenses + feeds
      await _importExpenses(tempDb, mainDb, oldCycleId, newCycleId);

      // درج incomes
      await _importIncomes(tempDb, mainDb, oldCycleId, newCycleId);
    }

    // ─── مرحله ۲: پردازش سالن‌های زیرمجموعه ─────────────────────
    print('شروع import سالن‌ها...');

    for (final tempHall in hallCycles) {
      final oldHallId       = tempHall['id'] as int;
      final oldParentId     = tempHall['parent_cycle_id'] as int?;
      final hallName        = tempHall['name'] as String?;

      if (oldParentId == null) continue;

      // پیدا کردن ID جدید والد
      final newParentId = cycleIdMap[oldParentId];
      if (newParentId == null) {
        print('هشدار: والد سالن "$hallName" (ID=$oldParentId) در نقشه یافت نشد — نادیده گرفته می‌شود');
        continue;
      }

      // درج سالن با parent_cycle_id جدید
      final hallInsert = Map<String, dynamic>.from(tempHall)
        ..remove('id')
        ..['parent_cycle_id'] = newParentId; // ← ID جدید والد

      await mainDb.insert('breeding_cycles', hallInsert);

      final newHallId = Sqflite.firstIntValue(
        await mainDb.rawQuery('SELECT last_insert_rowid()'),
      )!;

      // ثبت نقشه ID سالن
      cycleIdMap[oldHallId] = newHallId;

      print('سالن "$hallName": ID قدیمی=$oldHallId → ID جدید=$newHallId (والد جدید=$newParentId)');

      // درج داده‌های مربوط به سالن
      await _importDailyReports(tempDb, mainDb, oldHallId, newHallId);
      await _importExpenses(tempDb, mainDb, oldHallId, newHallId);
      await _importIncomes(tempDb, mainDb, oldHallId, newHallId);
    }

    await mainDb.execute('PRAGMA foreign_keys = ON;');
    await _recalculateAndUpdateAllFeeds();

    print('import با موفقیت انجام شد. تعداد دوره‌های پردازش‌شده: ${cycleIdMap.length}');
  } catch (e) {
    print('خطا در importDatabase: $e');
    rethrow;
  } finally {
    await tempDb.close();
    await File(tempPath).delete();
  }

  SchedulerBinding.instance
      .addPostFrameCallback((_) async => await database);
}

// ─── متدهای کمکی ────────────────────────────────────────────────

Future<void> _importDailyReports(
  Database tempDb,
  Database mainDb,
  int oldCycleId,
  int newCycleId,
) async {
  final tempReports = await tempDb.query(
    'daily_reports',
    where: 'cycle_id = ?',
    whereArgs: [oldCycleId],
  );

  for (final tempReport in tempReports) {
    final reportInsert = Map<String, dynamic>.from(tempReport)
      ..['cycle_id'] = newCycleId
      ..remove('id');

    final newReportId = await mainDb.insert('daily_reports', reportInsert);

    // درج feed_consumptions
    final tempFeedConsumptions = await tempDb.query(
      'feed_consumptions',
      where: 'report_id = ?',
      whereArgs: [tempReport['id']],
    );

    for (final tempFeed in tempFeedConsumptions) {
      final feedInsert = Map<String, dynamic>.from(tempFeed)
        ..['report_id'] = newReportId
        ..remove('id');
      await mainDb.insert('feed_consumptions', feedInsert);
    }
  }
}

Future<void> _importExpenses(
  Database tempDb,
  Database mainDb,
  int oldCycleId,
  int newCycleId,
) async {
  final tempExpenses = await tempDb.query(
    'expenses',
    where: 'cycle_id = ?',
    whereArgs: [oldCycleId],
  );

  for (final tempExpense in tempExpenses) {
    final expenseInsert = Map<String, dynamic>.from(tempExpense)
      ..['cycle_id'] = newCycleId
      ..remove('id');

    final newExpenseId = await mainDb.insert('expenses', expenseInsert);

    // درج feeds مربوط به expense
    final tempFeeds = await tempDb.query(
      'feeds',
      where: 'expense_id = ?',
      whereArgs: [tempExpense['id']],
    );

    for (final tempFeed in tempFeeds) {
      final feedInsert = Map<String, dynamic>.from(tempFeed)
        ..['expense_id'] = newExpenseId
        ..remove('id');
      await mainDb.insert('feeds', feedInsert);
    }
  }
}

Future<void> _importIncomes(
  Database tempDb,
  Database mainDb,
  int oldCycleId,
  int newCycleId,
) async {
  final tempIncomes = await tempDb.query(
    'incomes',
    where: 'cycle_id = ?',
    whereArgs: [oldCycleId],
  );

  for (final tempIncome in tempIncomes) {
    final incomeInsert = Map<String, dynamic>.from(tempIncome)
      ..['cycle_id'] = newCycleId
      ..remove('id');
    await mainDb.insert('incomes', incomeInsert);
  }
}
  // ================== انبار دان ==================
  Future<int> insertFeed(Feed feed) async {
    final db = await instance.database;
    return db.transaction((txn) async {
      final feedMap = Map<String, dynamic>.from(feed.toMap());
      feedMap['remaining_bags'] = feed.bagCount ?? 0;
      feedMap['created_at'] = DateTime.now().toIso8601String();
      final feedId = await txn.insert('feeds', feedMap);
      if (feed.expenseId != null) {
        final expenses = await txn.query(
          'expenses',
          columns: ['cycle_id'],
          where: 'id = ?',
          whereArgs: [feed.expenseId],
          limit: 1,
        );
        if (expenses.isNotEmpty) {
          final cycleId = expenses.first['cycle_id'] as int;
          await _validateFeedConsumptionStock(txn, cycleId);
          await _recalculateFeedsForCycle(txn, cycleId);
        }
      }
      return feedId;
    });
  }

  Future<List<Feed>> getFeeds() async {
    final db = await instance.database;
    final maps = await db.query('feeds', orderBy: 'created_at ASC, id ASC');
    return List.generate(maps.length, (i) => Feed.fromMap(maps[i]));
  }


  Future<List<Feed>> getFeedsByCycleId(int cycleId) async {
    final db = await instance.database;
    final maps = await db.rawQuery('''
      SELECT f.* 
      FROM feeds f
      INNER JOIN expenses e ON f.expense_id = e.id
      WHERE e.cycle_id = ?
      ORDER BY f.created_at ASC, f.id ASC
    ''', [cycleId]);
    return List.generate(maps.length, (i) => Feed.fromMap(maps[i]));
  }

  // ✅ متد جدید: خلاصه باقی‌مانده انبار برای دوره جاری
  Future<Map<String, int>> getRemainingFeedBagsByCycleId(int cycleId) async {
    final feeds = await getFeedsByCycleId(cycleId);
    final Map<String, int> summary = {};
    for (var feed in feeds) {
      final name = feed.name.trim();
      summary.update(
        name,
        (value) => value + (feed.remainingBags ?? 0),
        ifAbsent: () => feed.remainingBags ?? 0,
      );
    }
    return summary;
  }

  // ✅ متد جدید: فقط expenseهای یک category خاص در cycle مشخص
  Future<List<Expense>> getExpensesByCategoryAndCycle(
    String category, 
    int cycleId
  ) async {
    final db = await instance.database;
    final List<Map<String, dynamic>> maps = await db.query(
      'expenses',
      where: 'category = ? AND cycle_id = ?',
      whereArgs: [category, cycleId],
    );
    return List.generate(maps.length, (i) => Expense.fromMap(maps[i]));
  }


  // ================== باز محاسبه FIFO ==================
  Future<void> _recalculateAndUpdateAllFeeds() async {
    final db = await database;
    await db.transaction((txn) async {
      final cycles = await txn.query('breeding_cycles', columns: ['id']);
      for (final cycle in cycles) {
        final cycleId = cycle['id'] as int;
        await _validateFeedConsumptionStock(txn, cycleId);
        await _recalculateFeedsForCycle(txn, cycleId);
      }
    });
  }

  Future<void> _validateFeedConsumptionStock(
    DatabaseExecutor executor,
    int cycleId,
  ) async {
    final purchases = await executor.rawQuery('''
      SELECT f.name, f.bag_count
      FROM feeds f
      INNER JOIN expenses e ON f.expense_id = e.id
      WHERE e.cycle_id = ? AND e.category = 'دان'
    ''', [cycleId]);
    final availableByType = <String, int>{};
    for (final purchase in purchases) {
      final name = (purchase['name'] as String).trim();
      final bags = (purchase['bag_count'] as num).toInt();
      availableByType.update(
        name,
        (value) => value + bags,
        ifAbsent: () => bags,
      );
    }

    final consumptions = await executor.rawQuery('''
      SELECT fc.feed_type, fc.bag_count
      FROM feed_consumptions fc
      INNER JOIN daily_reports dr ON dr.id = fc.report_id
      WHERE dr.cycle_id = ?
    ''', [cycleId]);
    final consumedByType = <String, int>{};
    for (final consumption in consumptions) {
      final name = (consumption['feed_type'] as String).trim();
      final bags = (consumption['bag_count'] as num).toInt();
      consumedByType.update(
        name,
        (value) => value + bags,
        ifAbsent: () => bags,
      );
    }

    for (final entry in consumedByType.entries) {
      final available = availableByType[entry.key] ?? 0;
      if (entry.value > available) {
        throw StateError(
          'مصرف ${entry.key} برابر ${entry.value} کیسه است، '
          'اما فقط $available کیسه خریداری شده است.',
        );
      }
    }
  }

  Future<void> _recalculateFeedsForCycle(
    DatabaseExecutor executor,
    int cycleId,
  ) async {
    final feedPurchases = await executor.rawQuery('''
      SELECT f.*
      FROM feeds f
      INNER JOIN expenses e ON f.expense_id = e.id
      WHERE e.cycle_id = ? AND e.category = 'دان'
      ORDER BY f.created_at ASC, f.id ASC
    ''', [cycleId]);
    final inventory = feedPurchases
        .map((feed) => Map<String, dynamic>.from(feed))
        .toList();
    for (final feed in inventory) {
      feed['remaining_bags'] = (feed['bag_count'] as num).toInt();
    }

    final reports = await executor.query(
      'daily_reports',
      columns: ['id'],
      where: 'cycle_id = ?',
      whereArgs: [cycleId],
      orderBy: 'report_date ASC, id ASC',
    );
    for (final report in reports) {
      final reportId = report['id'] as int;
      final consumptions = await executor.query(
        'feed_consumptions',
        where: 'report_id = ?',
        whereArgs: [reportId],
        orderBy: 'id ASC',
      );
      for (final consumption in consumptions) {
        var bagsNeeded = (consumption['bag_count'] as num).toInt();
        final feedType = (consumption['feed_type'] as String).trim();
        var weightConsumed = 0.0;

        for (final batch in inventory) {
          if (bagsNeeded == 0) break;
          if ((batch['name'] as String).trim() != feedType) continue;

          final available = batch['remaining_bags'] as int;
          if (available <= 0) continue;
          final bagsTaken = bagsNeeded < available ? bagsNeeded : available;
          final bagCount = (batch['bag_count'] as num).toInt();
          final batchWeight = (batch['quantity'] as num).toDouble();
          weightConsumed += bagsTaken * batchWeight / bagCount;
          batch['remaining_bags'] = available - bagsTaken;
          bagsNeeded -= bagsTaken;
        }

        if (bagsNeeded > 0) {
          throw StateError(
            'برای گزارش $reportId موجودی کافی از نوع "$feedType" وجود ندارد.',
          );
        }
        await executor.update(
          'feed_consumptions',
          {'quantity': weightConsumed},
          where: 'id = ?',
          whereArgs: [consumption['id']],
        );
      }
    }

    for (final feed in inventory) {
      await executor.update(
        'feeds',
        {'remaining_bags': feed['remaining_bags']},
        where: 'id = ?',
        whereArgs: [feed['id']],
      );
    }
  }


  // ================== همه گزارش‌ها ==================
  Future<List<DailyReport>> getAllReportsForAllCycles() async {
    final db = await instance.database;
    final reportMaps = await db.query(
      'daily_reports',
      orderBy: 'report_date ASC',
    );
    if (reportMaps.isEmpty) return [];

    final List<DailyReport> reports = [];
    for (var reportMap in reportMaps) {
      final feedMaps = await db.query(
        'feed_consumptions',
        where: 'report_id = ?',
        whereArgs: [reportMap['id']],
      );
      final feeds = feedMaps
          .map((feed) => FeedConsumption.fromMap(feed))
          .toList();

      final baseReport = DailyReport.fromMap(reportMap);
      reports.add(
        DailyReport(
          id: baseReport.id,
          cycleId: baseReport.cycleId,
          reportDate: baseReport.reportDate,
          mortality: baseReport.mortality,
          medicine: baseReport.medicine,
          notes: baseReport.notes,
          feedConsumed: feeds,
        ),
      );
    }
    return reports;
  }


Future<void> endCycle(int id, DateTime endDate) async {
  final db = await database;
  final endDateStr = endDate.toIso8601String().split('T')[0];
  await db.update(
    tableCycles,
    {'isActive': 0, 'end_date': endDateStr},
    where: 'id = ? OR parent_cycle_id = ?',
    whereArgs: [id, id],
  );
}



  // گرفتن اطلاعات یک دوره
Future<BreedingCycle?> getCycleById(int cycleId) async {
  final db = await instance.database;
  final result = await db.query(
    'breeding_cycles',
    where: 'id = ?',
    whereArgs: [cycleId],
    limit: 1,
  );
  if (result.isNotEmpty) {
    return BreedingCycle.fromMap(result.first);
  }
  return null;
}

// محاسبه مجموع تلفات یک دوره
Future<int> getTotalMortality(int cycleId) async {
  final db = await instance.database;
  final result = await db.rawQuery(
    'SELECT SUM(mortality) as total FROM daily_reports WHERE cycle_id = ?',
    [cycleId],
  );
  final total = result.first['total'] as int?;
  return total ?? 0;
}

// محاسبه مجموع فروش یک دوره
Future<int> getTotalSold(int cycleId) async {
  final db = await instance.database;
  final result = await db.rawQuery(
    'SELECT SUM(quantity) as total FROM incomes WHERE cycle_id = ?',
    [cycleId],
  );
  final total = result.first['total'] as int?;
  return total ?? 0;
}


Future<int> getRemainingFlock(int cycleId) async {
  final db = await instance.database;

  // ۱. گرفتن تعداد خرید اولیه
  final cycle = await getCycleById(cycleId);
  final int initialCount = cycle?.chickCount ?? 0;

  // ۲. گرفتن مجموع تلفات
  final mortalityResult = await db.rawQuery(
    'SELECT SUM(mortality) as total FROM daily_reports WHERE cycle_id = ?',
    [cycleId],
  );
  final int totalMortality = mortalityResult.first['total'] as int? ?? 0;

  // ۳. گرفتن مجموع فروش (فقط فروش مرغ)
  final salesResult = await db.rawQuery(
    'SELECT SUM(quantity) as total FROM incomes WHERE cycle_id = ? AND category = ?',
    [cycleId, 'فروش مرغ'], // دقت کنید کلمه "فروش مرغ" دقیقاً همان باشد که در زمان ثبت ذخیره می‌کنید
  );
  final int totalSold = salesResult.first['total'] as int? ?? 0;

  return initialCount - totalMortality - totalSold;
}


Future<Map<String, int>> getRemainingFeedBags() async {
  final feeds = await getFeeds(); // تمام دان‌های موجود در انبار
  final Map<String, int> summary = {};
  for (var feed in feeds) {
    final name = feed.name.trim();
    summary.update(
      name,
      (value) => value + (feed.remainingBags ?? 0),
      ifAbsent: () => feed.remainingBags ?? 0,
    );
  }
  return summary;
}

Future<Map<String, double>> getRemainingFeedWeight() async {
  final feeds = await getFeeds();
  final Map<String, double> summary = {};
  for (var feed in feeds) {
    final remaining = feed.remainingBags ?? 0;
    final quantityPerBag = (feed.quantity ?? 0) / (feed.bagCount ?? 1);
    final name = feed.name.trim();
    summary.update(
      name,
      (value) => value + remaining * quantityPerBag,
      ifAbsent: () => remaining * quantityPerBag,
    );
  }
  return summary;
}


// در helpers/database_helper.dart

Future<List<DailyReport>> getReportsForCycle(int cycleId) async {
  final db = await database;
  final List<Map<String, dynamic>> maps = await db.query(
    'daily_reports',
    where: 'cycle_id = ?',
    whereArgs: [cycleId],
    orderBy: 'report_date ASC',
  );
  return maps.map((map) => DailyReport.fromMap(map)).toList();
}


// ================= FEED STOCK =================

/// کل دان وارد شده به انبار
Future<double> getTotalFeedIn(int cycleId) async {
  final db = await database;
  final result = await db.rawQuery('''
    SELECT SUM(f.quantity) as total
    FROM feeds f
    INNER JOIN expenses e ON e.id = f.expense_id
    WHERE e.cycle_id = ? AND e.category = 'دان'
  ''', [cycleId]);

  return (result.first['total'] as num?)?.toDouble() ?? 0.0;
}

/// کل دان مصرف شده در گزارش‌ها
Future<double> getTotalFeedOut(int cycleId) async {
  final db = await database;
  final result = await db.rawQuery('''
    SELECT SUM(fc.quantity) as total
    FROM feed_consumptions fc
    INNER JOIN daily_reports dr ON dr.id = fc.report_id
    WHERE dr.cycle_id = ?
  ''', [cycleId]);

  return (result.first['total'] as num?)?.toDouble() ?? 0.0;
}

/// موجودی واقعی انبار
Future<double> getRemainingFeed(int cycleId) async {
  final totalIn = await getTotalFeedIn(cycleId);
  final totalOut = await getTotalFeedOut(cycleId);

  final remaining = totalIn - totalOut;

  /// 🔴 جلوگیری از خطای double
  return double.parse(remaining.toStringAsFixed(2));
}





// فقط دوره‌های اصلی (نه سالن‌ها)
Future<List<BreedingCycle>> getTopLevelCycles() async {
  final db = await database;
  final maps = await db.query(
    tableCycles,
    where: 'parent_cycle_id IS NULL',
    orderBy: 'id ASC',
  );
  return List.generate(maps.length, (i) => BreedingCycle.fromMap(maps[i]));
}

// سالن‌های یک دوره
Future<List<BreedingCycle>> getHallsForCycle(int parentId) async {
  final db = await database;
  final maps = await db.query(
    tableCycles,
    where: 'parent_cycle_id = ?',
    whereArgs: [parentId],
    orderBy: 'hall_number ASC',
  );
  return List.generate(maps.length, (i) => BreedingCycle.fromMap(maps[i]));
}

// ایجاد دوره چند سالنه (اتمیک)
Future<int> insertCycleWithHalls(
    BreedingCycle parent, List<BreedingCycle> halls) async {
  final db = await database;
  int parentId = 0;
  await db.transaction((txn) async {
    parentId = await txn.insert(tableCycles, {
      'name': parent.name,
      'start_date': parent.startDate,
      'end_date': null,
      'chick_count': parent.chickCount,
      'isActive': 1,
      'parent_cycle_id': null,
      'hall_number': 0,
      'hall_count': halls.length,
    });
    for (int i = 0; i < halls.length; i++) {
      await txn.insert(tableCycles, {
        'name': halls[i].name,
        'start_date': halls[i].startDate,
        'end_date': null,
        'chick_count': halls[i].chickCount,
        'isActive': 1,
        'parent_cycle_id': parentId,
        'hall_number': i + 1,
        'hall_count': 1,
      });
    }
  });
  return parentId;
}

}
