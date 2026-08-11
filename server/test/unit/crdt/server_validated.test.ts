import { describe, expect, it } from 'vitest';
import {
  arbitrateUniqueValue,
  validateStateTransition,
  PAYMENT_STATE_MACHINE,
} from '../../../src/crdt/server_validated.js';

describe('server_arbitrated unique', () => {
  it('accepts first claim', () => {
    const r = arbitrateUniqueValue({
      currentOwner: null,
      requestedValue: 'alice',
      requestDeviceId: 'A',
    });
    expect(r.accepted).toBe(true);
  });

  it('rejects concurrent duplicate username', () => {
    const r = arbitrateUniqueValue({
      currentOwner: { deviceId: 'A', value: 'alice' },
      requestedValue: 'alice',
      requestDeviceId: 'B',
    });
    expect(r.accepted).toBe(false);
    expect(r.code).toBe('UNIQUE_CONFLICT');
  });
});

describe('server_state_machine payment', () => {
  it('allows pending -> authorized', () => {
    expect(
      validateStateTransition(PAYMENT_STATE_MACHINE, 'pending', 'authorized'),
    ).toEqual({ ok: true });
  });

  it('rejects settled -> pending', () => {
    const r = validateStateTransition(
      PAYMENT_STATE_MACHINE,
      'settled',
      'pending',
    );
    expect(r.ok).toBe(false);
  });
});
