/**
 * Add-wins observed-remove set (OR-Set).
 * Each add carries a unique tag (typically op_id).
 * Remove only clears observed tags; concurrent add vs remove → add wins.
 */

export interface OrSetState {
  policy: 'add_wins_or_set';
  /** element -> active add tags */
  elements: Record<string, string[]>;
  appliedOps: string[];
}

export function emptyOrSet(): OrSetState {
  return { policy: 'add_wins_or_set', elements: {}, appliedOps: [] };
}

export function applyOrSetOp(
  state: OrSetState,
  op:
    | {
        opId: string;
        kind: 'add';
        element: string;
        tag: string;
      }
    | {
        opId: string;
        kind: 'remove';
        element: string;
        observedTags: string[];
      },
): OrSetState {
  if (state.appliedOps.includes(op.opId)) {
    return state;
  }
  const elements: Record<string, string[]> = {};
  for (const [k, tags] of Object.entries(state.elements)) {
    elements[k] = [...tags];
  }
  const appliedOps = [...state.appliedOps, op.opId];

  if (op.kind === 'add') {
    const tags = new Set(elements[op.element] ?? []);
    tags.add(op.tag);
    elements[op.element] = [...tags];
  } else {
    const current = new Set(elements[op.element] ?? []);
    for (const t of op.observedTags) {
      current.delete(t);
    }
    if (current.size === 0) {
      delete elements[op.element];
    } else {
      elements[op.element] = [...current];
    }
  }

  return { policy: 'add_wins_or_set', elements, appliedOps };
}

export function materializeOrSet(state: OrSetState): string[] {
  return Object.keys(state.elements)
    .filter((k) => (state.elements[k]?.length ?? 0) > 0)
    .sort();
}

export function encodeOrSet(state: OrSetState): unknown {
  return {
    policy: 'add_wins_or_set',
    elements: state.elements,
    appliedOps: state.appliedOps,
  };
}

export function decodeOrSet(raw: unknown): OrSetState {
  if (raw == null) return emptyOrSet();
  const o = raw as Record<string, unknown>;
  return {
    policy: 'add_wins_or_set',
    elements: (o.elements as Record<string, string[]>) ?? {},
    appliedOps: Array.isArray(o.appliedOps) ? o.appliedOps.map(String) : [],
  };
}
