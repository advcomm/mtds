import 'package:mtds_core/mtds_core.dart';

import '../executor/sql_executor.dart';
import 'inbound_apply.dart';
import 'suppress_cdc.dart';

/// Persists opaque subscription cursors atomically with inbound apply.
class MtdsReplicationStateStore {
  MtdsReplicationStateStore(this.executor);

  final MtdsSqlExecutor executor;

  static const String defaultSubscription = kMtdsDefaultSubscriptionId;

  Future<void> ensureProvisioned([MtdsSqlTxn? txn]) async {
    final run = txn == null
        ? (Future<void> Function(MtdsSqlTxn) fn) =>
            executor.exclusiveTransaction(fn)
        : (Future<void> Function(MtdsSqlTxn) fn) => fn(txn);
    await run((t) async {
      await t.execute('''
CREATE TABLE IF NOT EXISTS mtds_replication_state (
  subscription_id TEXT PRIMARY KEY,
  cursor TEXT,
  server_generation INTEGER,
  updated_at INTEGER NOT NULL
)
''');
    });
  }

  Future<MtdsCursor?> readCursor([
    String subscriptionId = defaultSubscription,
  ]) async {
    final rows = await executor.select(
      'SELECT cursor FROM mtds_replication_state WHERE subscription_id = ?',
      [subscriptionId],
    );
    if (rows.isEmpty) return null;
    return MtdsCursor.tryParse(rows.first['cursor'] as String?);
  }

  Future<void> writeCursor({
    required MtdsSqlTxn txn,
    required MtdsCursor cursor,
    int? serverGeneration,
    String subscriptionId = defaultSubscription,
  }) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    await txn.execute(
      '''
INSERT INTO mtds_replication_state(subscription_id, cursor, server_generation, updated_at)
VALUES (?, ?, ?, ?)
ON CONFLICT(subscription_id) DO UPDATE SET
  cursor = excluded.cursor,
  server_generation = excluded.server_generation,
  updated_at = excluded.updated_at
''',
      [subscriptionId, cursor.value, serverGeneration, now],
    );
  }
}

/// Applies complete authoritative transactions and advances the opaque cursor
/// in one SQLite transaction (crash ⇒ full rollback of rows + cursor).
class MtdsV3InboundApply {
  MtdsV3InboundApply(
    this.executor, {
    required this.localReplicaId,
  })  : _legacy = InboundApply(executor, localReplicaId: localReplicaId),
        _state = MtdsReplicationStateStore(executor);

  final MtdsSqlExecutor executor;
  final ReplicaId localReplicaId;
  final InboundApply _legacy;
  final MtdsReplicationStateStore _state;

  /// Apply all operations from [transactions] then store [nextCursor].
  ///
  /// Invariant: cursor C is only durable after all ops covered by C are durable.
  Future<void> applyPullBatch({
    required List<MtdsPullTransaction> transactions,
    required MtdsCursor nextCursor,
    int? serverGeneration,
    String subscriptionId = kMtdsDefaultSubscriptionId,
  }) async {
    final suppress = SuppressCdc(executor);
    await suppress.run((txn) async {
      await _state.ensureProvisioned(txn);
      await txn.execute('PRAGMA defer_foreign_keys = ON');

      for (final tx in transactions) {
        // One server commit = one logical application unit within the batch.
        for (final op in tx.operations) {
          final change = ChangeMessage(
            table: op.table,
            operation: op.operation == 'delete'
                ? MtdsOperation.delete
                : MtdsOperation.upsert,
            key: op.primaryKey,
            serverVersion: ServerVersion(op.mtdsLastModifiedTs),
            originReplicaId: op.origin.replicaId == null
                ? null
                : ReplicaId.fromHex(op.origin.replicaId!),
            originMutationSeq: op.origin.mutationSeq == null
                ? null
                : MutationSeq(op.origin.mutationSeq!),
            row: op.row,
          );
          await _legacy.applyOneInTxn(txn, change);
        }
      }

      await _state.writeCursor(
        txn: txn,
        cursor: nextCursor,
        serverGeneration: serverGeneration,
        subscriptionId: subscriptionId,
      );
    });
  }
}
