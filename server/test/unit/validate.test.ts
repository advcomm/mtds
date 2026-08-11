import { describe, expect, it } from 'vitest';
import {
  parseClientMessage,
  ProtocolValidationError,
} from '../../src/protocol/validate.js';

describe('protocol validate', () => {
  it('parses hello', () => {
    const msg = parseClientMessage(
      {
        type: 'hello',
        protocolVersion: 1,
        replicaId: '550e8400-e29b-41d4-a716-446655440000',
        tid: 'tenant-a',
      },
      1_000_000,
    );
    expect(msg.type).toBe('hello');
  });

  it('parses mutation', () => {
    const msg = parseClientMessage(
      JSON.stringify({
        type: 'mutation',
        replicaId: '550e8400-e29b-41d4-a716-446655440000',
        mutationSeq: 1,
        table: 'customers',
        operation: 'upsert',
        key: { id: '550e8400-e29b-41d4-a716-446655440001' },
        baseVersion: 0,
        payload: { name: 'Ada' },
      }),
      1_000_000,
    );
    expect(msg.type).toBe('mutation');
  });

  it('rejects oversized messages', () => {
    expect(() => parseClientMessage('{"type":"ping"}', 5)).toThrow(
      ProtocolValidationError,
    );
  });

  it('rejects invalid JSON', () => {
    expect(() => parseClientMessage('{', 1000)).toThrow(ProtocolValidationError);
  });

  it('rejects unknown message type', () => {
    expect(() =>
      parseClientMessage({ type: 'nope' }, 1000),
    ).toThrow(ProtocolValidationError);
  });
});
