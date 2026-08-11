/**
 * Extensible causal context for MTDS mutations.
 * HLC provides temporal order; this structure carries explicit predecessor hints
 * for dotted-version-vector-style extensions without breaking v3.
 */

export interface CausalContext {
  /** Ops this mutation observed / causally depends on (op_id list). */
  observed?: string[];
  /** Optional free-form dotted version vector entries (reserved). */
  dots?: Record<string, number>;
  /** Extension bag for forward-compatible fields. */
  extensions?: Record<string, unknown>;
}

export function parseCausalContext(value: unknown): CausalContext | null {
  if (value == null) return null;
  if (typeof value !== 'object') {
    throw new Error('causalContext must be an object');
  }
  const v = value as Record<string, unknown>;
  const observed = v.observed;
  const dots = v.dots;
  const extensions = v.extensions;
  const out: CausalContext = {};
  if (Array.isArray(observed)) {
    out.observed = observed.map(String);
  }
  if (dots && typeof dots === 'object') {
    out.dots = Object.fromEntries(
      Object.entries(dots as Record<string, unknown>).map(([k, n]) => [
        k,
        Number(n),
      ]),
    );
  }
  if (extensions && typeof extensions === 'object') {
    out.extensions = extensions as Record<string, unknown>;
  }
  return out;
}

export function happensBeforeByObservation(
  earlierOpId: string,
  later: CausalContext | null | undefined,
): boolean {
  if (!later?.observed) return false;
  return later.observed.includes(earlierOpId);
}
