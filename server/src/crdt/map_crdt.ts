import { lwwWins, parseHlc, type Hlc } from '../causal/hlc.js';

/**
 * Per-path map CRDT: independent paths merge; same path uses LWW register rules.
 * Paths use JSON Pointer-like form: /a/b/c
 */

export interface MapPathMeta {
  hlc: Hlc;
  deviceId: string;
  opId: string;
  tombstone?: boolean;
}

export interface MapCrdtState {
  policy: 'map_crdt';
  /** Materialized nested object */
  value: Record<string, unknown>;
  /** path -> LWW metadata */
  meta: Record<string, MapPathMeta>;
}

export function emptyMapCrdt(): MapCrdtState {
  return { policy: 'map_crdt', value: {}, meta: {} };
}

function splitPath(path: string): string[] {
  if (!path.startsWith('/')) {
    throw new Error(`map path must start with /: ${path}`);
  }
  return path
    .split('/')
    .slice(1)
    .filter((p) => p.length > 0);
}

function setAtPath(
  root: Record<string, unknown>,
  parts: string[],
  value: unknown,
): Record<string, unknown> {
  const clone = structuredClone(root) as Record<string, unknown>;
  let cur: Record<string, unknown> = clone;
  for (let i = 0; i < parts.length - 1; i++) {
    const p = parts[i]!;
    const next = cur[p];
    if (!next || typeof next !== 'object' || Array.isArray(next)) {
      cur[p] = {};
    }
    cur = cur[p] as Record<string, unknown>;
  }
  const last = parts[parts.length - 1]!;
  cur[last] = value;
  return clone;
}

function removeAtPath(
  root: Record<string, unknown>,
  parts: string[],
): Record<string, unknown> {
  const clone = structuredClone(root) as Record<string, unknown>;
  let cur: Record<string, unknown> = clone;
  for (let i = 0; i < parts.length - 1; i++) {
    const p = parts[i]!;
    const next = cur[p];
    if (!next || typeof next !== 'object' || Array.isArray(next)) {
      return clone;
    }
    cur = next as Record<string, unknown>;
  }
  const last = parts[parts.length - 1]!;
  delete cur[last];
  // prune empty parents
  pruneEmpty(clone, parts.slice(0, -1));
  return clone;
}

function pruneEmpty(root: Record<string, unknown>, parts: string[]): void {
  if (parts.length === 0) return;
  const stack: Array<{ obj: Record<string, unknown>; key: string }> = [];
  let cur = root;
  for (const p of parts) {
    const next = cur[p];
    if (!next || typeof next !== 'object' || Array.isArray(next)) return;
    stack.push({ obj: cur, key: p });
    cur = next as Record<string, unknown>;
  }
  for (let i = stack.length - 1; i >= 0; i--) {
    const { obj, key } = stack[i]!;
    const child = obj[key];
    if (
      child &&
      typeof child === 'object' &&
      !Array.isArray(child) &&
      Object.keys(child as object).length === 0
    ) {
      delete obj[key];
    } else {
      break;
    }
  }
}

export type MapCrdtOp = {
  opId: string;
  path: string;
  kind: 'set' | 'remove';
  value?: unknown;
  hlc: Hlc | { physicalNs: string; logical: number };
  deviceId: string;
};

export function applyMapCrdtOp(
  state: MapCrdtState,
  op: MapCrdtOp,
): MapCrdtState {
  const parts = splitPath(op.path);
  const hlc = parseHlc(op.hlc);
  const incoming: MapPathMeta = {
    hlc,
    deviceId: op.deviceId,
    opId: op.opId,
    tombstone: op.kind === 'remove',
  };
  const existing = state.meta[op.path];
  if (existing) {
    const winner = lwwWins(
      { hlc: incoming.hlc, deviceId: incoming.deviceId, opId: incoming.opId },
      { hlc: existing.hlc, deviceId: existing.deviceId, opId: existing.opId },
    );
    if (!winner) {
      return state;
    }
  }

  const meta = { ...state.meta, [op.path]: incoming };
  let value = state.value;
  if (op.kind === 'remove') {
    value = removeAtPath(value, parts);
  } else {
    value = setAtPath(value, parts, op.value);
  }
  return { policy: 'map_crdt', value, meta };
}

export function encodeMapCrdt(state: MapCrdtState): unknown {
  return {
    policy: 'map_crdt',
    value: state.value,
    meta: state.meta,
  };
}

export function decodeMapCrdt(raw: unknown): MapCrdtState {
  if (raw == null) return emptyMapCrdt();
  const o = raw as Record<string, unknown>;
  return {
    policy: 'map_crdt',
    value: (o.value as Record<string, unknown>) ?? {},
    meta: (o.meta as Record<string, MapPathMeta>) ?? {},
  };
}
