import { describe, expect, it } from 'vitest';
import { lwwRemoveWins } from '../../src/conflict/lww.js';

describe('lww_remove_wins', () => {
  it('applies upsert when no row exists', () => {
    const d = lwwRemoveWins.decide(null, {
      operation: 'upsert',
      baseVersion: 0,
      payload: { name: 'A' },
    });
    expect(d.action).toBe('apply');
  });

  it('applies delete on live row', () => {
    const d = lwwRemoveWins.decide(
      { version: 5, deleted: false, data: { id: '1' } },
      { operation: 'delete', baseVersion: 5, payload: null },
    );
    expect(d.action).toBe('apply');
  });

  it('rejects stale upsert that would resurrect a delete', () => {
    const d = lwwRemoveWins.decide(
      { version: 10, deleted: true, data: { id: '1' } },
      { operation: 'upsert', baseVersion: 5, payload: { name: 'Z' } },
    );
    expect(d.action).toBe('reject');
    if (d.action === 'reject') expect(d.code).toBe('remove_wins');
  });

  it('rejects upsert resurrection after delete even with equal base', () => {
    const d = lwwRemoveWins.decide(
      { version: 10, deleted: true, data: { id: '1' } },
      { operation: 'upsert', baseVersion: 10, payload: { name: 'Z' } },
    );
    expect(d.action).toBe('reject');
  });

  it('applies LWW upsert on live row', () => {
    const d = lwwRemoveWins.decide(
      { version: 3, deleted: false, data: { id: '1', name: 'old' } },
      { operation: 'upsert', baseVersion: 3, payload: { name: 'new' } },
    );
    expect(d.action).toBe('apply');
  });
});
