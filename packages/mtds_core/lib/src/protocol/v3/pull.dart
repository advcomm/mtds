import 'package:meta/meta.dart';

import 'cursor.dart';

/// Protocol version for MTDS HTTP V3 cursor replication.
const int kMtdsProtocolVersionV3 = 3;

/// Media type for v3 JSON bodies (encoding-independent cursor semantics).
const String kMtdsV3Json = 'application/vnd.mtds.v3+json';

/// Reserved / negotiated binary encodings for future versions.
const String kMtdsJsonMedia = 'application/mtds+json';
const String kMtdsCborMedia = 'application/mtds+cbor';

@immutable
class MtdsPullRequest {
  const MtdsPullRequest({
    this.subscriptionId = kMtdsDefaultSubscriptionId,
    this.cursor,
    this.maxBytes,
    this.maxTransactions,
  });

  final String subscriptionId;
  final MtdsCursor? cursor;
  final int? maxBytes;
  final int? maxTransactions;

  Map<String, Object?> toJson() => {
        'subscriptionId': subscriptionId,
        'cursor': cursor?.value,
        if (maxBytes != null) 'maxBytes': maxBytes,
        if (maxTransactions != null) 'maxTransactions': maxTransactions,
      };
}

@immutable
class MtdsPullOrigin {
  const MtdsPullOrigin({
    this.deviceId,
    this.opId,
    this.replicaId,
    this.mutationSeq,
  });

  factory MtdsPullOrigin.fromJson(Map<String, Object?> json) {
    return MtdsPullOrigin(
      deviceId: json['deviceId'] as String?,
      opId: json['opId'] as String?,
      replicaId: json['replicaId'] as String?,
      mutationSeq: (json['mutationSeq'] as num?)?.toInt(),
    );
  }

  final String? deviceId;
  final String? opId;
  final String? replicaId;
  final int? mutationSeq;
}

@immutable
class MtdsPullOperation {
  const MtdsPullOperation({
    required this.table,
    required this.operation,
    required this.primaryKey,
    required this.mtdsLastModifiedTs,
    required this.origin,
    this.row,
    this.causalMeta,
  });

  factory MtdsPullOperation.fromJson(Map<String, Object?> json) {
    return MtdsPullOperation(
      table: json['table'] as String,
      operation: json['operation'] as String,
      primaryKey: Map<String, Object?>.from(json['primaryKey'] as Map),
      row: json['row'] == null
          ? null
          : Map<String, Object?>.from(json['row'] as Map),
      mtdsLastModifiedTs: (json['mtdsLastModifiedTs'] as num).toInt(),
      origin: MtdsPullOrigin.fromJson(
        Map<String, Object?>.from(json['origin'] as Map? ?? const {}),
      ),
      causalMeta: json['causalMeta'] == null
          ? null
          : Map<String, Object?>.from(json['causalMeta'] as Map),
    );
  }

  final String table;
  final String operation;
  final Map<String, Object?> primaryKey;
  final Map<String, Object?>? row;
  /// Authoritative server modification stamp — NOT a replication cursor.
  final int mtdsLastModifiedTs;
  final MtdsPullOrigin origin;
  final Map<String, Object?>? causalMeta;
}

@immutable
class MtdsPullTransaction {
  const MtdsPullTransaction({
    required this.txId,
    required this.commitSeq,
    required this.commitTs,
    required this.operations,
  });

  factory MtdsPullTransaction.fromJson(Map<String, Object?> json) {
    final ops = (json['operations'] as List<dynamic>? ?? const [])
        .map((e) => MtdsPullOperation.fromJson(Map<String, Object?>.from(e as Map)))
        .toList();
    return MtdsPullTransaction(
      txId: json['txId'] as String,
      commitSeq: (json['commitSeq'] as num).toInt(),
      commitTs: json['commitTs']?.toString() ?? '0',
      operations: ops,
    );
  }

  final String txId;
  /// Diagnostic only — clients MUST NOT use commitSeq as continuation.
  final int commitSeq;
  final String commitTs;
  final List<MtdsPullOperation> operations;
}

