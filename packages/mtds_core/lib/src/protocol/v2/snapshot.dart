import 'package:meta/meta.dart';

import '../../identifiers/identifiers.dart';

@immutable
class MtdsSnapshotRequest {
  const MtdsSnapshotRequest({
    required this.table,
    this.schemaHash,
  });

  factory MtdsSnapshotRequest.fromJson(Map<String, Object?> json) {
    return MtdsSnapshotRequest(
      table: json['table'] as String,
      schemaHash: json['schemaHash'] as String?,
    );
  }

  final String table;
  final String? schemaHash;

  Map<String, Object?> toJson() => {
        'table': table,
        if (schemaHash != null) 'schemaHash': schemaHash,
      };
}

/// Streamed snapshot frames from GET `/mtds/v2/snapshot/{table}`.
@immutable
sealed class MtdsSnapshotChunk {
  const MtdsSnapshotChunk();

  String get type;
  Map<String, Object?> toJson();

  static MtdsSnapshotChunk fromJson(Map<String, Object?> json) {
    final type = json['type'] as String?;
    return switch (type) {
      'snapshot_begin' => MtdsSnapshotBegin.fromJson(json),
      'snapshot_batch' => MtdsSnapshotBatch.fromJson(json),
      'snapshot_end' => MtdsSnapshotEnd.fromJson(json),
      _ => throw FormatException('Unknown snapshot frame type: $type'),
    };
  }
}

@immutable
class MtdsSnapshotBegin extends MtdsSnapshotChunk {
  const MtdsSnapshotBegin({
    required this.table,
    required this.throughVersion,
  });

  factory MtdsSnapshotBegin.fromJson(Map<String, Object?> json) {
    return MtdsSnapshotBegin(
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
class MtdsSnapshotBatch extends MtdsSnapshotChunk {
  const MtdsSnapshotBatch({
    required this.table,
    required this.rows,
  });

  factory MtdsSnapshotBatch.fromJson(Map<String, Object?> json) {
    final raw = (json['rows'] as List?) ?? const [];
    return MtdsSnapshotBatch(
      table: json['table'] as String,
      rows: raw.map((e) => Map<String, Object?>.from(e as Map)).toList(),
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
class MtdsSnapshotEnd extends MtdsSnapshotChunk {
  const MtdsSnapshotEnd({
    required this.table,
    required this.cursor,
  });

  factory MtdsSnapshotEnd.fromJson(Map<String, Object?> json) {
    return MtdsSnapshotEnd(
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
