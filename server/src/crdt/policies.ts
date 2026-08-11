/**
 * Field-level conflict policy names and versioning rules.
 *
 * Authoritative policy always comes from the server schema registry.
 * Clients may declare expectedPolicy/expectedPolicyVersion for validation only.
 */

export const FIELD_POLICY_NAMES = [
  'lww_register',
  'mv_register',
  'g_counter',
  'pn_counter',
  'add_wins_or_set',
  'remove_wins_set',
  'remove_wins_lifecycle',
  'map_crdt',
  'sequence_crdt',
  'server_arbitrated',
  'server_state_machine',
] as const;

export type FieldPolicyName = (typeof FIELD_POLICY_NAMES)[number];

/** Current package of field CRDT semantics. Bump on incompatible changes. */
export const POLICY_SEMANTICS_VERSION = 1;

export type PolicyChangeClass =
  | 'compatible'
  | 'migration_required'
  | 'resnapshot_required'
  | 'forbidden';

/**
 * Classification of policy changes. Changing LWW → PN-counter is not a
 * metadata tweak — it requires migration / resnapshot.
 */
export function classifyPolicyChange(
  from: FieldPolicyName,
  to: FieldPolicyName,
): PolicyChangeClass {
  if (from === to) return 'compatible';
  // Same family soft upgrades may be migration_required later; default safe.
  if (
    (from === 'lww_register' && to === 'mv_register') ||
    (from === 'mv_register' && to === 'lww_register')
  ) {
    return 'migration_required';
  }
  if (
    (from === 'g_counter' && to === 'pn_counter') ||
    (from === 'pn_counter' && to === 'g_counter')
  ) {
    return 'migration_required';
  }
  // sequence ↔ anything or switching counter ↔ register needs resnapshot
  if (from === 'sequence_crdt' || to === 'sequence_crdt') {
    return 'resnapshot_required';
  }
  if (
    (from === 'server_arbitrated' || to === 'server_arbitrated') &&
    from !== to
  ) {
    return 'forbidden';
  }
  if (
    (from === 'server_state_machine' || to === 'server_state_machine') &&
    from !== to
  ) {
    return 'forbidden';
  }
  return 'resnapshot_required';
}

export function isFieldPolicyName(name: string): name is FieldPolicyName {
  return (FIELD_POLICY_NAMES as readonly string[]).includes(name);
}

/** Policies implemented in this pass (sequence is gated unimplemented). */
export const IMPLEMENTED_FIELD_POLICIES: ReadonlySet<FieldPolicyName> = new Set([
  'lww_register',
  'mv_register',
  'g_counter',
  'pn_counter',
  'add_wins_or_set',
  'remove_wins_set',
  'remove_wins_lifecycle',
  'map_crdt',
  'server_arbitrated',
  'server_state_machine',
]);

export function assertSupportedPolicy(name: FieldPolicyName): void {
  if (name === 'sequence_crdt') {
    throw new PolicyCapabilityError(
      'sequence_crdt is gated; sequence engine not shipped',
      'UNSUPPORTED_POLICY',
    );
  }
  if (!IMPLEMENTED_FIELD_POLICIES.has(name)) {
    throw new PolicyCapabilityError(
      `Unsupported conflict policy: ${name}`,
      'UNSUPPORTED_POLICY',
    );
  }
}

export class PolicyCapabilityError extends Error {
  constructor(
    message: string,
    readonly code: 'UNSUPPORTED_POLICY' | 'POLICY_VERSION_MISMATCH',
  ) {
    super(message);
    this.name = 'PolicyCapabilityError';
  }
}

export class PolicyVersionMismatchError extends PolicyCapabilityError {
  constructor(expected: number, actual: number) {
    super(
      `Policy version mismatch: client=${expected} server=${actual}`,
      'POLICY_VERSION_MISMATCH',
    );
  }
}
