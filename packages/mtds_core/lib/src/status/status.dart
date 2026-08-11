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
