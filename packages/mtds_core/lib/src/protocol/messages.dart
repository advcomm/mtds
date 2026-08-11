import 'package:meta/meta.dart';

import '../cdc/mutation_state.dart';
import '../identifiers/identifiers.dart';
import 'operations.dart';

/// Current protocol version for MTDS WebSocket JSON protocol.
const int kMtdsProtocolVersion = 1;

/// Client → server messages.
@immutable
sealed class MtdsClientMessage {
  const MtdsClientMessage();

  String get type;
  Map<String, Object?> toJson();

  static MtdsClientMessage fromJson(Map<String, Object?> json) {
    final type = json['type'] as String?;
    return switch (type) {
      'hello' => HelloMessage.fromJson(json),
      'auth_refresh' => AuthRefreshMessage.fromJson(json),
      'mutation' => MutationMessage.fromJson(json),
      'sync_request' => SyncRequestMessage.fromJson(json),
      'snapshot_request' => SnapshotRequestMessage.fromJson(json),
      'ping' => PingMessage.fromJson(json),
      _ => throw FormatException('Unknown client message type: $type'),
    };
  }
}

/// Server → client messages.
@immutable
sealed class MtdsServerMessage {
  const MtdsServerMessage();

  String get type;
  Map<String, Object?> toJson();

  static MtdsServerMessage fromJson(Map<String, Object?> json) {
    final type = json['type'] as String?;
    return switch (type) {
      'hello_ack' => HelloAckMessage.fromJson(json),
      'mutation_ack' => MutationAckMessage.fromJson(json),
      'table_advanced' => TableAdvancedMessage.fromJson(json),
      'change' => ChangeMessage.fromJson(json),
      'change_batch' => ChangeBatchMessage.fromJson(json),
      'sync_complete' => SyncCompleteMessage.fromJson(json),
      'snapshot_begin' => SnapshotBeginMessage.fromJson(json),
      'snapshot_batch' => SnapshotBatchMessage.fromJson(json),
      'snapshot_end' => SnapshotEndMessage.fromJson(json),
      'error' => ErrorMessage.fromJson(json),
      'pong' => PongMessage.fromJson(json),
      'ping' => PingMessage.fromJson(json),
      _ => throw FormatException('Unknown server message type: $type'),
    };
  }
}

@immutable
class HelloMessage extends MtdsClientMessage {
  const HelloMessage({
    required this.replicaId,
    required this.tid,
    required this.discoveryEpoch,
    this.protocolVersion = kMtdsProtocolVersion,
    this.clientSdkVersion = '0.1.0',
  });

  factory HelloMessage.fromJson(Map<String, Object?> json) {
    return HelloMessage(
      protocolVersion: (json['protocolVersion'] as num?)?.toInt() ??
          kMtdsProtocolVersion,
      replicaId: ReplicaId.fromJson(json['replicaId']),
      tid: json['tid'] as String,
      discoveryEpoch: (json['discoveryEpoch'] as num).toInt(),
      clientSdkVersion: json['clientSdkVersion'] as String? ?? '0.1.0',
    );
  }

  final int protocolVersion;
  final ReplicaId replicaId;
  final String tid;
  final int discoveryEpoch;
  final String clientSdkVersion;

  @override
  String get type => 'hello';

  @override
  Map<String, Object?> toJson() => {
        'type': type,
        'protocolVersion': protocolVersion,
        'replicaId': replicaId.toJson(),
        'tid': tid,
        'discoveryEpoch': discoveryEpoch,
        'clientSdkVersion': clientSdkVersion,
      };
}

@immutable
class HelloAckMessage extends MtdsServerMessage {
  const HelloAckMessage({
    required this.protocolVersion,
    required this.serverId,
    required this.capabilities,
    this.sessionId,
    this.tid,
    this.schemaHashes = const {},
  });

  factory HelloAckMessage.fromJson(Map<String, Object?> json) {
    final rawHashes = json['schemaHashes'];
    return HelloAckMessage(
      protocolVersion: (json['protocolVersion'] as num).toInt(),
      serverId: json['serverId'] as String,
      sessionId: json['sessionId'] as String?,
      tid: json['tid'] as String?,
      schemaHashes: rawHashes is Map
          ? Map<String, String>.from(
              rawHashes.map((k, v) => MapEntry(k.toString(), v.toString())),
            )
          : const {},
      capabilities: Map<String, Object?>.from(
        (json['capabilities'] as Map?)?.cast<String, Object?>() ?? const {},
      ),
    );
  }

