import { createHash } from 'node:crypto';
import { describe, expect, it } from 'vitest';
import {
  CursorError,
  DEFAULT_SUBSCRIPTION_ID,
  cursorFingerprint,
  issueCursor,
  parseCursor,
  subscriptionHash,
  tenantHash,
  validateCursor,
} from '../../src/v3/cursor.js';

const SECRET = 'test-cursor-hmac-secret-key';

describe('v3 opaque cursor', () => {
  it('round-trips issue/parse', () => {
    const token = issueCursor(SECRET, {
      clusterEpoch: 27n,
      subscriptionHash: subscriptionHash(DEFAULT_SUBSCRIPTION_ID),
      generation: 3n,
      commitSeq: 1001n,
      tenantHash: tenantHash('tenant-a'),
    });
    expect(token.startsWith('mtds3.')).toBe(true);
    const payload = parseCursor(SECRET, token);
    expect(payload.clusterEpoch).toBe(27n);
    expect(payload.generation).toBe(3n);
    expect(payload.commitSeq).toBe(1001n);
  });

  it('rejects tampered payload (INVALID_CURSOR)', () => {
    const token = issueCursor(SECRET, {
      clusterEpoch: 1n,
      subscriptionHash: subscriptionHash('default'),
      generation: 1n,
      commitSeq: 5n,
      tenantHash: tenantHash('t1'),
    });
    const broken = token.slice(0, -4) + 'xxxx';
    expect(() => parseCursor(SECRET, broken)).toThrow(CursorError);
    try {
      parseCursor(SECRET, broken);
    } catch (err) {
      expect((err as CursorError).code).toBe('INVALID_CURSOR');
    }
  });

  it('rejects wrong HMAC secret', () => {
    const token = issueCursor(SECRET, {
      clusterEpoch: 1n,
      subscriptionHash: 1,
      generation: 1n,
      commitSeq: 1n,
      tenantHash: 1n,
    });
    expect(() => parseCursor('other-secret-value-xx', token)).toThrow(
      CursorError,
    );
  });

  it('detects tenant mismatch', () => {
    const token = issueCursor(SECRET, {
      clusterEpoch: 1n,
      subscriptionHash: subscriptionHash('default'),
      generation: 1n,
      commitSeq: 10n,
      tenantHash: tenantHash('tenant-a'),
    });
    expect(() =>
      validateCursor({
        secret: SECRET,
        cursor: token,
        tenantId: 'tenant-b',
        subscriptionId: 'default',
        clusterEpoch: 1n,
        currentGeneration: 1n,
        retainedCommitSeq: 1n,
      }),
    ).toThrowError(/CURSOR_TENANT_MISMATCH|tenant/i);
  });

  it('detects generation expiry', () => {
    const token = issueCursor(SECRET, {
      clusterEpoch: 1n,
      subscriptionHash: subscriptionHash('default'),
      generation: 1n,
      commitSeq: 10n,
      tenantHash: tenantHash('tenant-a'),
    });
    try {
      validateCursor({
        secret: SECRET,
        cursor: token,
        tenantId: 'tenant-a',
        subscriptionId: 'default',
        clusterEpoch: 1n,
        currentGeneration: 2n,
        retainedCommitSeq: 1n,
      });
      expect.fail('expected throw');
    } catch (err) {
      expect(err).toBeInstanceOf(CursorError);
      expect((err as CursorError).code).toBe('CURSOR_GENERATION_EXPIRED');
      expect((err as CursorError).recovery).toBe('RESNAPSHOT');
    }
  });

  it('detects retention expiry', () => {
    const token = issueCursor(SECRET, {
      clusterEpoch: 1n,
      subscriptionHash: subscriptionHash('default'),
      generation: 1n,
      commitSeq: 5n,
      tenantHash: tenantHash('tenant-a'),
    });
    try {
      validateCursor({
        secret: SECRET,
        cursor: token,
        tenantId: 'tenant-a',
        subscriptionId: 'default',
        clusterEpoch: 1n,
        currentGeneration: 1n,
        retainedCommitSeq: 10n,
      });
      expect.fail('expected throw');
    } catch (err) {
      expect((err as CursorError).code).toBe('CURSOR_EXPIRED');
      expect((err as CursorError).recovery).toBe('RESNAPSHOT');
    }
  });

  it('allows bootstrap null cursor', () => {
    const v = validateCursor({
      secret: SECRET,
      cursor: null,
      tenantId: 'tenant-a',
      subscriptionId: 'default',
      clusterEpoch: 1n,
      currentGeneration: 1n,
      retainedCommitSeq: 1n,
      allowBootstrap: true,
    });
    expect(v.isBootstrap).toBe(true);
    expect(v.afterCommitSeq).toBe(0n);
  });

  it('fingerprint is short and stable', () => {
    const token = issueCursor(SECRET, {
      clusterEpoch: 1n,
      subscriptionHash: 1,
      generation: 1n,
      commitSeq: 1n,
      tenantHash: 1n,
    });
    const fp = cursorFingerprint(token);
    expect(fp).toHaveLength(12);
    expect(fp).toBe(
      createHash('sha256').update(token, 'utf8').digest('hex').slice(0, 12),
    );
  });
});
