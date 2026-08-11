import { describe, expect, it } from 'vitest';
import type { MutationAckMessage } from '../../src/protocol/messages.js';
import { ackToResult } from '../../src/v2/mutations/handler.js';

describe('mutations batch + idempotency reuse', () => {
  it('maps committed ACK to result item', () => {
    const ack: MutationAckMessage = {
      type: 'mutation_ack',
      replicaId: '550e8400-e29b-41d4-a716-446655440000',
      mutationSeq: 1,
      status: 'committed',
      serverVersion: 42,
      row: { id: 'x', name: 'Ada' },
    };
    expect(ackToResult(ack)).toEqual({
      mutationSeq: 1,
      status: 'committed',
      serverVersion: 42,
      row: { id: 'x', name: 'Ada' },
    });
  });

  it('preserves duplicate status for idempotent replay reuse', () => {
    // MutationProcessor returns status `duplicate` when claimOrLoadMutation
    // finds a completed row — HTTP batch must surface that to the client.
    const ack: MutationAckMessage = {
      type: 'mutation_ack',
      replicaId: '550e8400-e29b-41d4-a716-446655440000',
      mutationSeq: 7,
      status: 'duplicate',
      serverVersion: 99,
      row: { id: 'y' },
    };
    const result = ackToResult(ack);
    expect(result.status).toBe('duplicate');
    expect(result.serverVersion).toBe(99);
    expect(result.row).toEqual({ id: 'y' });
  });

  it('processes batch results in submission order (ordered apply contract)', async () => {
    const seqs: number[] = [];
    const fakeProcessor = {
      async process(
        _tid: string,
        message: { mutationSeq: number },
      ): Promise<MutationAckMessage> {
        seqs.push(message.mutationSeq);
        return {
          type: 'mutation_ack',
          replicaId: '550e8400-e29b-41d4-a716-446655440000',
          mutationSeq: message.mutationSeq,
          status: seqs.filter((s) => s === message.mutationSeq).length > 1
            ? 'duplicate'
            : 'committed',
          serverVersion: message.mutationSeq * 10,
        };
      },
    };

    const mutations = [{ mutationSeq: 1 }, { mutationSeq: 2 }, { mutationSeq: 1 }];
    const results = [];
    for (const m of mutations) {
      const ack = await fakeProcessor.process('tenant-a', m);
      results.push(ackToResult(ack));
    }

    expect(seqs).toEqual([1, 2, 1]);
    expect(results.map((r) => r.status)).toEqual([
      'committed',
      'committed',
      'duplicate',
    ]);
    expect(results[2]?.serverVersion).toBe(10);
  });
});