  final int protocolVersion;
  final String serverId;
  final String? sessionId;
  final String? tid;
  final Map<String, String> schemaHashes;
  final Map<String, Object?> capabilities;

  @override
  String get type => 'hello_ack';

  @override
  Map<String, Object?> toJson() => {
        'type': type,
        'protocolVersion': protocolVersion,
        'serverId': serverId,
        if (sessionId != null) 'sessionId': sessionId,
        if (tid != null) 'tid': tid,
        'schemaHashes': schemaHashes,
        'capabilities': capabilities,
      };
}

@immutable
class AuthRefreshMessage extends MtdsClientMessage {
  const AuthRefreshMessage({required this.token});

  factory AuthRefreshMessage.fromJson(Map<String, Object?> json) {
    return AuthRefreshMessage(token: json['token'] as String);
  }

  /// JWT — not persisted; only sent on the wire.
  final String token;

  @override
  String get type => 'auth_refresh';

  @override
  Map<String, Object?> toJson() => {
        'type': type,
        'token': token,
      };
}

@immutable
class MutationMessage extends MtdsClientMessage {
  const MutationMessage({
    required this.replicaId,
    required this.mutationSeq,
    required this.table,
    required this.operation,
    required this.key,
    required this.baseVersion,
    this.payload,
    this.transactionId,
    this.schemaHash,
  });

  factory MutationMessage.fromJson(Map<String, Object?> json) {
    return MutationMessage(
      replicaId: ReplicaId.fromJson(json['replicaId']),
      mutationSeq: MutationSeq.fromJson(json['mutationSeq']),
      table: json['table'] as String,
      operation: MtdsOperation.parse(json['operation'] as String),
      key: Map<String, Object?>.from(json['key'] as Map),
      baseVersion: ServerVersion.fromJson(json['baseVersion']),
      payload: json['payload'] == null
          ? null
          : Map<String, Object?>.from(json['payload'] as Map),
      transactionId: (json['transactionId'] as num?)?.toInt(),
      schemaHash: json['schemaHash'] as String?,
    );
  }

  final ReplicaId replicaId;
  final MutationSeq mutationSeq;
  final String table;
  final MtdsOperation operation;
  final Map<String, Object?> key;
  final ServerVersion baseVersion;
  final Map<String, Object?>? payload;
  final int? transactionId;
  final String? schemaHash;

  @override
  String get type => 'mutation';

  @override
  Map<String, Object?> toJson() => {
        'type': type,
        'replicaId': replicaId.toJson(),
        'mutationSeq': mutationSeq.toJson(),
        'table': table,
        'operation': operation.wire,
        'key': key,
        'baseVersion': baseVersion.toJson(),
        if (payload != null) 'payload': payload,
        if (transactionId != null) 'transactionId': transactionId,
        if (schemaHash != null) 'schemaHash': schemaHash,
      };
}

@immutable
class MutationAckMessage extends MtdsServerMessage {
  const MutationAckMessage({
    required this.replicaId,
    required this.mutationSeq,
    required this.status,
    this.serverVersion,
    this.errorCode,
    this.errorMessage,
    this.resultPayload,
  });

  factory MutationAckMessage.fromJson(Map<String, Object?> json) {
    final row = json['row'] ?? json['resultPayload'];
    return MutationAckMessage(
      replicaId: ReplicaId.fromJson(json['replicaId']),
      mutationSeq: MutationSeq.fromJson(json['mutationSeq']),
      status: json['status'] as String,
      serverVersion: json['serverVersion'] == null
          ? null
          : ServerVersion.fromJson(json['serverVersion']),
      errorCode: (json['errorCode'] ?? json['code']) as String?,
      errorMessage: (json['errorMessage'] ?? json['message']) as String?,
      resultPayload: row == null
          ? null
          : Map<String, Object?>.from(row as Map),
    );
  }

  final ReplicaId replicaId;
  final MutationSeq mutationSeq;
  final String status; // committed | conflict | failed | duplicate
  final ServerVersion? serverVersion;
  final String? errorCode;
  final String? errorMessage;
  final Map<String, Object?>? resultPayload;

  bool get isSuccess => status == 'committed' || status == 'duplicate';

  @override
  String get type => 'mutation_ack';

