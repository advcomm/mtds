/// Field-level conflict policy identifiers and versioning.
library;

enum MtdsConflictPolicy {
  lwwRegister('lww_register'),
  mvRegister('mv_register'),
  gCounter('g_counter'),
  pnCounter('pn_counter'),
  addWinsOrSet('add_wins_or_set'),
  removeWinsSet('remove_wins_set'),
  removeWinsLifecycle('remove_wins_lifecycle'),
  mapCrdt('map_crdt'),
  sequenceCrdt('sequence_crdt'),
  serverArbitrated('server_arbitrated'),
  serverStateMachine('server_state_machine');

  const MtdsConflictPolicy(this.wire);
  final String wire;

  static MtdsConflictPolicy parse(String name) =>
      MtdsConflictPolicy.values.firstWhere(
        (e) => e.wire == name,
        orElse: () => throw FormatException('Unknown conflict policy: $name'),
      );

  bool get isImplemented => this != sequenceCrdt;
}

/// Current package of field CRDT semantics.
const int kMtdsPolicySemanticsVersion = 1;

enum MtdsPolicyChangeClass {
  compatible,
  migrationRequired,
  resnapshotRequired,
  forbidden,
}

MtdsPolicyChangeClass classifyPolicyChange(
  MtdsConflictPolicy from,
  MtdsConflictPolicy to,
) {
  if (from == to) return MtdsPolicyChangeClass.compatible;
  if ((from == MtdsConflictPolicy.lwwRegister &&
          to == MtdsConflictPolicy.mvRegister) ||
      (from == MtdsConflictPolicy.mvRegister &&
          to == MtdsConflictPolicy.lwwRegister)) {
    return MtdsPolicyChangeClass.migrationRequired;
  }
  if ((from == MtdsConflictPolicy.gCounter &&
          to == MtdsConflictPolicy.pnCounter) ||
      (from == MtdsConflictPolicy.pnCounter &&
          to == MtdsConflictPolicy.gCounter)) {
    return MtdsPolicyChangeClass.migrationRequired;
  }
  if (from == MtdsConflictPolicy.sequenceCrdt ||
      to == MtdsConflictPolicy.sequenceCrdt) {
    return MtdsPolicyChangeClass.resnapshotRequired;
  }
  if (from == MtdsConflictPolicy.serverArbitrated ||
      to == MtdsConflictPolicy.serverArbitrated ||
      from == MtdsConflictPolicy.serverStateMachine ||
      to == MtdsConflictPolicy.serverStateMachine) {
    if (from != to) return MtdsPolicyChangeClass.forbidden;
  }
  return MtdsPolicyChangeClass.resnapshotRequired;
}
