import 'dart:typed_data';

import 'package:mtds_core/mtds_core.dart';

import '../executor/sql_executor.dart';
import 'outbox.dart';

/// Conservative pre-send compaction of consecutive PENDING UPSERTs for the
/// same row_key: keeps the latest payload and drops superseded pending rows.
///
/// Never compact SENT/COMMITTED/REPLICATED rows. Never reorder mutation_seq
/// relative to other tables/keys beyond dropping superseded PENDING upserts.
class CdcCompactor {
  CdcCompactor(this.executor);

  final MtdsSqlExecutor executor;

  Future<int> compactPendingUpserts() async {
    final pending = await executor.select(
      '''
SELECT mutation_seq, table_name, row_key, operation, state
FROM mtds_cdc
WHERE state = ?
ORDER BY mutation_seq ASC
''',
      [CdcMutationState.pending.code],
    );

    if (pending.length < 2) return 0;

    // Walk in order; for identical (table,row_key) UPSERT streaks, keep last.
    final toDelete = <int>[];
    final lastUpsertSeqByKey = <String, int>{};

    for (final row in pending) {
      final op = CdcOperation.fromCode((row['operation'] as num).toInt());
      final seq = (row['mutation_seq'] as num).toInt();
      final table = row['table_name'] as String;
      final keyBytes = Uint8List.fromList((row['row_key'] as List).cast<int>());
      final keyId = '$table|${String.fromCharCodes(keyBytes)}';

      if (op == CdcOperation.delete) {
        // Deletes break UPSERT compaction for this key.
        lastUpsertSeqByKey.remove(keyId);
        continue;
      }
      if (op != CdcOperation.upsert &&
          op != CdcOperation.insert &&
          op != CdcOperation.update) {
        continue;
      }

      final prev = lastUpsertSeqByKey[keyId];
      if (prev != null) {
        toDelete.add(prev);
      }
      lastUpsertSeqByKey[keyId] = seq;
    }

    if (toDelete.isEmpty) return 0;

    await executor.exclusiveTransaction((txn) async {
      for (final seq in toDelete) {
        // Only delete if still PENDING (conservative).
        await txn.execute(
          'DELETE FROM mtds_cdc WHERE mutation_seq = ? AND state = ?',
          [seq, CdcMutationState.pending.code],
        );
      }
    });
    return toDelete.length;
  }
}

/// Expose outbox row type via compaction module for convenience.
typedef CompactableOutboxRow = CdcOutboxRow;
