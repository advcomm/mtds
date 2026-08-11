import 'package:drift/drift.dart';
import 'package:mtds_sqlite/mtds_sqlite.dart';

/// Adapts an already-open Drift [GeneratedDatabase] / [QueryExecutor] as the
/// single MTDS writer. Never opens another SQLite connection.
class DriftMtdsSqlExecutor implements MtdsSqlExecutor {
  DriftMtdsSqlExecutor(this.database);

  /// Prefer passing the live Drift database so MTDS shares its write lock.
  final GeneratedDatabase database;

  QueryExecutor get _executor => database.executor;

  @override
  Future<T> exclusiveTransaction<T>(
    Future<T> Function(MtdsSqlTxn txn) action,
  ) {
    return database.transaction(() async {
      final txn = _DriftTxn(database);
      return action(txn);
    });
  }

  @override
  Future<List<Map<String, Object?>>> select(
    String sql, [
    List<Object?> params = const [],
  ]) async {
    final result = await _executor.runSelect(sql, params);
    return result
        .map((row) => Map<String, Object?>.from(row))
        .toList(growable: false);
  }

  @override
  Future<void> execute(String sql, [List<Object?> params = const []]) async {
    await _executor.runCustom(sql, params);
  }
}

class _DriftTxn implements MtdsSqlTxn {
  _DriftTxn(this.database);
  final GeneratedDatabase database;

  int _lastInsert = 0;
  int _updated = 0;

  @override
  int get lastInsertRowId => _lastInsert;

  @override
  int get updatedRows => _updated;

  @override
  Future<List<Map<String, Object?>>> select(
    String sql, [
    List<Object?> params = const [],
  ]) async {
    final result = await database.executor.runSelect(sql, params);
    return result
        .map((row) => Map<String, Object?>.from(row))
        .toList(growable: false);
  }

  @override
  Future<void> execute(String sql, [List<Object?> params = const []]) async {
    // Prefer insert/update helpers when possible; custom covers DDL/DML.
    if (_isSelect(sql)) {
      await database.executor.runSelect(sql, params);
      return;
    }
    _updated = await database.executor.runCustom(sql, params).then((_) {
      // drift runCustom returns void; approximate updated rows as unknown.
      return 0;
    });
    // best-effort last insert id via sqlite function on same connection
    try {
      final rows =
          await database.executor.runSelect('SELECT last_insert_rowid() AS id', []);
      if (rows.isNotEmpty) {
        _lastInsert = (rows.first['id'] as num?)?.toInt() ?? _lastInsert;
      }
    } catch (_) {}
  }

  bool _isSelect(String sql) {
    final t = sql.trimLeft().toUpperCase();
    return t.startsWith('SELECT') || t.startsWith('PRAGMA');
  }
}