@immutable
class MtdsPullResponse {
  const MtdsPullResponse({
    required this.transactions,
    required this.nextCursor,
    required this.hasMore,
    required this.generation,
    required this.subscriptionId,
    this.fromCursor,
  });

  factory MtdsPullResponse.fromJson(Map<String, Object?> json) {
    final txs = (json['transactions'] as List<dynamic>? ?? const [])
        .map(
          (e) => MtdsPullTransaction.fromJson(Map<String, Object?>.from(e as Map)),
        )
        .toList();
    return MtdsPullResponse(
      fromCursor: MtdsCursor.tryParse(json['fromCursor'] as String?),
      transactions: txs,
      nextCursor: MtdsCursor.fromTrustedValue(json['nextCursor'] as String),
      hasMore: json['hasMore'] as bool? ?? false,
      generation: (json['generation'] as num?)?.toInt() ?? 0,
      subscriptionId:
          json['subscriptionId'] as String? ?? kMtdsDefaultSubscriptionId,
    );
  }

  final MtdsCursor? fromCursor;
  final List<MtdsPullTransaction> transactions;
  final MtdsCursor nextCursor;
  final bool hasMore;
  final int generation;
  final String subscriptionId;
}

/// Typed v3 cursor / recovery errors.
abstract final class MtdsV3ErrorCodes {
  static const String invalidCursor = 'INVALID_CURSOR';
  static const String cursorExpired = 'CURSOR_EXPIRED';
  static const String cursorGenerationExpired = 'CURSOR_GENERATION_EXPIRED';
  static const String cursorSubscriptionMismatch = 'CURSOR_SUBSCRIPTION_MISMATCH';
  static const String cursorTenantMismatch = 'CURSOR_TENANT_MISMATCH';
}

enum MtdsResnapshotReason {
  cursorExpired,
  generationExpired,
  subscriptionMismatch,
  tenantMismatch,
  migration,
  unknown,
}

@immutable
class MtdsSyncError {
  const MtdsSyncError({
    required this.code,
    required this.message,
    this.recovery,
    this.resnapshotReason,
  });

  factory MtdsSyncError.fromJson(Map<String, Object?> json) {
    final code = json['code'] as String? ?? 'unknown';
    final recovery = json['recovery'] as String?;
    return MtdsSyncError(
      code: code,
      message: json['message'] as String? ?? code,
      recovery: recovery,
      resnapshotReason: _mapReason(code),
    );
  }

  final String code;
  final String message;
  final String? recovery;
  final MtdsResnapshotReason? resnapshotReason;

  bool get requiresResnapshot => recovery == 'RESNAPSHOT';

  static MtdsResnapshotReason? _mapReason(String code) {
    switch (code) {
      case MtdsV3ErrorCodes.cursorExpired:
        return MtdsResnapshotReason.cursorExpired;
      case MtdsV3ErrorCodes.cursorGenerationExpired:
        return MtdsResnapshotReason.generationExpired;
      case MtdsV3ErrorCodes.cursorSubscriptionMismatch:
        return MtdsResnapshotReason.subscriptionMismatch;
      case MtdsV3ErrorCodes.cursorTenantMismatch:
        return MtdsResnapshotReason.tenantMismatch;
      default:
        return null;
    }
  }
}

/// High-level sync/replication engine status for diagnostics.
enum MtdsSyncPhase {
  disconnected,
  connecting,
  syncing,
  current,
  resnapshotRequired,
  snapshotting,
  error,
}

@immutable
class MtdsSyncStatus {
  const MtdsSyncStatus({
    required this.phase,
    this.subscriptionId = kMtdsDefaultSubscriptionId,
    this.cursor,
    this.generation,
    this.lastError,
    this.pendingLocalOps = 0,
  });

  final MtdsSyncPhase phase;
  final String subscriptionId;
  final MtdsCursor? cursor;
  final int? generation;
  final MtdsSyncError? lastError;
  final int pendingLocalOps;
}
