import 'package:meta/meta.dart';

import '../../identifiers/identifiers.dart';
import '../operations.dart';

@immutable
class MtdsSyncRequest {
  const MtdsSyncRequest({
    required this.table,
    required this.cursor,
    this.limit,
    this.schemaHash,
  });

  factory MtdsSyncRequest.fromJson(Map<String, Object?> json) {
    final cursorJson = json['cursor'] ?? json['after'] ?? json['afterVersion'];
    return MtdsSyncRequest(
      table: json['table'] as String,
      cursor: ServerVersion.fromJson(cursorJson),
      limit: (json['limit'] as num?)?.toInt(),
      schemaHash: json['schemaHash'] as String?,
    );
  }

  final String table;
  final ServerVersion cursor;
  final int? limit;
  final String? schemaHash;

  /// Query alias used by GET `/mtds/v2/sync/{table}?after=`.
  ServerVersion get after => cursor;

  Map<String, Object?> toJson() => {
        'table': table,
        'cursor': cursor.toJson(),
        if (limit != null) 'limit': limit,
        if (schemaHash != null) 'schemaHash': schemaHash,
      };
}

/// Streamed change / completion frames from V2 sync.
@immutable
sealed class MtdsRemoteChange {
  const MtdsRemoteChange();

  String get type;
  Map<String, Object?> toJson();

  static MtdsRemoteChange fromJson(Map<String, Object?> json) {
    final type = json['type'] as String?;
    return switch (type) {
      'change' => MtdsRemoteChangeRecord.fromJson(json),
      'sync_complete' => MtdsSyncComplete.fromJson(json),
      _ => throw FormatException('Unknown sync frame type: $type'),
    };
  }
}

@immutable
class MtdsRemoteChangeRecord extends MtdsRemoteChange {
  const MtdsRemoteChangeRecord({
    required this.table,
    required this.operation,
    required this.key,
    required this.serverVersion,
    this.originReplicaId,
    this.originMutationSeq,
    this.row,
    this.transactionId,
  });

  factory MtdsRemoteChangeRecord.fromJson(Map<String, Object?> json) {
    return MtdsRemoteChangeRecord(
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
class MtdsSyncComplete extends MtdsRemoteChange {
  const MtdsSyncComplete({
    required this.table,
    required this.cursor,
  });

  factory MtdsSyncComplete.fromJson(Map<String, Object?> json) {
    return MtdsSyncComplete(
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
