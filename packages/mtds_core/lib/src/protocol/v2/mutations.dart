import 'package:meta/meta.dart';

import '../../identifiers/identifiers.dart';
import '../operations.dart';

/// Single mutation in a V2 batch POST `/mtds/v2/mutations`.
@immutable
class MtdsMutation {
  const MtdsMutation({
    required this.mutationSeq,
    required this.table,
    required this.operation,
    required this.key,
    required this.baseVersion,
    this.payload,
    this.transactionId,
    this.schemaHash,
  });

  factory MtdsMutation.fromJson(Map<String, Object?> json) {
    return MtdsMutation(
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

  final MutationSeq mutationSeq;
  final String table;
  final MtdsOperation operation;
  final Map<String, Object?> key;
  final ServerVersion baseVersion;
  final Map<String, Object?>? payload;
  final int? transactionId;
  final String? schemaHash;

  Map<String, Object?> toJson() => {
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

/// Identity for mutation status lookups.
@immutable
class MtdsMutationIdentity {
  const MtdsMutationIdentity({
    required this.replicaId,
    required this.mutationSeq,
  });

  factory MtdsMutationIdentity.fromJson(Map<String, Object?> json) {
    return MtdsMutationIdentity(
      replicaId: ReplicaId.fromJson(json['replicaId']),
      mutationSeq: MutationSeq.fromJson(json['mutationSeq']),
    );
  }

  final ReplicaId replicaId;
  final MutationSeq mutationSeq;

  Map<String, Object?> toJson() => {
        'replicaId': replicaId.toJson(),
        'mutationSeq': mutationSeq.toJson(),
      };
}

/// Batch body for POST `/mtds/v2/mutations`.
@immutable
class MtdsMutationBatch {
  const MtdsMutationBatch({
    required this.replicaId,
    required this.fromMutationSeq,
    required this.mutations,
  });

  factory MtdsMutationBatch.fromJson(Map<String, Object?> json) {
    final raw = (json['mutations'] as List?) ?? const [];
    return MtdsMutationBatch(
      replicaId: ReplicaId.fromJson(json['replicaId']),
      fromMutationSeq: MutationSeq.fromJson(json['fromMutationSeq']),
      mutations: raw
          .map((e) => MtdsMutation.fromJson(Map<String, Object?>.from(e as Map)))
          .toList(),
    );
  }

  final ReplicaId replicaId;
  final MutationSeq fromMutationSeq;
  final List<MtdsMutation> mutations;

  Map<String, Object?> toJson() => {
        'replicaId': replicaId.toJson(),
        'fromMutationSeq': fromMutationSeq.toJson(),
        'mutations': mutations.map((m) => m.toJson()).toList(),
      };
}

/// Per-mutation result from a V2 batch submit.
@immutable
class MtdsMutationResult {
  const MtdsMutationResult({
    required this.mutationSeq,
    required this.status,
    this.serverVersion,
    this.errorCode,
    this.errorMessage,
    this.resultPayload,
  });

  factory MtdsMutationResult.fromJson(Map<String, Object?> json) {
    final row = json['row'] ?? json['resultPayload'];
    return MtdsMutationResult(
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

  final MutationSeq mutationSeq;
  final String status; // committed | conflict | failed | duplicate
  final ServerVersion? serverVersion;
  final String? errorCode;
  final String? errorMessage;
  final Map<String, Object?>? resultPayload;

  bool get isSuccess => status == 'committed' || status == 'duplicate';

  Map<String, Object?> toJson() => {
        'mutationSeq': mutationSeq.toJson(),
        'status': status,
        if (serverVersion != null) 'serverVersion': serverVersion!.toJson(),
        if (errorCode != null) 'errorCode': errorCode,
        if (errorMessage != null) 'errorMessage': errorMessage,
        if (resultPayload != null) 'resultPayload': resultPayload,
      };
}

/// Authoritative mutation status from GET `/mtds/v2/mutations/...`.
@immutable
class MtdsMutationStatus {
  const MtdsMutationStatus({
    required this.status,
    this.serverVersion,
    this.errorCode,
    this.errorMessage,
  });

  factory MtdsMutationStatus.fromJson(Map<String, Object?> json) {
    return MtdsMutationStatus(
      status: json['status'] as String,
      serverVersion: json['serverVersion'] == null
          ? null
          : ServerVersion.fromJson(json['serverVersion']),
      errorCode: (json['errorCode'] ?? json['code']) as String?,
      errorMessage: (json['errorMessage'] ?? json['message']) as String?,
    );
  }

  final String status;
  final ServerVersion? serverVersion;
  final String? errorCode;
  final String? errorMessage;

  bool get isSuccess => status == 'committed' || status == 'duplicate';

  Map<String, Object?> toJson() => {
        'status': status,
        if (serverVersion != null) 'serverVersion': serverVersion!.toJson(),
        if (errorCode != null) 'errorCode': errorCode,
        if (errorMessage != null) 'errorMessage': errorMessage,
      };
}
