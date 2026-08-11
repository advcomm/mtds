import 'package:sqlite3/sqlite3.dart';

import 'sql_executor.dart';

/// Sqlite3-backed executor for tests and non-Drift hosts.
///
/// Still enforces single-connection writes for that Database instance.
class Sqlite3Executor implements MtdsSqlExecutor {
  Sqlite3Executor(this.db);

  final Database db;

  @override
  Future<T> exclusiveTransaction<T>(
    Future<T> Function(MtdsSqlTxn txn) action,
  ) async {
    db.execute('BEGIN IMMEDIATE');
    final txn = _Sqlite3Txn(db);
    try {
      final result = await action(txn);
      db.execute('COMMIT');
      return result;
    } catch (e) {
      try {
        db.execute('ROLLBACK');
      } catch (_) {}
      rethrow;
    }
  }

  @override
  Future<List<Map<String, Object?>>> select(
    String sql, [
    List<Object?> params = const [],
  ]) async {
    final stmt = db.prepare(sql);
    try {
      final result = stmt.select(params);
      return result
          .map((row) => Map<String, Object?>.from(row))
          .toList(growable: false);
    } finally {
      stmt.dispose();
    }
  }

  @override
  Future<void> execute(String sql, [List<Object?> params = const []]) async {
    if (params.isEmpty) {
      db.execute(sql);
    } else {
      final stmt = db.prepare(sql);
      try {
        stmt.execute(params);
      } finally {
        stmt.dispose();
      }
    }
  }
}

class _Sqlite3Txn implements MtdsSqlTxn {
  _Sqlite3Txn(this.db);
  final Database db;

  @override
  int get lastInsertRowId => db.lastInsertRowId;

  @override
  int get updatedRows => db.updatedRows;

  @override
  Future<List<Map<String, Object?>>> select(
    String sql, [
    List<Object?> params = const [],
  ]) async {
    final stmt = db.prepare(sql);
    try {
      final result = stmt.select(params);
      return result
          .map((row) => Map<String, Object?>.from(row))
          .toList(growable: false);
    } finally {
      stmt.dispose();
    }
  }

  @override
  Future<void> execute(String sql, [List<Object?> params = const []]) async {
    if (params.isEmpty) {
      db.execute(sql);
    } else {
      final stmt = db.prepare(sql);
      try {
        stmt.execute(params);
      } finally {
        stmt.dispose();
      }
    }
  }
}
