import type { Hlc } from '../causal/hlc.js';
import type { CausalContext } from '../causal/context.js';
import type { FieldPolicyName } from './policies.js';
import { assertSupportedPolicy } from './policies.js';
import {
  applyLwwAssign,
  decodeLww,
  encodeLww,
  materializeLww,
  type LwwRegisterState,
} from './lww_register.js';
import {
  applyMvAssign,
  decodeMv,
  encodeMv,
  materializeMv,
  type MvRegisterState,
} from './mv_register.js';
import {
  applyGIncrement,
  decodeGCounter,
  encodeGCounter,
  emptyGCounter,
  type GCounterState,
} from './g_counter.js';
import {
  applyPnOp,
  decodePnCounter,
  encodePnCounter,
  emptyPnCounter,
  type PnCounterState,
} from './pn_counter.js';
import {
  applyOrSetOp,
  decodeOrSet,
  encodeOrSet,
  materializeOrSet,
  emptyOrSet,
  type OrSetState,
} from './or_set.js';
import {
  applyRemoveWinsSetOp,
  decodeRemoveWinsSet,
  encodeRemoveWinsSet,
  materializeRemoveWinsSet,
  emptyRemoveWinsSet,
  type RemoveWinsSetState,
} from './remove_wins_set.js';
import {
  applyMapCrdtOp,
  decodeMapCrdt,
  encodeMapCrdt,
  emptyMapCrdt,
  type MapCrdtState,
} from './map_crdt.js';
import {
  applyLifecycleOp,
  decodeLifecycle,
  encodeLifecycle,
  emptyLifecycle,
  type LifecycleState,
} from './lifecycle.js';
import {
  arbitrateUniqueValue,
  validateStateTransition,
  PAYMENT_STATE_MACHINE,
  ServerArbitrationError,
} from './server_validated.js';

export type FieldCrdtState =
  | LwwRegisterState
  | MvRegisterState
  | GCounterState
  | PnCounterState
  | OrSetState
  | RemoveWinsSetState
  | MapCrdtState
  | LifecycleState
  | { policy: 'server_arbitrated'; value: unknown; ownerDeviceId: string }
  | { policy: 'server_state_machine'; value: string };

export interface FieldMutationEnvelope {
  opId: string;
  deviceId: string;
  deviceSeq: number;
  deviceEpoch?: number;
  hlc: Hlc;
  causalContext?: CausalContext | null;
  table: string;
  field: string;
  policy: FieldPolicyName;
  operation: string;
  /** Policy-specific payload */
  payload: Record<string, unknown>;
}

export interface FieldApplyResult {
  state: FieldCrdtState;
  materialized: unknown;
  rejected?: { code: string; message: string };
}

export function decodeFieldState(
  policy: FieldPolicyName,
  raw: unknown,
): FieldCrdtState {
  assertSupportedPolicy(policy);
  switch (policy) {
    case 'lww_register':
      return (
        decodeLww(raw) ?? {
          policy: 'lww_register',
          value: null,
          origin: {
            opId: '',
            deviceId: '',
            deviceSeq: 0,
            hlc: { physicalNs: '0', logical: 0 },
          },
        }
      );
    case 'mv_register':
      return decodeMv(raw);
    case 'g_counter':
      return decodeGCounter(raw);
    case 'pn_counter':
      return decodePnCounter(raw);
    case 'add_wins_or_set':
      return decodeOrSet(raw);
    case 'remove_wins_set':
      return decodeRemoveWinsSet(raw);
    case 'map_crdt':
      return decodeMapCrdt(raw);
    case 'remove_wins_lifecycle':
      return decodeLifecycle(raw);
    case 'server_arbitrated': {
      const o = (raw ?? {}) as Record<string, unknown>;
      return {
        policy: 'server_arbitrated',
        value: o.value ?? null,
        ownerDeviceId: String(o.ownerDeviceId ?? ''),
      };
    }
    case 'server_state_machine': {
      const o = (raw ?? {}) as Record<string, unknown>;
      return {
        policy: 'server_state_machine',
        value: String(o.value ?? 'pending'),
      };
    }
    default:
      throw new Error(`decode unsupported: ${policy}`);
  }
}

