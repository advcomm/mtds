import 'package:meta/meta.dart';

import '../../identifiers/identifiers.dart';

/// Server → client notification frames on `/mtds/v2/events` (hints only).
@immutable
sealed class MtdsNotification {
  const MtdsNotification();

  String get type;
  Map<String, Object?> toJson();

  static MtdsNotification fromJson(Map<String, Object?> json) {
    final type = json['type'] as String?;
    return switch (type) {
      'table_advanced' => MtdsTableAdvancedNotification.fromJson(json),
      'database_advanced' => MtdsDatabaseAdvancedNotification.fromJson(json),
      'heartbeat' => MtdsHeartbeatNotification.fromJson(json),
      'token_expiring' => MtdsTokenExpiringNotification.fromJson(json),
      'server_draining' => MtdsServerDrainingNotification.fromJson(json),
      'discovery_stale' => MtdsDiscoveryStaleNotification.fromJson(json),
      'error' => MtdsErrorNotification.fromJson(json),
      _ => throw FormatException('Unknown notification type: $type'),
    };
  }
}

@immutable
class MtdsTableAdvancedNotification extends MtdsNotification {
  const MtdsTableAdvancedNotification({
    required this.table,
    required this.throughVersion,
  });

  factory MtdsTableAdvancedNotification.fromJson(Map<String, Object?> json) {
    return MtdsTableAdvancedNotification(
      table: json['table'] as String,
      throughVersion: ServerVersion.fromJson(json['throughVersion']),
    );
  }

  final String table;
  final ServerVersion throughVersion;

  @override
  String get type => 'table_advanced';

  @override
  Map<String, Object?> toJson() => {
        'type': type,
        'table': table,
        'throughVersion': throughVersion.toJson(),
      };
}

@immutable
class MtdsDatabaseAdvancedNotification extends MtdsNotification {
  const MtdsDatabaseAdvancedNotification({
    required this.throughVersion,
  });

  factory MtdsDatabaseAdvancedNotification.fromJson(Map<String, Object?> json) {
    return MtdsDatabaseAdvancedNotification(
      throughVersion: ServerVersion.fromJson(json['throughVersion']),
    );
  }

  final ServerVersion throughVersion;

  @override
  String get type => 'database_advanced';

  @override
  Map<String, Object?> toJson() => {
        'type': type,
        'throughVersion': throughVersion.toJson(),
      };
}

@immutable
class MtdsHeartbeatNotification extends MtdsNotification {
  const MtdsHeartbeatNotification({
    this.serverVersion,
    this.sentAt,
  });

  factory MtdsHeartbeatNotification.fromJson(Map<String, Object?> json) {
    return MtdsHeartbeatNotification(
      serverVersion: json['serverVersion'] == null
          ? null
          : ServerVersion.fromJson(json['serverVersion']),
      sentAt: json['sentAt'] as String?,
    );
  }

  /// Optional high-water mark — does not advance table cursors.
  final ServerVersion? serverVersion;
  final String? sentAt;

  @override
  String get type => 'heartbeat';

  @override
  Map<String, Object?> toJson() => {
        'type': type,
        if (serverVersion != null) 'serverVersion': serverVersion!.toJson(),
        if (sentAt != null) 'sentAt': sentAt,
      };
}

@immutable
class MtdsTokenExpiringNotification extends MtdsNotification {
  const MtdsTokenExpiringNotification({
    this.expiresAt,
    this.secondsRemaining,
  });

  factory MtdsTokenExpiringNotification.fromJson(Map<String, Object?> json) {
    return MtdsTokenExpiringNotification(
      expiresAt: json['expiresAt'] as String?,
      secondsRemaining: (json['secondsRemaining'] as num?)?.toInt(),
    );
  }

  final String? expiresAt;
  final int? secondsRemaining;

  @override
  String get type => 'token_expiring';

  @override
  Map<String, Object?> toJson() => {
        'type': type,
        if (expiresAt != null) 'expiresAt': expiresAt,
        if (secondsRemaining != null) 'secondsRemaining': secondsRemaining,
      };
}

@immutable
class MtdsServerDrainingNotification extends MtdsNotification {
  const MtdsServerDrainingNotification({
    this.message,
    this.deadline,
  });

  factory MtdsServerDrainingNotification.fromJson(Map<String, Object?> json) {
    return MtdsServerDrainingNotification(
      message: json['message'] as String?,
      deadline: json['deadline'] as String?,
    );
  }

  final String? message;
  final String? deadline;

  @override
  String get type => 'server_draining';

  @override
  Map<String, Object?> toJson() => {
        'type': type,
        if (message != null) 'message': message,
        if (deadline != null) 'deadline': deadline,
      };
}

@immutable
class MtdsDiscoveryStaleNotification extends MtdsNotification {
  const MtdsDiscoveryStaleNotification({
    this.epoch,
    this.message,
  });

  factory MtdsDiscoveryStaleNotification.fromJson(Map<String, Object?> json) {
    return MtdsDiscoveryStaleNotification(
      epoch: (json['epoch'] as num?)?.toInt(),
      message: json['message'] as String?,
    );
  }

  final int? epoch;
  final String? message;

  @override
  String get type => 'discovery_stale';

  @override
  Map<String, Object?> toJson() => {
        'type': type,
        if (epoch != null) 'epoch': epoch,
        if (message != null) 'message': message,
      };
}

@immutable
class MtdsErrorNotification extends MtdsNotification {
  const MtdsErrorNotification({
    required this.code,
    required this.message,
    this.fatal = false,
    this.details,
  });

  factory MtdsErrorNotification.fromJson(Map<String, Object?> json) {
    return MtdsErrorNotification(
      code: json['code'] as String,
      message: json['message'] as String,
      fatal: json['fatal'] as bool? ?? false,
      details: json['details'] == null
          ? null
          : Map<String, Object?>.from(json['details'] as Map),
    );
  }

  final String code;
  final String message;
  final bool fatal;
  final Map<String, Object?>? details;

  @override
  String get type => 'error';

  @override
  Map<String, Object?> toJson() => {
        'type': type,
        'code': code,
        'message': message,
        'fatal': fatal,
        if (details != null) 'details': details,
      };
}
