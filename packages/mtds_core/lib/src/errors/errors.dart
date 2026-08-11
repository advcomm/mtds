/// Base type for all MTDS client errors.
sealed class MtdsException implements Exception {
  const MtdsException(this.message, {this.cause});

  final String message;
  final Object? cause;

  @override
  String toString() => '$runtimeType: $message';
}

/// JWT tid does not match the tenant bound in SQLite, or tid changed on refresh.
final class TenantBindingError extends MtdsException {
  const TenantBindingError(
    super.message, {
    this.boundTenantId,
    this.tokenTenantId,
    super.cause,
  });

  final String? boundTenantId;
  final String? tokenTenantId;
}

/// Local schema fingerprint incompatible with server expectations.
final class SchemaMismatchError extends MtdsException {
  const SchemaMismatchError(
    super.message, {
    this.table,
    this.localHash,
    this.remoteHash,
    super.cause,
  });

  final String? table;
  final String? localHash;
  final String? remoteHash;
}

/// Discovery document failed validation or could not be fetched with no cache.
final class DiscoveryError extends MtdsException {
  const DiscoveryError(super.message, {super.cause});
}

/// Protocol version or message shape incompatibility.
final class ProtocolError extends MtdsException {
  const ProtocolError(super.message, {super.cause});
}

/// Table cannot be replicated (no stable key, excluded, etc.).
final class TableReplicationError extends MtdsException {
  const TableReplicationError(super.message, {this.table, super.cause});

  final String? table;
}

/// Transport / connection failure (not necessarily fatal).
final class TransportError extends MtdsException {
  const TransportError(super.message, {super.cause, this.serverId});

  final String? serverId;
}

/// Mutation entered FAILED or CONFLICT state.
final class MutationError extends MtdsException {
  const MutationError(
    super.message, {
    this.mutationSeq,
    this.code,
    super.cause,
  });

  final int? mutationSeq;
  final String? code;
}

/// Soft-delete / apply invariant violated.
final class ReplicationInvariantError extends MtdsException {
  const ReplicationInvariantError(super.message, {super.cause});
}

/// JWT payload could not be decoded or lacks required claims.
final class TokenError extends MtdsException {
  const TokenError(super.message, {super.cause});
}