  @override
  Map<String, Object?> toJson() => {
        'type': type,
        'replicaId': replicaId.toJson(),
        'mutationSeq': mutationSeq.toJson(),
        'status': status,
        if (serverVersion != null) 'serverVersion': serverVersion!.toJson(),
        if (errorCode != null) 'errorCode': errorCode,
        if (errorMessage != null) 'errorMessage': errorMessage,
        if (resultPayload != null) 'resultPayload': resultPayload,
      };
}

@immutable
class TableAdvancedMessage extends MtdsServerMessage {
  const TableAdvancedMessage({
    required this.table,
    required this.throughVersion,
  });

  factory TableAdvancedMessage.fromJson(Map<String, Object?> json) {
    return TableAdvancedMessage(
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
class SyncRequestMessage extends MtdsClientMessage {
  const SyncRequestMessage({
    required this.table,
    required this.cursor,
    this.limit,
    this.schemaHash,
  });

  factory SyncRequestMessage.fromJson(Map<String, Object?> json) {
    final cursorJson = json['cursor'] ?? json['afterVersion'];
    return SyncRequestMessage(
      table: json['table'] as String,
      cursor: ServerVersion.fromJson(cursorJson),
      limit: (json['limit'] as num?)?.toInt(),
      schemaHash: json['schemaHash'] as String?,
    );
  }

  final String table;
  /// Changes after this cursor (`server_version > cursor`).
  final ServerVersion cursor;
  final int? limit;
  final String? schemaHash;

  /// Alias used by older client call sites.
  ServerVersion get afterVersion => cursor;

  @override
  String get type => 'sync_request';

  @override
  Map<String, Object?> toJson() => {
        'type': type,
        'table': table,
        'cursor': cursor.toJson(),
        if (schemaHash != null) 'schemaHash': schemaHash,
      };
}

@immutable
class ChangeMessage extends MtdsServerMessage {
  const ChangeMessage({
    required this.table,
    required this.operation,
    required this.key,
    required this.serverVersion,
    this.originReplicaId,
    this.originMutationSeq,
    this.row,
    this.transactionId,
  });

  factory ChangeMessage.fromJson(Map<String, Object?> json) {
    return ChangeMessage(
      table: json['table'] as String,
      operation: MtdsOperation.parse(json['operation'] as String),
      key: Map<String, Object?>.from(json['key'] as Map),
      serverVersion: ServerVersion.fromJson(json['serverVersion']),
      originReplicaId: json['originReplicaId'] == null
          ? null
          : ReplicaId.fromJson(json['originReplicaId']),
      originMutationSeq: json['originMutationSeq'] == null
          ? null
          : MutationSeq.fromJson(json['originMutationSeq']),
      row: json['row'] == null
          ? null
          : Map<String, Object?>.from(json['row'] as Map),
      transactionId: (json['transactionId'] as num?)?.toInt(),
    );
  }

  final String table;
  final MtdsOperation operation;
  final Map<String, Object?> key;
  final ServerVersion serverVersion;
  final ReplicaId? originReplicaId;
  final MutationSeq? originMutationSeq;
  final Map<String, Object?>? row;
  final int? transactionId;

  @override
  String get type => 'change';

  @override
  Map<String, Object?> toJson() => {
        'type': type,
        'table': table,
        'operation': operation.wire,
        'key': key,
        'serverVersion': serverVersion.toJson(),
        if (originReplicaId != null) 'originReplicaId': originReplicaId!.toJson(),
        if (originMutationSeq != null)
          'originMutationSeq': originMutationSeq!.toJson(),
        if (row != null) 'row': row,
        if (transactionId != null) 'transactionId': transactionId,
      };
}

@immutable
class ChangeBatchMessage extends MtdsServerMessage {
  const ChangeBatchMessage({
    required this.table,
    required this.changes,
  });

  factory ChangeBatchMessage.fromJson(Map<String, Object?> json) {
    final raw = (json['changes'] as List?) ?? const [];
    return ChangeBatchMessage(
      table: json['table'] as String,
      changes: raw
          .map((e) => ChangeMessage.fromJson(
                Map<String, Object?>.from(e as Map),
              ))
          .toList(),
    );
  }

  final String table;
  final List<ChangeMessage> changes;

  @override
  String get type => 'change_batch';

  @override
  Map<String, Object?> toJson() => {
        'type': type,
        'table': table,
        'changes': changes.map((c) => c.toJson()).toList(),
      };
}

@immutable
class SyncCompleteMessage extends MtdsServerMessage {
  const SyncCompleteMessage({
    required this.table,
    required this.cursor,
  });

  factory SyncCompleteMessage.fromJson(Map<String, Object?> json) {
    return SyncCompleteMessage(
      table: json['table'] as String,
      cursor: ServerVersion.fromJson(json['cursor']),
    );
  }

  final String table;
  final ServerVersion cursor;

  @override
  String get type => 'sync_complete';

  @override
  Map<String, Object?> toJson() => {
        'type': type,
        'table': table,
        'cursor': cursor.toJson(),
      };
}

@immutable
class SnapshotRequestMessage extends MtdsClientMessage {
  const SnapshotRequestMessage({
    required this.table,
    this.schemaHash,
  });

  factory SnapshotRequestMessage.fromJson(Map<String, Object?> json) {
    return SnapshotRequestMessage(
      table: json['table'] as String,
      schemaHash: json['schemaHash'] as String?,
    );
  }

  final String table;
  final String? schemaHash;

  @override
  String get type => 'snapshot_request';

  @override
  Map<String, Object?> toJson() => {
        'type': type,
        'table': table,
        if (schemaHash != null) 'schemaHash': schemaHash,
      };
}

@immutable
class SnapshotBeginMessage extends MtdsServerMessage {
  const SnapshotBeginMessage({
    required this.table,
    required this.throughVersion,
  });

  factory SnapshotBeginMessage.fromJson(Map<String, Object?> json) {
    return SnapshotBeginMessage(
      table: json['table'] as String,
      throughVersion: ServerVersion.fromJson(json['throughVersion']),
    );
  }

  final String table;
  final ServerVersion throughVersion;

  @override
  String get type => 'snapshot_begin';

  @override
  Map<String, Object?> toJson() => {
        'type': type,
        'table': table,
        'throughVersion': throughVersion.toJson(),
      };
}

@immutable
class SnapshotBatchMessage extends MtdsServerMessage {
  const SnapshotBatchMessage({
    required this.table,
    required this.rows,
  });

  factory SnapshotBatchMessage.fromJson(Map<String, Object?> json) {
    final raw = (json['rows'] as List?) ?? const [];
    return SnapshotBatchMessage(
      table: json['table'] as String,
      rows: raw
          .map((e) => Map<String, Object?>.from(e as Map))
          .toList(),
    );
  }

  final String table;
  final List<Map<String, Object?>> rows;

  @override
  String get type => 'snapshot_batch';

  @override
  Map<String, Object?> toJson() => {
        'type': type,
        'table': table,
        'rows': rows,
      };
}

@immutable
class SnapshotEndMessage extends MtdsServerMessage {
  const SnapshotEndMessage({
    required this.table,
    required this.cursor,
  });

  factory SnapshotEndMessage.fromJson(Map<String, Object?> json) {
    return SnapshotEndMessage(
      table: json['table'] as String,
      cursor: ServerVersion.fromJson(json['cursor']),
    );
  }

  final String table;
  final ServerVersion cursor;

  @override
  String get type => 'snapshot_end';

  @override
  Map<String, Object?> toJson() => {
        'type': type,
        'table': table,
        'cursor': cursor.toJson(),
      };
}

@immutable
class ErrorMessage extends MtdsServerMessage {
  const ErrorMessage({
    required this.code,
    required this.message,
    this.fatal = false,
    this.details,
  });

  factory ErrorMessage.fromJson(Map<String, Object?> json) {
    return ErrorMessage(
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

@immutable
class PingMessage extends MtdsClientMessage implements MtdsServerMessage {
  const PingMessage({this.nonce});

  factory PingMessage.fromJson(Map<String, Object?> json) {
    return PingMessage(nonce: json['nonce'] as String?);
  }

  final String? nonce;

  @override
  String get type => 'ping';

  @override
  Map<String, Object?> toJson() => {
        'type': type,
        if (nonce != null) 'nonce': nonce,
      };
}

@immutable
class PongMessage extends MtdsServerMessage {
  const PongMessage({this.nonce});

  factory PongMessage.fromJson(Map<String, Object?> json) {
    return PongMessage(nonce: json['nonce'] as String?);
  }

  final String? nonce;

  @override
  String get type => 'pong';

  @override
  Map<String, Object?> toJson() => {
        'type': type,
        if (nonce != null) 'nonce': nonce,
      };
}

/// Convenience helper for packing CDC state into protocol if needed.
CdcMutationState? parseCdcState(String? wire) {
  if (wire == null) return null;
  return CdcMutationState.values.firstWhere(
    (s) => s.name == wire.toLowerCase(),
    orElse: () => throw FormatException('Unknown CDC state: $wire'),
  );
}