export function encodeFieldState(state: FieldCrdtState): unknown {
  switch (state.policy) {
    case 'lww_register':
      return encodeLww(state);
    case 'mv_register':
      return encodeMv(state);
    case 'g_counter':
      return encodeGCounter(state);
    case 'pn_counter':
      return encodePnCounter(state);
    case 'add_wins_or_set':
      return encodeOrSet(state);
    case 'remove_wins_set':
      return encodeRemoveWinsSet(state);
    case 'map_crdt':
      return encodeMapCrdt(state);
    case 'remove_wins_lifecycle':
      return encodeLifecycle(state);
    case 'server_arbitrated':
    case 'server_state_machine':
      return state;
    default:
      return state;
  }
}

export function materializeField(state: FieldCrdtState): unknown {
  switch (state.policy) {
    case 'lww_register':
      return materializeLww(state);
    case 'mv_register':
      return materializeMv(state);
    case 'g_counter':
    case 'pn_counter':
      return state.value;
    case 'add_wins_or_set':
      return materializeOrSet(state);
    case 'remove_wins_set':
      return materializeRemoveWinsSet(state);
    case 'map_crdt':
      return state.value;
    case 'remove_wins_lifecycle':
      return { deleted: state.deleted, generation: state.generation };
    case 'server_arbitrated':
    case 'server_state_machine':
      return state.value;
    default:
      return null;
  }
}

/**
 * Apply one semantic field mutation against prior CRDT state.
 */
