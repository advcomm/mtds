/**
 * Operation-based G-counter with durable op_id deduplication.
 * Materialized value = sum of accepted positive deltas.
 */

export interface GCounterState {
  policy: 'g_counter';
  /** Per-device summed contribution (for diagnostics / compaction). */
  contributions: Record<string, number>;
  /** Applied op_ids (bounded; GC may prune after retention). */
  appliedOps: string[];
  value: number;
}

export function emptyGCounter(): GCounterState {
  return {
    policy: 'g_counter',
    contributions: {},
    appliedOps: [],
    value: 0,
  };
}

export function applyGIncrement(
  state: GCounterState,
  op: { opId: string; deviceId: string; delta: number },
): GCounterState {
  if (op.delta < 0 || !Number.isFinite(op.delta)) {
    throw new Error('g_counter delta must be non-negative finite number');
  }
  if (state.appliedOps.includes(op.opId)) {
    return state;
  }
  const contributions = { ...state.contributions };
  contributions[op.deviceId] = (contributions[op.deviceId] ?? 0) + op.delta;
  return {
    policy: 'g_counter',
    contributions,
    appliedOps: [...state.appliedOps, op.opId],
    value: state.value + op.delta,
  };
}

export function encodeGCounter(state: GCounterState): unknown {
  return {
    policy: 'g_counter',
    contributions: state.contributions,
    appliedOps: state.appliedOps,
    value: state.value,
  };
}

export function decodeGCounter(raw: unknown): GCounterState {
  if (raw == null) return emptyGCounter();
  const o = raw as Record<string, unknown>;
  return {
    policy: 'g_counter',
    contributions: (o.contributions as Record<string, number>) ?? {},
    appliedOps: Array.isArray(o.appliedOps) ? o.appliedOps.map(String) : [],
    value: Number(o.value ?? 0),
  };
}
