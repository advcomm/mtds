import 'dart:convert';
import 'dart:typed_data';

import 'package:meta/meta.dart';
import 'package:mtds_core/mtds_core.dart';

import '../executor/sql_executor.dart';

@immutable
class CdcOutboxRow {
  const CdcOutboxRow({
    required this.mutationSeq,
    required this.tableName,
    required this.rowKey,
    required this.operation,
    required this.baseVersion,
    required this.state,
    required this.retryCount,
    required this.createdAt,
    this.transactionId,
    this.payload,
    this.lastError,
  });

  final MutationSeq mutationSeq;
  final int? transactionId;
  final String tableName;
  final Uint8List rowKey;
  final CdcOperation operation;
  final ServerVersion baseVersion;
  final Uint8List? payload;
  final CdcMutationState state;
  final int retryCount;
  final String? lastError;
  final int createdAt;

  Map<String, Object?>? get payloadMap {
    if (payload == null) return null;
    final decoded = jsonDecode(utf8.decode(payload!));
    if (decoded is Map) return Map<String, Object?>.from(decoded);
    return null;
  }

  Map<String, Object?> get rowKeyMap => decodeRowKey(rowKey);

  MutationMessage toMutationMessage({
    required ReplicaId replicaId,
    String? schemaHash,
  }) {
    final payloadMap = this.payloadMap;
    final key = Map<String, Object?>.from(rowKeyMap);
    Map<String, Object?>? wirePayload;
    if (payloadMap != null) {
      wirePayload = {
        for (final e in payloadMap.entries)
          if (!_isMetadataOrInternal(e.key)) e.key: e.value,
      };
    }
    return MutationMessage(
      replicaId: replicaId,
      mutationSeq: mutationSeq,
      table: tableName,
      operation: operation == CdcOperation.delete
          ? MtdsOperation.delete
          : MtdsOperation.upsert,
      key: key,
      baseVersion: baseVersion,
      payload: wirePayload,
      transactionId: transactionId,
      schemaHash: schemaHash,
    );
  }

  static bool _isMetadataOrInternal(String key) {
    return key.startsWith('mtds_') || key == 'tenant_id';
  }

  static CdcOutboxRow fromRow(Map<String, Object?> row) {
    final keyBytes = row['row_key'];
    final payloadBytes = row['payload'];
    return CdcOutboxRow(
      mutationSeq: MutationSeq((row['mutation_seq'] as num).toInt()),
      transactionId: (row['transaction_id'] as num?)?.toInt(),
      tableName: row['table_name'] as String,
      rowKey: Uint8List.fromList((keyBytes as List).cast<int>()),
      operation: CdcOperation.fromCode((row['operation'] as num).toInt()),
      baseVersion: ServerVersion((row['base_version'] as num).toInt()),
      payload: payloadBytes == null
          ? null
          : Uint8List.fromList((payloadBytes as List).cast<int>()),
      state: CdcMutationState.fromCode((row['state'] as num).toInt()),
      retryCount: (row['retry_count'] as num?)?.toInt() ?? 0,
      lastError: row['last_error'] as String?,
      createdAt: (row['created_at'] as num).toInt(),
    );
  }
}

/// CDC outbox drain and state transitions.
class CdcOutbox {
  CdcOutbox(this.executor);

  final MtdsSqlExecutor executor;

  /// Pending/sent (for retry) mutations ordered by mutation_seq.
  Future<List<CdcOutboxRow>> drainBatch({
    int limit = 50,
    bool includeSent = true,
  }) async {
    final states = includeSent
        ? [CdcMutationState.pending.code, CdcMutationState.sent.code]
        : [CdcMutationState.pending.code];
    final placeholders = List.filled(states.length, '?').join(',');
    final rows = await executor.select(
      '''
SELECT * FROM mtds_cdc
WHERE state IN ($placeholders)
ORDER BY mutation_seq ASC
LIMIT ?
''',
      [...states, limit],
    );
    return rows.map(CdcOutboxRow.fromRow).toList();
  }

