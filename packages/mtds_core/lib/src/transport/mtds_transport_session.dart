import 'package:meta/meta.dart';

import '../protocol/v2/mutations.dart';
import '../protocol/v2/notifications.dart';
import '../protocol/v2/snapshot.dart';
import '../protocol/v2/sync.dart';
import '../protocol/v2/version.dart';
import '../protocol/v3/pull.dart';
import 'mtds_transport.dart';

export 'mtds_transport.dart' show MtdsTransport, MtdsTransportFactory;

/// Connection options for session-based V2 transports.
@immutable
class MtdsConnectOptions {
  const MtdsConnectOptions({
    required this.url,
    required this.token,
    required this.replicaId,
    required this.tid,
    required this.discoveryEpoch,
    this.serverId,
    this.role = MtdsConnectionRole.primary,
    this.clientSdkVersion = '0.1.0',
    this.connectTimeout = const Duration(seconds: 15),
    this.protocolVersion = kMtdsProtocolVersionV2,
    this.preferredTransports = kMtdsDefaultPreferredTransports,
  });

  final Uri url;
  final String token;
  final String replicaId;
  final String tid;
  final int discoveryEpoch;
  final String? serverId;
  final MtdsConnectionRole role;
  final String clientSdkVersion;
  final Duration connectTimeout;
  final int protocolVersion;
  final List<String> preferredTransports;

  /// Convert to V1 connection options for WebSocket adapters.
  MtdsConnectionOptions toConnectionOptions({
    MtdsAuthMode authMode = MtdsAuthMode.queryParam,
  }) {
    return MtdsConnectionOptions(
      url: url,
      token: token,
      replicaId: replicaId,
      tid: tid,
      discoveryEpoch: discoveryEpoch,
      serverId: serverId,
      role: role,
      authMode: authMode,
      clientSdkVersion: clientSdkVersion,
      connectTimeout: connectTimeout,
    );
  }
}

/// Factory that opens a durable [MtdsTransportSession].
abstract interface class MtdsSessionTransport {
  Future<MtdsTransportSession> connect(MtdsConnectOptions options);
}

typedef MtdsSessionTransportFactory = MtdsSessionTransport Function();

/// Session-oriented transport used by HTTP V2/V3 (and WebSocket adapters).
///
/// Replication talks only to this abstraction — never to HTTP or WebSocket
/// specifics.
abstract interface class MtdsTransportSession {
  Stream<MtdsNotification> get notifications;

  Future<List<MtdsMutationResult>> submitMutations(List<MtdsMutation> mutations);

  Stream<MtdsRemoteChange> syncTable(MtdsSyncRequest request);

  Stream<MtdsSnapshotChunk> snapshot(MtdsSnapshotRequest request);

  Future<MtdsMutationStatus> mutationStatus(MtdsMutationIdentity mutation);

  /// V3 opaque-cursor pull. Throws [UnsupportedError] on transports without v3.
  Future<MtdsPullResponse> pullV3(MtdsPullRequest request);

  /// V3 multi-table snapshot + continuation cursor.
  Future<Map<String, Object?>> snapshotV3({
    String subscriptionId = 'default',
    List<String>? tables,
  });

  Future<void> close();

  /// e.g. `mtds-http3-v2`, `mtds-http2-v2`, `mtds-websocket-v1`.
  String get transportId;

  bool get isConnected;
}
