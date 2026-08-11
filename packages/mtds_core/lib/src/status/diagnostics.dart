import 'package:meta/meta.dart';

import '../identifiers/identifiers.dart';
import 'status.dart';

@immutable
class MtdsTableDiagnostics {
  const MtdsTableDiagnostics({
    required this.tableName,
    required this.schemaHash,
    required this.serverCursor,
    required this.highestNotifiedVersion,
    this.lastSyncAt,
    this.schemaMismatch,
  });

  final String tableName;
  final String schemaHash;
  final int serverCursor;
  final int highestNotifiedVersion;
  final DateTime? lastSyncAt;
  final String? schemaMismatch;

  Map<String, Object?> toJson() => {
        'tableName': tableName,
        'schemaHash': schemaHash,
        'serverCursor': serverCursor,
        'highestNotifiedVersion': highestNotifiedVersion,
        if (lastSyncAt != null) 'lastSyncAt': lastSyncAt!.toIso8601String(),
        if (schemaMismatch != null) 'schemaMismatch': schemaMismatch,
      };
}

/// Diagnostics snapshot — never includes JWT.
@immutable
class MtdsDiagnostics {
  const MtdsDiagnostics({
    required this.replicaId,
    required this.tenantId,
    required this.status,
    required this.discoveryEpoch,
    required this.cdcQueueDepth,
    required this.failedMutationCount,
    required this.tables,
    this.primaryServerId,
    this.secondaryServerId,
    this.primaryConnected = false,
    this.secondaryConnected = false,
    this.lastDiscoveryRefresh,
    this.lastSyncAt,
    this.nextMutationSeq,
    this.lastCommittedMutationSeq,
    this.lastEchoedMutationSeq,
  });

  final ReplicaId replicaId;
  final String tenantId;
  final MtdsStatus status;
  final int discoveryEpoch;
  final String? primaryServerId;
  final String? secondaryServerId;
  final bool primaryConnected;
  final bool secondaryConnected;
  final int cdcQueueDepth;
  final int failedMutationCount;
  final List<MtdsTableDiagnostics> tables;
  final DateTime? lastDiscoveryRefresh;
  final DateTime? lastSyncAt;
  final int? nextMutationSeq;
  final int? lastCommittedMutationSeq;
  final int? lastEchoedMutationSeq;

  Map<String, Object?> toJson() => {
        'replicaId': replicaId.toHex(dashed: true),
        'tenantId': tenantId,
        'status': status.phase.name,
        'discoveryEpoch': discoveryEpoch,
        if (primaryServerId != null) 'primaryServerId': primaryServerId,
        if (secondaryServerId != null) 'secondaryServerId': secondaryServerId,
        'primaryConnected': primaryConnected,
        'secondaryConnected': secondaryConnected,
        'cdcQueueDepth': cdcQueueDepth,
        'failedMutationCount': failedMutationCount,
        'tables': tables.map((t) => t.toJson()).toList(),
        if (lastDiscoveryRefresh != null)
          'lastDiscoveryRefresh': lastDiscoveryRefresh!.toIso8601String(),
        if (lastSyncAt != null) 'lastSyncAt': lastSyncAt!.toIso8601String(),
        if (nextMutationSeq != null) 'nextMutationSeq': nextMutationSeq,
        if (lastCommittedMutationSeq != null)
          'lastCommittedMutationSeq': lastCommittedMutationSeq,
        if (lastEchoedMutationSeq != null)
          'lastEchoedMutationSeq': lastEchoedMutationSeq,
      };
}
