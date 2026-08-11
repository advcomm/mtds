import '../executor/sql_executor.dart';

/// Wraps inbound apply so CDC triggers are suppressed.
///
/// Critical invariant: `suppress_cdc` is always reset on `finally`, even when
/// [action] throws — and the reset + action share one exclusive transaction so
/// a failed apply never commits with suppress_cdc=1.
class SuppressCdc {
  SuppressCdc(this.executor);

  final MtdsSqlExecutor executor;

  Future<T> run<T>(Future<T> Function(MtdsSqlTxn txn) action) {
    return executor.exclusiveTransaction((txn) async {
      await txn.execute(
        'UPDATE mtds_runtime_state SET suppress_cdc = 1 WHERE singleton = 1',
      );
      try {
        final result = await action(txn);
        return result;
      } finally {
        // Always clear before the transaction commits/rolls back path ends.
        // If action threw, the outer exclusiveTransaction ROLLBACKs — then
        // suppress_cdc never committed as 1. If action succeeded, we clear
        // within the same txn before COMMIT.
        await txn.execute(
          'UPDATE mtds_runtime_state SET suppress_cdc = 0 WHERE singleton = 1',
        );
      }
    });
  }

  /// Read current suppress flag (diagnostics / tests).
  Future<int> currentFlag() async {
    final rows = await executor.select(
      'SELECT suppress_cdc FROM mtds_runtime_state WHERE singleton = 1',
    );
    if (rows.isEmpty) return 0;
    return (rows.first['suppress_cdc'] as num?)?.toInt() ?? 0;
  }
}
