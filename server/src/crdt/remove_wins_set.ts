import { parseHlc, type Hlc, compareHlc } from '../causal/hlc.js';

/**
 * Remove-wins set for revocation / blocking.
 * Concurrent add vs remove → remove wins unless the add explicitly observed
 * that remove (causal re-add after revoke).
 */

export interface RemoveWinsSetState {
  policy: 'remove_wins_set';
  elements: Record<string, string[]>;
  removes: Record<string, Array<{ opId: string; hlc: Hlc }>>;
  appliedOps: string[];
}

export function emptyRemoveWinsSet(): RemoveWinsSetState {
  return {
    policy: 'remove_wins_set',
    elements: {},
    removes: {},
    appliedOps: [],
  };
}

export function applyRemoveWinsSetOp(
  state: RemoveWinsSetState,
  op:
    | {
        opId: string;
        kind: 'add';
        element: string;
        tag: string;
        hlc?: Hlc | { physicalNs: string; logical: number };
        observedRemoves?: string[];
      }
    | {
        opId: string;
        kind: 'remove';
        element: string;
        hlc?: Hlc | { physicalNs: string; logical: number };
      },
): RemoveWinsSetState {
  if (state.appliedOps.includes(op.opId)) {
    return state;
  }
  const elements: Record<string, string[]> = {};
  for (const [k, tags] of Object.entries(state.elements)) {
    elements[k] = [...tags];
  }
  const removes: RemoveWinsSetState['removes'] = {};
  for (const [k, list] of Object.entries(state.removes)) {
    removes[k] = list.map((r) => ({ ...r }));
  }
  const appliedOps = [...state.appliedOps, op.opId];
  const hlc = op.hlc ? parseHlc(op.hlc) : { physicalNs: '0', logical: 0 };

  if (op.kind === 'remove') {
    delete elements[op.element];
    const list = removes[op.element] ?? [];
    list.push({ opId: op.opId, hlc });
    removes[op.element] = list;
    return { policy: 'remove_wins_set', elements, removes, appliedOps };
  }

  const observed = new Set(op.observedRemoves ?? []);
  const outstandingRemoves = (removes[op.element] ?? []).filter(
    (r) => !observed.has(r.opId),
  );
  if (outstandingRemoves.length > 0) {
    return { policy: 'remove_wins_set', elements, removes, appliedOps };
  }
  delete removes[op.element];
  const tags = new Set(elements[op.element] ?? []);
  tags.add(op.tag);
  elements[op.element] = [...tags];
  return { policy: 'remove_wins_set', elements, removes, appliedOps };
}

export function materializeRemoveWinsSet(state: RemoveWinsSetState): string[] {
  return Object.keys(state.elements)
    .filter((k) => (state.elements[k]?.length ?? 0) > 0)
    .sort();
}

export function encodeRemoveWinsSet(state: RemoveWinsSetState): unknown {
  return {
    policy: 'remove_wins_set',
    elements: state.elements,
    removes: Object.fromEntries(
      Object.entries(state.removes).map(([k, list]) => [
        k,
        list.map((r) => ({ opId: r.opId, hlc: r.hlc })),
      ]),
    ),
    appliedOps: state.appliedOps,
  };
}

export function decodeRemoveWinsSet(raw: unknown): RemoveWinsSetState {
  if (raw == null) return emptyRemoveWinsSet();
  const o = raw as Record<string, unknown>;
  const removesRaw = (o.removes as Record<string, unknown[]>) ?? {};
  const removes: RemoveWinsSetState['removes'] = {};
  for (const [k, list] of Object.entries(removesRaw)) {
    removes[k] = (list ?? []).map((r) => {
      const x = r as Record<string, unknown>;
      return { opId: String(x.opId), hlc: parseHlc(x.hlc) };
    });
  }
  return {
    policy: 'remove_wins_set',
    elements: (o.elements as Record<string, string[]>) ?? {},
    removes,
    appliedOps: Array.isArray(o.appliedOps) ? o.appliedOps.map(String) : [],
  };
}

export { compareHlc };
