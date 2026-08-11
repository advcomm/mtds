import { parseHlc, type Hlc } from '../causal/hlc.js';

/**
 * Remove-wins row lifecycle CRDT.
 *
 * Default: delete concurrent with update → delete wins.
 * Explicit restore bumps generation so delayed gen-N updates cannot resurrect.
 */

export interface LifecycleState {
  policy: 'remove_wins_lifecycle';
  deleted: boolean;
  generation: number;
  lastOpId: string | null;
  lastHlc: Hlc | null;
  staleRejected: boolean;
}

export function emptyLifecycle(generation = 1): LifecycleState {
  return {
    policy: 'remove_wins_lifecycle',
    deleted: false,
    generation,
    lastOpId: null,
    lastHlc: null,
    staleRejected: false,
  };
}

export type LifecycleOp =
  | {
      opId: string;
      kind: 'update';
      generation: number;
      hlc: Hlc | { physicalNs: string; logical: number };
    }
  | {
      opId: string;
      kind: 'delete';
      generation: number;
      hlc: Hlc | { physicalNs: string; logical: number };
    }
  | {
      opId: string;
      kind: 'restore';
      generation: number;
      hlc: Hlc | { physicalNs: string; logical: number };
    };

export function applyLifecycleOp(
  state: LifecycleState,
  op: LifecycleOp,
): LifecycleState {
  const hlc = parseHlc(op.hlc);

  // Stale generation: ignore (except restore targeting current deleted gen).
  if (op.kind === 'update' && op.generation < state.generation) {
    return { ...state, staleRejected: true };
  }
  if (op.kind === 'update' && state.deleted && op.generation <= state.generation) {
    // Concurrent or late update vs delete: delete wins.
    return {
      ...state,
      deleted: true,
      lastOpId: state.lastOpId,
      lastHlc: state.lastHlc,
      staleRejected: true,
    };
  }

  if (op.kind === 'delete') {
    if (op.generation < state.generation) {
      return { ...state, staleRejected: true };
    }
    return {
      policy: 'remove_wins_lifecycle',
      deleted: true,
      generation: op.generation,
      lastOpId: op.opId,
      lastHlc: hlc,
      staleRejected: false,
    };
  }

  if (op.kind === 'restore') {
    if (!state.deleted && op.generation < state.generation) {
      return { ...state, staleRejected: true };
    }
    // Explicit restore: generation + 1
    return {
      policy: 'remove_wins_lifecycle',
      deleted: false,
      generation: Math.max(state.generation, op.generation) + 1,
      lastOpId: op.opId,
      lastHlc: hlc,
      staleRejected: false,
    };
  }

  // update on live matching generation
  if (state.deleted) {
    return { ...state, staleRejected: true };
  }
  return {
    policy: 'remove_wins_lifecycle',
    deleted: false,
    generation: state.generation,
    lastOpId: op.opId,
    lastHlc: hlc,
    staleRejected: false,
  };
}

/**
 * Apply a list of ops in order. For convergence tests, concurrent update+delete
 * must end deleted regardless of order — handled by applyLifecycleOp rules.
 */
export function foldLifecycle(ops: LifecycleOp[]): LifecycleState {
  let state = emptyLifecycle(ops[0]?.generation ?? 1);
  for (const op of ops) {
    state = applyLifecycleOp(state, op);
  }
  return state;
}

export function encodeLifecycle(state: LifecycleState): unknown {
  return {
    policy: 'remove_wins_lifecycle',
    deleted: state.deleted,
    generation: state.generation,
    lastOpId: state.lastOpId,
    lastHlc: state.lastHlc,
  };
}

export function decodeLifecycle(raw: unknown): LifecycleState {
  if (raw == null) return emptyLifecycle();
  const o = raw as Record<string, unknown>;
  return {
    policy: 'remove_wins_lifecycle',
    deleted: Boolean(o.deleted),
    generation: Number(o.generation ?? 1),
    lastOpId: o.lastOpId == null ? null : String(o.lastOpId),
    lastHlc: o.lastHlc == null ? null : parseHlc(o.lastHlc),
    staleRejected: false,
  };
}
