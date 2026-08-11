import 'dart:typed_data';

import 'package:meta/meta.dart';
import 'package:mtds_core/mtds_core.dart';

import 'executor/sql_executor.dart';

@immutable
class ReplicaState {
  const ReplicaState({
    required this.replicaId,
    required this.tenantId,
    required this.nextMutationSeq,
    required this.lastCommittedMutationSeq,
    required this.lastEchoedMutationSeq,
    required this.sdkSchemaVersion,
    required this.createdAt,
  });

  final ReplicaId replicaId;
  final String tenantId;
  final int nextMutationSeq;
  final int lastCommittedMutationSeq;
  final int lastEchoedMutationSeq;
  final int sdkSchemaVersion;
  final int createdAt;
}

/// Read replica identity / watermark state.
class ReplicaStore {
  ReplicaStore(this.executor);
  final MtdsSqlExecutor executor;

  Future<ReplicaState?> load() async {
    final rows = await executor.select(
      'SELECT * FROM mtds_replica WHERE singleton = 1',
    );
    if (rows.isEmpty) return null;
    final r = rows.first;
    return ReplicaState(
      replicaId: ReplicaId(
        Uint8List.fromList((r['replica_id'] as List).cast<int>()),
      ),
      tenantId: r['tenant_id'] as String,
      nextMutationSeq: (r['next_mutation_seq'] as num).toInt(),
      lastCommittedMutationSeq:
          (r['last_committed_mutation_seq'] as num).toInt(),
      lastEchoedMutationSeq: (r['last_echoed_mutation_seq'] as num).toInt(),
      sdkSchemaVersion: (r['sdk_schema_version'] as num).toInt(),
      createdAt: (r['created_at'] as num).toInt(),
    );
  }
}
