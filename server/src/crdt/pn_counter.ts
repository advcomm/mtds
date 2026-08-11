/**
 * PN-counter = G-counter(positive) - G-counter(negative).
 * Never LWW-merge absolute integers.
 */

export interface PnCounterState {
  policy: 'pn_counter';
  positive: number;
  negative: number;
  appliedOps: string[];
  value: number;
}

export function emptyPnCounter(): PnCounterState {
  return {
    policy: 'pn_counter',
    positive: 0,
    negative: 0,
    appliedOps: [],
    value: 0,
  };
}

export function applyPnOp(
  state: PnCounterState,
  op: {
    opId: string;
    deviceId: string;
    kind: 'increment' | 'decrement';
    delta: number;
  },
): PnCounterState {
  if (op.delta <= 0 || !Number.isFinite(op.delta)) {
    throw new Error('pn_counter delta must be positive finite number');
  }
  if (state.appliedOps.includes(op.opId)) {
    return state;
  }
  let positive = state.positive;
  let negative = state.negative;
  if (op.kind === 'increment') {
    positive += op.delta;
  } else {
    negative += op.delta;
  }
  return {
    policy: 'pn_counter',
    positive,
    negative,
    appliedOps: [...state.appliedOps, op.opId],
    value: positive - negative,
  };
}

export function encodePnCounter(state: PnCounterState): unknown {
  return {
    policy: 'pn_counter',
    positive: state.positive,
    negative: state.negative,
    appliedOps: state.appliedOps,
    value: state.value,
  };
}

export function decodePnCounter(raw: unknown): PnCounterState {
  if (raw == null) return emptyPnCounter();
  const o = raw as Record<string, unknown>;
  const positive = Number(o.positive ?? 0);
  const negative = Number(o.negative ?? 0);
  return {
    policy: 'pn_counter',
    positive,
    negative,
    appliedOps: Array.isArray(o.appliedOps) ? o.appliedOps.map(String) : [],
    value: Number(o.value ?? positive - negative),
  };
}
