/// Local CDC outbox mutation lifecycle states.
///
/// States are monotonic for a given mutation_seq except conflict/failed
/// terminal paths. Integer values are persisted in `mtds_cdc.state`.
enum CdcMutationState {
  pending(0),
  sent(1),
  committed(2),
  replicated(3),
  failed(4),
  conflict(5);

  const CdcMutationState(this.code);

  final int code;

  static CdcMutationState fromCode(int code) {
    for (final s in values) {
      if (s.code == code) return s;
    }
    throw ArgumentError.value(code, 'code', 'Unknown CDC mutation state');
  }

  /// Whether this state may transition to [next] under V1 rules.
  bool canTransitionTo(CdcMutationState next) {
    if (this == next) return true;
    switch (this) {
      case CdcMutationState.pending:
        return next == CdcMutationState.sent ||
            next == CdcMutationState.failed ||
            next == CdcMutationState.conflict;
      case CdcMutationState.sent:
        return next == CdcMutationState.committed ||
            next == CdcMutationState.pending || // resend after failover
            next == CdcMutationState.failed ||
            next == CdcMutationState.conflict;
      case CdcMutationState.committed:
        return next == CdcMutationState.replicated ||
            next == CdcMutationState.conflict;
      case CdcMutationState.replicated:
      case CdcMutationState.failed:
      case CdcMutationState.conflict:
        return false;
    }
  }
}

/// Local CDC operation codes stored in `mtds_cdc.operation`.
enum CdcOperation {
  upsert(1),
  delete(2),
  insert(3),
  update(4);

  const CdcOperation(this.code);

  final int code;

  static CdcOperation fromCode(int code) {
    for (final o in values) {
      if (o.code == code) return o;
    }
    throw ArgumentError.value(code, 'code', 'Unknown CDC operation');
  }

  /// Network protocol operation string for V1.
  String get protocolName {
    switch (this) {
      case CdcOperation.upsert:
      case CdcOperation.insert:
      case CdcOperation.update:
        return 'upsert';
      case CdcOperation.delete:
        return 'delete';
    }
  }
}
