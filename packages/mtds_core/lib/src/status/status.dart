import 'package:meta/meta.dart';

/// High-level client lifecycle / sync status.
enum MtdsStatusPhase {
  stopped,
  initializing,
  offline,
  connecting,
  degradedOneServer,
  connected,
  syncing,
  error,
}

@immutable
class MtdsStatus {
  const MtdsStatus({
    required this.phase,
    this.message,
    this.primaryConnected = false,
    this.secondaryConnected = false,
    this.activeServerId,
    this.errorCode,
  });

  final MtdsStatusPhase phase;
  final String? message;
  final bool primaryConnected;
  final bool secondaryConnected;
  final String? activeServerId;
  final String? errorCode;

  MtdsStatus copyWith({
    MtdsStatusPhase? phase,
    String? message,
    bool? primaryConnected,
    bool? secondaryConnected,
    String? activeServerId,
    String? errorCode,
  }) {
    return MtdsStatus(
      phase: phase ?? this.phase,
      message: message ?? this.message,
      primaryConnected: primaryConnected ?? this.primaryConnected,
      secondaryConnected: secondaryConnected ?? this.secondaryConnected,
      activeServerId: activeServerId ?? this.activeServerId,
      errorCode: errorCode ?? this.errorCode,
    );
  }

  @override
  String toString() =>
      'MtdsStatus($phase, primary=$primaryConnected, secondary=$secondaryConnected'
      '${activeServerId != null ? ", active=$activeServerId" : ""}'
      '${message != null ? ", message=$message" : ""})';
}

/// Structured V2 client state flags (prefer over overloading [MtdsStatusPhase]).
@immutable
class MtdsClientState {
  const MtdsClientState({
    this.connectedHttp3 = false,
    this.connectedHttp2 = false,
    this.fallbackWebSocket = false,
    this.degradedOneServer = false,
    this.syncing = false,
    this.offline = false,
    this.authRequired = false,
    this.schemaMismatch = false,
  });

  final bool connectedHttp3;
  final bool connectedHttp2;
  final bool fallbackWebSocket;
  final bool degradedOneServer;
  final bool syncing;
  final bool offline;
  final bool authRequired;
  final bool schemaMismatch;

  MtdsClientState copyWith({
    bool? connectedHttp3,
    bool? connectedHttp2,
    bool? fallbackWebSocket,
    bool? degradedOneServer,
    bool? syncing,
    bool? offline,
    bool? authRequired,
    bool? schemaMismatch,
  }) {
    return MtdsClientState(
      connectedHttp3: connectedHttp3 ?? this.connectedHttp3,
      connectedHttp2: connectedHttp2 ?? this.connectedHttp2,
      fallbackWebSocket: fallbackWebSocket ?? this.fallbackWebSocket,
      degradedOneServer: degradedOneServer ?? this.degradedOneServer,
      syncing: syncing ?? this.syncing,
      offline: offline ?? this.offline,
      authRequired: authRequired ?? this.authRequired,
      schemaMismatch: schemaMismatch ?? this.schemaMismatch,
    );
  }

  Map<String, Object?> toJson() => {
        'connectedHttp3': connectedHttp3,
        'connectedHttp2': connectedHttp2,
        'fallbackWebSocket': fallbackWebSocket,
        'degradedOneServer': degradedOneServer,
        'syncing': syncing,
        'offline': offline,
        'authRequired': authRequired,
        'schemaMismatch': schemaMismatch,
      };
}
