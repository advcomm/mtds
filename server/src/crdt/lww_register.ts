import {
  type Hlc,
  compareHlc,
  lwwWins,
  parseHlc,
} from '../causal/hlc.js';
import {
  happensBeforeByObservation,
  type CausalContext,
} from '../causal/context.js';

export interface MutationOrigin {
  opId: string;
  deviceId: string;
  deviceSeq: number;
  hlc: Hlc;
  causalContext?: CausalContext | null;
}

export interface LwwRegisterState {
  policy: 'lww_register';
  value: unknown;
  origin: MutationOrigin;
}

export function emptyLww(): null {
  return null;
}

function originFromOp(op: {
  opId: string;
  deviceId: string;
  deviceSeq: number;
  hlc: Hlc | { physicalNs: string; logical: number };
  observed?: string[];
}): MutationOrigin {
  return {
    opId: op.opId,
    deviceId: op.deviceId,
    deviceSeq: op.deviceSeq,
    hlc: parseHlc(op.hlc),
    causalContext: op.observed ? { observed: op.observed } : null,
  };
}

/**
 * Apply an assignment into an LWW register.
 * Winner is causal-later if known; else HLC; else deviceId/opId.
 * commit_seq / arrival order must NOT be used.
 */
export function applyLwwAssign(
  state: LwwRegisterState | null,
  op: {
    opId: string;
    deviceId: string;
    deviceSeq: number;
    hlc: Hlc | { physicalNs: string; logical: number };
    value: unknown;
    happensAfter?: string[];
    observed?: string[];
  },
): LwwRegisterState {
  const incoming: LwwRegisterState = {
    policy: 'lww_register',
    value: op.value,
    origin: originFromOp(op),
  };
  if (!state) return incoming;

  const incomingObservesCurrent =
    (op.happensAfter?.includes(state.origin.opId) ?? false) ||
    (op.observed?.includes(state.origin.opId) ?? false) ||
    happensBeforeByObservation(state.origin.opId, {
      observed: op.happensAfter ?? op.observed,
    });

  const currentObservesIncoming = happensBeforeByObservation(
    op.opId,
    state.origin.causalContext,
  );

  if (incomingObservesCurrent && !currentObservesIncoming) {
    return incoming;
  }
  if (currentObservesIncoming && !incomingObservesCurrent) {
    return state;
  }

  // Concurrent (or unknown): deterministic total order.
  if (lwwWins(incoming.origin, state.origin)) {
    return incoming;
  }
  return state;
}

export function materializeLww(state: LwwRegisterState | null): unknown {
  return state?.value ?? null;
}

export function encodeLww(state: LwwRegisterState | null): unknown {
  if (!state) return null;
  return {
    policy: 'lww_register',
    value: state.value,
    origin: {
      opId: state.origin.opId,
      deviceId: state.origin.deviceId,
      deviceSeq: state.origin.deviceSeq,
      hlc: state.origin.hlc,
      causalContext: state.origin.causalContext ?? undefined,
    },
  };
}

export function decodeLww(raw: unknown): LwwRegisterState | null {
  if (raw == null) return null;
  const o = raw as Record<string, unknown>;
  const origin = o.origin as Record<string, unknown>;
  return {
    policy: 'lww_register',
    value: o.value,
    origin: {
      opId: String(origin.opId),
      deviceId: String(origin.deviceId),
      deviceSeq: Number(origin.deviceSeq),
      hlc: parseHlc(origin.hlc),
      causalContext: (origin.causalContext as CausalContext) ?? null,
    },
  };
}

export { compareHlc };
