export type MutationOperation = 'upsert' | 'delete' | 'restore';

export interface CurrentRowState {
  version: number;
  deleted: boolean;
  data: Record<string, unknown> | null;
}

export interface IncomingMutation {
  operation: MutationOperation;
  baseVersion: number;
  payload: Record<string, unknown> | null;
}

export type ConflictDecision =
  | { action: 'apply'; reason: string }
  | { action: 'reject'; reason: string; code: string };

export interface ConflictPolicy {
  readonly name: string;
  decide(current: CurrentRowState | null, incoming: IncomingMutation): ConflictDecision;
}

/**
 * Extensible registry for future CRDT policies.
 * V1 ships LWW + remove-wins for deletes.
 */
export const POLICY_NAMES = [
  'lww_remove_wins',
  'lww_register',
  'mv_register',
  'g_counter',
  'pn_counter',
  'or_set_add_wins',
  'or_set_remove_wins',
  'json_map',
  'sequence_crdt',
  'server_state_machine',
] as const;

export type PolicyName = (typeof POLICY_NAMES)[number];
