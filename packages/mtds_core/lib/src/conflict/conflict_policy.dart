import 'package:meta/meta.dart';

import '../crdt/policies.dart';

/// Conflict resolution policy identifier for a table (legacy row-level).
enum ConflictPolicyKind {
  /// Last-writer-wins by causal/HLC metadata (field default when mapped).
  lastWriterWins,

  /// Field-level CRDT / server-validated policies.
  crdt,
}

/// Abstraction for conflict resolution (row LWW today; CRDT field policies v3).
@immutable
abstract interface class ConflictPolicy {
  ConflictPolicyKind get kind;
  String get name;
}

/// Server-version / remove-wins row gate (legacy dual-write compatible).
@immutable
class LastWriterWinsPolicy implements ConflictPolicy {
  const LastWriterWinsPolicy({this.removeWins = true});

  final bool removeWins;

  @override
  ConflictPolicyKind get kind => ConflictPolicyKind.lastWriterWins;

  @override
  String get name => removeWins ? 'lww-remove-wins' : 'lww';
}

/// Field CRDT / server-validated policy binding.
@immutable
class CrdtConflictPolicy implements ConflictPolicy {
  const CrdtConflictPolicy(this.fieldPolicy);

  final MtdsConflictPolicy fieldPolicy;

  @override
  ConflictPolicyKind get kind => ConflictPolicyKind.crdt;

  @override
  String get name => fieldPolicy.wire;
}

/// Per-table conflict configuration.
@immutable
class TableConflictConfig {
  const TableConflictConfig({
    this.policy = const LastWriterWinsPolicy(),
    this.fieldPolicies = const {},
    this.policyVersion = kMtdsPolicySemanticsVersion,
  });

  final ConflictPolicy policy;

  /// Explicit per-field overrides; missing fields default to [lww_register].
  final Map<String, MtdsConflictPolicy> fieldPolicies;

  final int policyVersion;

  MtdsConflictPolicy policyForField(String field) =>
      fieldPolicies[field] ?? MtdsConflictPolicy.lwwRegister;
}
