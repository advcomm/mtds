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

/// Per-server transport session diagnostics (no credentials).
@immutable
class MtdsSessionDiagnostics {
  const MtdsSessionDiagnostics({
    required this.serverId,
    this.transportId,
    this.connected = false,
    this.eventStreamHealthy = false,
    this.lastHeartbeat,
    this.activeSyncStreams = 0,
  });

  final String serverId;
  final String? transportId;
  final bool connected;
  final bool eventStreamHealthy;
  final DateTime? lastHeartbeat;
  final int activeSyncStreams;

  Map<String, Object?> toJson() => {
        'serverId': serverId,
        if (transportId != null) 'transportId': transportId,
        'connected': connected,
        'eventStreamHealthy': eventStreamHealthy,
        if (lastHeartbeat != null)
          'lastHeartbeat': lastHeartbeat!.toIso8601String(),
        'activeSyncStreams': activeSyncStreams,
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
    this.clientState = const MtdsClientState(),
    this.primarySession,
    this.secondarySession,
    this.http3Supported = false,
    this.http3Active = false,
    this.httpFallbackReason,
    this.bytesSent = 0,
    this.bytesReceived = 0,
    this.failoverCount = 0,
    this.activeSyncStreams = 0,
    this.lastHeartbeat,
    this.transportByServer = const {},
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

  /// Structured V2 flags.
  final MtdsClientState clientState;

  final MtdsSessionDiagnostics? primarySession;
  final MtdsSessionDiagnostics? secondarySession;

  final bool http3Supported;
  final bool http3Active;
  final String? httpFallbackReason;
  final int bytesSent;
  final int bytesReceived;
  final int failoverCount;
  final int activeSyncStreams;
  final DateTime? lastHeartbeat;

  /// Transport id used per server id (e.g. mtds-http3-v2).
  final Map<String, String> transportByServer;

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
        'clientState': clientState.toJson(),
        if (primarySession != null) 'primarySession': primarySession!.toJson(),
        if (secondarySession != null)
          'secondarySession': secondarySession!.toJson(),
        'http3Supported': http3Supported,
        'http3Active': http3Active,
        if (httpFallbackReason != null) 'httpFallbackReason': httpFallbackReason,
        'bytesSent': bytesSent,
        'bytesReceived': bytesReceived,
        'failoverCount': failoverCount,
        'activeSyncStreams': activeSyncStreams,
        if (lastHeartbeat != null)
          'lastHeartbeat': lastHeartbeat!.toIso8601String(),
        if (transportByServer.isNotEmpty) 'transportByServer': transportByServer,
      };
}
