import 'package:meta/meta.dart';

import '../protocol/messages.dart';

/// Connection options supplied to a transport implementation.
@immutable
class MtdsConnectionOptions {
  const MtdsConnectionOptions({
    required this.url,
    required this.token,
    required this.replicaId,
    required this.tid,
    required this.discoveryEpoch,
    this.serverId,
    this.role = MtdsConnectionRole.primary,
    this.authMode = MtdsAuthMode.queryParam,
    this.clientSdkVersion = '0.1.0',
    this.connectTimeout = const Duration(seconds: 15),
  });

  final Uri url;
  final String token;
  final String replicaId;
  final String tid;
  final int discoveryEpoch;
  final String? serverId;
  final MtdsConnectionRole role;
  final MtdsAuthMode authMode;
  final String clientSdkVersion;
  final Duration connectTimeout;
}

enum MtdsConnectionRole { primary, secondary }

/// How JWT is delivered to the server.
enum MtdsAuthMode {
  /// `?access_token=` query parameter (default for V1).
  queryParam,

  /// Authenticate via `hello` / `auth_refresh` after connect.
  helloMessage,
}

/// Transport abstraction — replication must not depend on WebSocket specifics.
abstract interface class MtdsTransport {
  Future<void> connect(MtdsConnectionOptions options);

  Stream<MtdsServerMessage> get messages;

  Future<void> send(MtdsClientMessage message);

  Future<void> close();

  bool get isConnected;
}

/// Factory for creating transport instances (primary/secondary).
typedef MtdsTransportFactory = MtdsTransport Function();
