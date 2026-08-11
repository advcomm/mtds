import 'package:meta/meta.dart';

/// Transaction handle exposed during exclusive writes.
abstract interface class MtdsSqlTxn {
  Future<List<Map<String, Object?>>> select(
    String sql, [
    List<Object?> params = const [],
  ]);

  Future<void> execute(String sql, [List<Object?> params = const []]);

  /// Last insert rowid within this transaction connection.
  int get lastInsertRowId;

  /// Rows affected by the last execute.
  int get updatedRows;
}

/// Abstract SQL executor so Drift can supply the single writer.
///
/// MTDS must never open a second writable SQLite connection.
abstract class MtdsSqlExecutor {
  Future<T> exclusiveTransaction<T>(
    Future<T> Function(MtdsSqlTxn txn) action,
  );

  Future<List<Map<String, Object?>>> select(
    String sql, [
    List<Object?> params = const [],
  ]);

  Future<void> execute(String sql, [List<Object?> params = const []]);
}

/// Simple in-memory / helper row converters.
@immutable
class SqlRow {
  const SqlRow(this.values);
  final Map<String, Object?> values;

  Object? operator [](String key) => values[key];
}