  Future<void> markSent(Iterable<MutationSeq> seqs) async {
    await _setState(seqs, CdcMutationState.sent);
  }

  Future<void> markCommitted(
    MutationSeq seq, {
    ServerVersion? serverVersion,
  }) async {
    await executor.exclusiveTransaction((txn) async {
      await txn.execute(
        '''
UPDATE mtds_cdc SET state = ?, last_error = NULL
WHERE mutation_seq = ?
''',
        [CdcMutationState.committed.code, seq.value],
      );
      await txn.execute(
        '''
UPDATE mtds_replica
SET last_committed_mutation_seq = MAX(last_committed_mutation_seq, ?)
WHERE singleton = 1
''',
        [seq.value],
      );
    });
  }

  Future<void> markReplicated(MutationSeq seq) async {
    await executor.exclusiveTransaction((txn) async {
      await txn.execute(
        '''
UPDATE mtds_cdc SET state = ?
WHERE mutation_seq = ?
''',
        [CdcMutationState.replicated.code, seq.value],
      );
      await txn.execute(
        '''
UPDATE mtds_replica
SET last_echoed_mutation_seq = MAX(last_echoed_mutation_seq, ?)
WHERE singleton = 1
''',
        [seq.value],
      );
    });
  }

  Future<void> markFailed(
    MutationSeq seq, {
    required String error,
    bool conflict = false,
  }) async {
    await executor.execute(
      '''
UPDATE mtds_cdc
SET state = ?, last_error = ?, retry_count = retry_count + 1
WHERE mutation_seq = ?
''',
      [
        conflict
            ? CdcMutationState.conflict.code
            : CdcMutationState.failed.code,
        error,
        seq.value,
      ],
    );
  }

  Future<void> retryFailed({int? mutationSeq}) async {
    if (mutationSeq != null) {
      await executor.execute(
        '''
UPDATE mtds_cdc SET state = ?, last_error = NULL
WHERE mutation_seq = ? AND state IN (?, ?)
''',
        [
          CdcMutationState.pending.code,
          mutationSeq,
          CdcMutationState.failed.code,
          CdcMutationState.conflict.code,
        ],
      );
    } else {
      await executor.execute(
        '''
UPDATE mtds_cdc SET state = ?, last_error = NULL
WHERE state IN (?, ?)
''',
        [
          CdcMutationState.pending.code,
          CdcMutationState.failed.code,
          CdcMutationState.conflict.code,
        ],
      );
    }
  }

  Future<int> queueDepth() async {
    final rows = await executor.select(
      '''
SELECT COUNT(*) AS c FROM mtds_cdc
WHERE state IN (?, ?, ?)
''',
      [
        CdcMutationState.pending.code,
        CdcMutationState.sent.code,
        CdcMutationState.committed.code,
      ],
    );
    return (rows.first['c'] as num).toInt();
  }

  Future<int> failedCount() async {
    final rows = await executor.select(
      '''
SELECT COUNT(*) AS c FROM mtds_cdc
WHERE state IN (?, ?)
''',
      [CdcMutationState.failed.code, CdcMutationState.conflict.code],
    );
    return (rows.first['c'] as num).toInt();
  }

  Future<void> purgeReplicated({int keepLast = 100}) async {
    await executor.execute(
      '''
DELETE FROM mtds_cdc
WHERE state = ?
  AND mutation_seq < (
    SELECT COALESCE(MAX(mutation_seq), 0) - ? FROM mtds_cdc WHERE state = ?
  )
''',
      [
        CdcMutationState.replicated.code,
        keepLast,
        CdcMutationState.replicated.code,
      ],
    );
  }

  Future<void> _setState(
    Iterable<MutationSeq> seqs,
    CdcMutationState state,
  ) async {
    final list = seqs.toList();
    if (list.isEmpty) return;
    await executor.exclusiveTransaction((txn) async {
      for (final seq in list) {
        await txn.execute(
          'UPDATE mtds_cdc SET state = ? WHERE mutation_seq = ?',
          [state.code, seq.value],
        );
      }
    });
  }
}
