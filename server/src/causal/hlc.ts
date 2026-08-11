/**
 * Hybrid Logical Clock (HLC) for MTDS causal metadata.
 *
 * Encoding (JSON):
 *   { "physicalNs": "<decimal string>", "logical": <non-negative int> }
 *
 * physicalNs is a string because wall-clock nanoseconds exceed Number.MAX_SAFE_INTEGER.
 *
 * Semantics (standard HLC):
 *   tick / merge keep (physical, logical) monotonic for that node.
 *
 * Server skew bounding:
 *   Client physical time may be capped to server_wall + maxSkewNs before merge.
 *   Cursor / commit_seq are never used as causal order substitutes.
 */

export interface Hlc {
  /** Nanoseconds since Unix epoch, as decimal string. */
  physicalNs: string;
  /** Logical counter at that physical time. */
  logical: number;
}

export type HlcCompare = -1 | 0 | 1;

function asBigInt(ns: string | bigint | number): bigint {
  if (typeof ns === 'bigint') return ns;
  if (typeof ns === 'number') {
    if (!Number.isFinite(ns) || !Number.isInteger(ns) || ns < 0) {
      throw new Error(`invalid HLC physical ns number: ${ns}`);
    }
    return BigInt(ns);
  }
  if (!/^\d+$/.test(ns)) {
    throw new Error(`invalid HLC physicalNs: ${ns}`);
  }
  return BigInt(ns);
}

export function hlc(physicalNs: string | bigint | number, logical: number): Hlc {
  if (!Number.isInteger(logical) || logical < 0) {
    throw new Error(`invalid HLC logical: ${logical}`);
  }
  return { physicalNs: asBigInt(physicalNs).toString(), logical };
}

export function parseHlc(value: unknown): Hlc {
  if (!value || typeof value !== 'object') {
    throw new Error('HLC must be an object');
  }
  const v = value as Record<string, unknown>;
  const physicalNs = v.physicalNs ?? v.physical_ns;
  const logical = v.logical;
  if (physicalNs == null || logical == null) {
    throw new Error('HLC requires physicalNs and logical');
  }
  return hlc(physicalNs as string | number, Number(logical));
}

export function compareHlc(a: Hlc, b: Hlc): HlcCompare {
  const ap = asBigInt(a.physicalNs);
  const bp = asBigInt(b.physicalNs);
  if (ap < bp) return -1;
  if (ap > bp) return 1;
  if (a.logical < b.logical) return -1;
  if (a.logical > b.logical) return 1;
  return 0;
}

export function maxHlc(a: Hlc, b: Hlc): Hlc {
  return compareHlc(a, b) >= 0 ? a : b;
}

/** Advance local HLC using local wall-clock nanoseconds. */
export function tickHlc(local: Hlc, wallNs: string | bigint | number): Hlc {
  const wall = asBigInt(wallNs);
  const lp = asBigInt(local.physicalNs);
  if (wall > lp) {
    return hlc(wall, 0);
  }
  return hlc(lp, local.logical + 1);
}

/**
 * Merge remote observation into local HLC, then leave room for the next local event.
 * Monotonicity of the returned stamp is required; UTC agreement is not.
 */
export function mergeHlc(
  local: Hlc,
  remote: Hlc,
  wallNs: string | bigint | number,
): Hlc {
  const wall = asBigInt(wallNs);
  const lp = asBigInt(local.physicalNs);
  const rp = asBigInt(remote.physicalNs);
  const maxP = lp > rp ? (lp > wall ? lp : wall) : rp > wall ? rp : wall;

  if (maxP > lp && maxP > rp) {
    return hlc(maxP, 0);
  }
  if (lp === rp && lp === maxP) {
    return hlc(maxP, Math.max(local.logical, remote.logical) + 1);
  }
  if (lp === maxP) {
    return hlc(maxP, local.logical + 1);
  }
  return hlc(maxP, remote.logical + 1);
}

export interface ServerHlcMergeResult {
  hlc: Hlc;
  skewCapped: boolean;
}

/**
 * Authoritative server merge: never advances physical beyond wall+maxSkew from client.
 * Excess client skew increments only via capped physical + logical progression.
 */
export function mergeServerHlc(
  server: Hlc,
  client: Hlc,
  wallNs: string | bigint | number,
  maxSkewNs: string | bigint | number,
): ServerHlcMergeResult {
  const wall = asBigInt(wallNs);
  const maxSkew = asBigInt(maxSkewNs);
  const clientP = asBigInt(client.physicalNs);
  const cap = wall + maxSkew;
  let skewCapped = false;
  let effectiveClient = client;
  if (clientP > cap) {
    skewCapped = true;
    effectiveClient = hlc(cap, client.logical);
  }
  return {
    hlc: mergeHlc(server, effectiveClient, wall),
    skewCapped,
  };
}

/** Lexicographic tie-break helpers for concurrent LWW. */
export function compareOrigin(
  a: { deviceId: string; opId: string },
  b: { deviceId: string; opId: string },
): HlcCompare {
  if (a.deviceId < b.deviceId) return -1;
  if (a.deviceId > b.deviceId) return 1;
  if (a.opId < b.opId) return -1;
  if (a.opId > b.opId) return 1;
  return 0;
}

/**
 * Total order for concurrent LWW: HLC, then deviceId, then opId.
 * Returns true if `a` wins over `b`.
 */
export function lwwWins(
  a: { hlc: Hlc; deviceId: string; opId: string },
  b: { hlc: Hlc; deviceId: string; opId: string },
): boolean {
  const c = compareHlc(a.hlc, b.hlc);
  if (c !== 0) return c > 0;
  return compareOrigin(a, b) > 0;
}

export function nowWallNs(date: Date = new Date()): string {
  return (BigInt(date.getTime()) * 1_000_000n).toString();
}

export function zeroHlc(): Hlc {
  return hlc(0, 0);
}
