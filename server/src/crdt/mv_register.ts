import { parseHlc, type Hlc } from '../causal/hlc.js';

export interface MvValue {
  value: unknown;
  opId: string;
  deviceId: string;
  deviceSeq: number;
  hlc: Hlc;
}

export interface MvRegisterState {
  policy: 'mv_register';
  values: MvValue[];
}

export function emptyMv(): MvRegisterState {
  return { policy: 'mv_register', values: [] };
}

/**
 * Assign into MV-register. Values not dominated by `observed` are retained.
 * If `observed` lists prior concurrent values, they are removed (resolution / collapse).
 */
export function applyMvAssign(
  state: MvRegisterState,
  op: {
    opId: string;
    deviceId: string;
    deviceSeq: number;
    hlc: Hlc | { physicalNs: string; logical: number };
    value: unknown;
    observed?: string[];
  },
): MvRegisterState {
  const observed = new Set(op.observed ?? []);
  const survivors = state.values.filter((v) => !observed.has(v.opId));
  // Idempotent: same opId already present → no-op.
  if (survivors.some((v) => v.opId === op.opId) || state.values.some((v) => v.opId === op.opId)) {
    if (state.values.some((v) => v.opId === op.opId) && observed.size === 0) {
      return state;
    }
  }
  const next: MvValue = {
    value: op.value,
    opId: op.opId,
    deviceId: op.deviceId,
    deviceSeq: op.deviceSeq,
    hlc: parseHlc(op.hlc),
  };
  // Drop any equal opId then add.
  const withoutDup = survivors.filter((v) => v.opId !== op.opId);
  return { policy: 'mv_register', values: [...withoutDup, next] };
}

/**
 * Explicit conflict resolution: choose one value, observing all current conflict op ids.
 */
export function resolveMv(
  state: MvRegisterState,
  op: {
    opId: string;
    deviceId: string;
    deviceSeq: number;
    hlc: Hlc | { physicalNs: string; logical: number };
    value: unknown;
    resolveOpIds: string[];
  },
): MvRegisterState {
  return applyMvAssign(state, {
    ...op,
    observed: op.resolveOpIds,
  });
}

export function materializeMv(state: MvRegisterState): {
  values: unknown[];
  hasConflict: boolean;
} {
  const values = [...state.values]
    .map((v) => v.value)
    .sort((a, b) => JSON.stringify(a).localeCompare(JSON.stringify(b)));
  return { values, hasConflict: state.values.length > 1 };
}

export function encodeMv(state: MvRegisterState): unknown {
  return {
    policy: 'mv_register',
    values: state.values.map((v) => ({
      value: v.value,
      opId: v.opId,
      deviceId: v.deviceId,
      deviceSeq: v.deviceSeq,
      hlc: v.hlc,
    })),
  };
}

export function decodeMv(raw: unknown): MvRegisterState {
  if (raw == null) return emptyMv();
  const o = raw as Record<string, unknown>;
  const values = Array.isArray(o.values) ? o.values : [];
  return {
    policy: 'mv_register',
    values: values.map((v) => {
      const x = v as Record<string, unknown>;
      return {
        value: x.value,
        opId: String(x.opId),
        deviceId: String(x.deviceId),
        deviceSeq: Number(x.deviceSeq),
        hlc: parseHlc(x.hlc),
      };
    }),
  };
}