export function applyFieldMutation(
  priorRaw: unknown,
  mut: FieldMutationEnvelope,
): FieldApplyResult {
  assertSupportedPolicy(mut.policy);
  const prior = decodeFieldState(mut.policy, priorRaw);

  switch (mut.policy) {
    case 'lww_register': {
      const state = applyLwwAssign(
        prior.policy === 'lww_register' && prior.origin.opId
          ? prior
          : null,
        {
          opId: mut.opId,
          deviceId: mut.deviceId,
          deviceSeq: mut.deviceSeq,
          hlc: mut.hlc,
          value: mut.payload.value,
          observed: mut.causalContext?.observed,
          happensAfter: mut.causalContext?.observed,
        },
      );
      return { state, materialized: materializeLww(state) };
    }
    case 'mv_register': {
      const base =
        prior.policy === 'mv_register' ? prior : decodeMv(null);
      const state = applyMvAssign(base, {
        opId: mut.opId,
        deviceId: mut.deviceId,
        deviceSeq: mut.deviceSeq,
        hlc: mut.hlc,
        value: mut.payload.value,
        observed: (mut.payload.observed as string[]) ??
          mut.causalContext?.observed,
      });
      return { state, materialized: materializeMv(state) };
    }
    case 'g_counter': {
      const base =
        prior.policy === 'g_counter' ? prior : emptyGCounter();
      const state = applyGIncrement(base, {
        opId: mut.opId,
        deviceId: mut.deviceId,
        delta: Number(mut.payload.delta ?? 0),
      });
      return { state, materialized: state.value };
    }
    case 'pn_counter': {
      const base =
        prior.policy === 'pn_counter' ? prior : emptyPnCounter();
      const kind =
        mut.operation === 'decrement' || mut.payload.kind === 'decrement'
          ? 'decrement'
          : 'increment';
      const state = applyPnOp(base, {
        opId: mut.opId,
        deviceId: mut.deviceId,
        kind,
        delta: Number(mut.payload.delta ?? 0),
      });
      return { state, materialized: state.value };
    }
    case 'add_wins_or_set': {
      const base =
        prior.policy === 'add_wins_or_set' ? prior : emptyOrSet();
      if (mut.operation === 'remove' || mut.payload.kind === 'remove') {
        const state = applyOrSetOp(base, {
          opId: mut.opId,
          kind: 'remove',
          element: String(mut.payload.element ?? mut.payload.value),
          observedTags: (mut.payload.observedTags as string[]) ?? [],
        });
        return { state, materialized: materializeOrSet(state) };
      }
      const element = String(mut.payload.element ?? mut.payload.value);
      const state = applyOrSetOp(base, {
        opId: mut.opId,
        kind: 'add',
        element,
        tag: String(mut.payload.tag ?? mut.opId),
      });
      return { state, materialized: materializeOrSet(state) };
    }
    case 'remove_wins_set': {
      const base =
        prior.policy === 'remove_wins_set' ? prior : emptyRemoveWinsSet();
      if (mut.operation === 'remove' || mut.payload.kind === 'remove') {
        const state = applyRemoveWinsSetOp(base, {
          opId: mut.opId,
          kind: 'remove',
          element: String(mut.payload.element ?? mut.payload.value),
          hlc: mut.hlc,
        });
        return { state, materialized: materializeRemoveWinsSet(state) };
      }
      const state = applyRemoveWinsSetOp(base, {
        opId: mut.opId,
        kind: 'add',
        element: String(mut.payload.element ?? mut.payload.value),
        tag: String(mut.payload.tag ?? mut.opId),
        hlc: mut.hlc,
        observedRemoves: mut.payload.observedRemoves as string[] | undefined,
      });
      return { state, materialized: materializeRemoveWinsSet(state) };
    }
    case 'map_crdt': {
      const base = prior.policy === 'map_crdt' ? prior : emptyMapCrdt();
      const state = applyMapCrdtOp(base, {
        opId: mut.opId,
        path: String(mut.payload.path ?? mut.field),
        kind: mut.operation === 'remove' || mut.payload.kind === 'remove'
          ? 'remove'
          : 'set',
        value: mut.payload.value,
        hlc: mut.hlc,
        deviceId: mut.deviceId,
      });
      return { state, materialized: state.value };
    }
    case 'remove_wins_lifecycle': {
      const base =
        prior.policy === 'remove_wins_lifecycle'
          ? prior
          : emptyLifecycle();
      const kind = (mut.operation || mut.payload.kind || 'update') as
        | 'update'
        | 'delete'
        | 'restore';
      const state = applyLifecycleOp(base, {
        opId: mut.opId,
        kind,
        generation: Number(mut.payload.generation ?? base.generation),
        hlc: mut.hlc,
      });
      return {
        state,
        materialized: {
          deleted: state.deleted,
          generation: state.generation,
        },
      };
    }
    case 'server_arbitrated': {
      const current =
        prior.policy === 'server_arbitrated' && prior.ownerDeviceId
          ? { deviceId: prior.ownerDeviceId, value: prior.value }
          : null;
      const decision = arbitrateUniqueValue({
        currentOwner: current,
        requestedValue: mut.payload.value,
        requestDeviceId: mut.deviceId,
      });
      if (!decision.accepted) {
        return {
          state: prior as FieldCrdtState,
          materialized: current?.value ?? null,
          rejected: {
            code: decision.code ?? 'UNIQUE_CONFLICT',
            message: 'Unique value already claimed',
          },
        };
      }
      const state: FieldCrdtState = {
        policy: 'server_arbitrated',
        value: decision.value,
        ownerDeviceId: mut.deviceId,
      };
      return { state, materialized: decision.value };
    }
    case 'server_state_machine': {
      const current =
        prior.policy === 'server_state_machine' ? prior.value : null;
      const next = String(mut.payload.value ?? mut.payload.next);
      const check = validateStateTransition(
        PAYMENT_STATE_MACHINE,
        current,
        next,
      );
      if (!check.ok) {
        return {
          state: (prior.policy === 'server_state_machine'
            ? prior
            : { policy: 'server_state_machine', value: current ?? 'pending' }),
          materialized: current ?? 'pending',
          rejected: { code: check.code, message: check.message },
        };
      }
      const state: FieldCrdtState = {
        policy: 'server_state_machine',
        value: next,
      };
      return { state, materialized: next };
    }
    default:
      throw new ServerArbitrationError(
        `Unhandled policy ${mut.policy}`,
        'STATE_MACHINE_REJECTED',
      );
  }
}
