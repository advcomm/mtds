/**
 * Server-validated policies: unique arbitration + state machines.
 * These are requests, not convergent CRDT merges.
 */

export class ServerArbitrationError extends Error {
  constructor(
    message: string,
    readonly code:
      | 'UNIQUE_CONFLICT'
      | 'STATE_TRANSITION_INVALID'
      | 'STATE_MACHINE_REJECTED',
  ) {
    super(message);
    this.name = 'ServerArbitrationError';
  }
}

export interface UniqueArbitrationResult {
  accepted: boolean;
  value: unknown;
  winnerDeviceId?: string;
  code?: string;
}

/**
 * Decide unique field ownership. First authoritative claim wins;
 * concurrent duplicate value from another device is rejected.
 */
export function arbitrateUniqueValue(args: {
  currentOwner: { deviceId: string; value: unknown } | null;
  requestedValue: unknown;
  requestDeviceId: string;
}): UniqueArbitrationResult {
  const { currentOwner, requestedValue, requestDeviceId } = args;
  if (!currentOwner) {
    return { accepted: true, value: requestedValue, winnerDeviceId: requestDeviceId };
  }
  if (
    currentOwner.value === requestedValue &&
    currentOwner.deviceId !== requestDeviceId
  ) {
    return {
      accepted: false,
      value: currentOwner.value,
      winnerDeviceId: currentOwner.deviceId,
      code: 'UNIQUE_CONFLICT',
    };
  }
  if (currentOwner.deviceId === requestDeviceId) {
    return {
      accepted: true,
      value: requestedValue,
      winnerDeviceId: requestDeviceId,
    };
  }
  // Different value owned by someone else — treat as assign if uniqueness is on
  // the value space only; uniqueness collision is same value.
  return {
    accepted: true,
    value: requestedValue,
    winnerDeviceId: requestDeviceId,
  };
}

export interface StateMachineDef {
  initial: string;
  transitions: Record<string, string[]>;
}

export function validateStateTransition(
  def: StateMachineDef,
  current: string | null,
  next: string,
): { ok: true } | { ok: false; code: string; message: string } {
  const from = current ?? def.initial;
  if (from === next) {
    return { ok: true }; // idempotent
  }
  const allowed = def.transitions[from] ?? [];
  if (!allowed.includes(next)) {
    return {
      ok: false,
      code: 'STATE_TRANSITION_INVALID',
      message: `Invalid transition ${from} -> ${next}`,
    };
  }
  return { ok: true };
}

/** Example financial payment state machine. */
export const PAYMENT_STATE_MACHINE: StateMachineDef = {
  initial: 'pending',
  transitions: {
    pending: ['authorized', 'cancelled'],
    authorized: ['captured', 'cancelled'],
    captured: ['settled'],
    settled: [],
    cancelled: [],
  },
};
