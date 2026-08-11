import { createHash } from 'node:crypto';
import { describe, expect, it } from 'vitest';

/**
 * Client-side server selection hashing (documented for shared fixtures / Dart parity).
 * primaryIndex = H % N
 * secondaryCandidate = H % (N-1); secondaryIndex = candidate >= primary ? candidate+1 : candidate
 */
export function serverSelectionIndexes(
  tid: string,
  serverCount: number,
): { primaryIndex: number; secondaryIndex: number | null } {
  if (serverCount < 1) throw new Error('serverCount must be >= 1');
  const digest = createHash('sha256').update(tid, 'utf8').digest();
  // unsigned big-endian integer mod N using BigInt
  let h = 0n;
  for (const byte of digest) {
    h = (h << 8n) + BigInt(byte);
  }
  const n = BigInt(serverCount);
  const primaryIndex = Number(h % n);
  if (serverCount === 1) {
    return { primaryIndex, secondaryIndex: null };
  }
  const secondaryCandidate = Number(h % BigInt(serverCount - 1));
  const secondaryIndex =
    secondaryCandidate >= primaryIndex
      ? secondaryCandidate + 1
      : secondaryCandidate;
  return { primaryIndex, secondaryIndex };
}

describe('server selection hashing', () => {
  it('handles N=1', () => {
    const r = serverSelectionIndexes('tenant-a', 1);
    expect(r.primaryIndex).toBe(0);
    expect(r.secondaryIndex).toBeNull();
  });

  it('handles N=2 with distinct indexes', () => {
    const r = serverSelectionIndexes('tenant-a', 2);
    expect(r.secondaryIndex).not.toBeNull();
    expect(r.secondaryIndex).not.toBe(r.primaryIndex);
    expect([0, 1]).toContain(r.primaryIndex);
    expect([0, 1]).toContain(r.secondaryIndex!);
  });

  it('is deterministic', () => {
    expect(serverSelectionIndexes('acme', 5)).toEqual(
      serverSelectionIndexes('acme', 5),
    );
  });

  it('covers larger N without colliding primary/secondary', () => {
    for (const tid of ['a', 'b', 'c', 'tenant-42', 'über']) {
      const r = serverSelectionIndexes(tid, 7);
      expect(r.primaryIndex).toBeGreaterThanOrEqual(0);
      expect(r.primaryIndex).toBeLessThan(7);
      expect(r.secondaryIndex).not.toBe(r.primaryIndex);
    }
  });
});
