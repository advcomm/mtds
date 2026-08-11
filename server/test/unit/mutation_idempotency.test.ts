import { describe, expect, it } from 'vitest';
import type { MutationAckMessage } from '../../src/protocol/messages.js';

/**
 * Pure helpers mirroring claim/complete semantics for unit coverage without Postgres.
 */
function resolveDuplicateAck(
  stored: MutationAckMessage,
  storedStatus: 'completed' | 'rejected',
): MutationAckMessage {
  if (storedStatus === 'completed') {
    return { ...stored, status: 'duplicate' };
  }
  return stored;
}

describe('mutation idempotency helpers', () => {
  it('marks completed replay as duplicate while preserving serverVersion', () => {
    const stored: MutationAckMessage = {
      type: 'mutation_ack',
      replicaId: '550e8400-e29b-41d4-a716-446655440000',
      mutationSeq: 7,
      status: 'committed',
      serverVersion: 42,
      row: { id: 'x', name: 'Ada' },
    };
    const ack = resolveDuplicateAck(stored, 'completed');
    expect(ack.status).toBe('duplicate');
    expect(ack.serverVersion).toBe(42);
    expect(ack.row).toEqual(stored.row);
  });

  it('preserves rejection semantics on replay', () => {
    const stored: MutationAckMessage = {
      type: 'mutation_ack',
      replicaId: '550e8400-e29b-41d4-a716-446655440000',
      mutationSeq: 8,
      status: 'conflict',
      code: 'remove_wins',
      message: 'blocked',
    };
    const ack = resolveDuplicateAck(stored, 'rejected');
    expect(ack.status).toBe('conflict');
    expect(ack.code).toBe('remove_wins');
  });
});
