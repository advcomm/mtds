import { readFileSync } from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { describe, expect, it } from 'vitest';
import {
  compareHlc,
  mergeHlc,
  mergeServerHlc,
  tickHlc,
  type Hlc,
} from '../../../src/causal/hlc.js';
import { applyLwwAssign } from '../../../src/crdt/lww_register.js';
import { applyMvAssign, materializeMv } from '../../../src/crdt/mv_register.js';
import { applyGIncrement, emptyGCounter } from '../../../src/crdt/g_counter.js';
import { applyPnOp, emptyPnCounter } from '../../../src/crdt/pn_counter.js';
import { applyOrSetOp, emptyOrSet, materializeOrSet } from '../../../src/crdt/or_set.js';
import {
  applyRemoveWinsSetOp,
  emptyRemoveWinsSet,
  materializeRemoveWinsSet,
} from '../../../src/crdt/remove_wins_set.js';
import { foldLifecycle, type LifecycleOp } from '../../../src/crdt/lifecycle.js';
import {
  applyMapCrdtOp,
  emptyMapCrdt,
  type MapCrdtOp,
} from '../../../src/crdt/map_crdt.js';

const fixturesDir = path.resolve(
  path.dirname(fileURLToPath(import.meta.url)),
  '../../../../protocol/fixtures/v3/crdt',
);

function loadFixture<T>(name: string): T {
  return JSON.parse(readFileSync(path.join(fixturesDir, name), 'utf8')) as T;
}

function permutations<T>(items: T[]): T[][] {
  if (items.length <= 1) return [items];
  const out: T[][] = [];
  for (let i = 0; i < items.length; i++) {
    const rest = [...items.slice(0, i), ...items.slice(i + 1)];
    for (const p of permutations(rest)) {
      out.push([items[i]!, ...p]);
    }
  }
  return out;
}

describe('shared CRDT vectors — HLC', () => {
  const fixture = loadFixture<{
    cases: Array<Record<string, unknown>>;
  }>('hlc.json');

  for (const c of fixture.cases) {
    it(String(c.id), () => {
      if (c.op === 'compare') {
        expect(compareHlc(c.a as Hlc, c.b as Hlc)).toBe(c.expected);
      } else if (c.op === 'tick') {
        expect(tickHlc(c.local as Hlc, c.wallNs as string)).toEqual(
          c.expected,
        );
      } else if (c.op === 'merge') {
        expect(
          mergeHlc(c.local as Hlc, c.remote as Hlc, c.wallNs as string),
        ).toEqual(c.expected);
      } else if (c.op === 'serverMerge') {
        const result = mergeServerHlc(
          c.server as Hlc,
          c.client as Hlc,
          c.wallNs as string,
          c.maxSkewNs as string,
        );
        expect(result.hlc).toEqual(c.expected);
        expect(result.skewCapped).toBe(Boolean(c.skewCapped));
      }
    });
  }
});

describe('shared CRDT vectors — LWW register', () => {
  const fixture = loadFixture<{
    cases: Array<{
      id: string;
      ops: Array<Record<string, unknown>>;
      permutations?: boolean;
      expectedValue: unknown;
    }>;
  }>('lww_register.json');

  for (const c of fixture.cases) {
    it(c.id, () => {
      const orders = c.permutations ? permutations(c.ops) : [c.ops];
      for (const order of orders) {
        let state = null as ReturnType<typeof applyLwwAssign> | null;
        for (const op of order) {
          state = applyLwwAssign(state, op as never);
        }
        expect(state?.value).toEqual(c.expectedValue);
      }
    });
  }
});

describe('shared CRDT vectors — MV register', () => {
  const fixture = loadFixture<{
    cases: Array<{
      id: string;
      ops: Array<Record<string, unknown>>;
      permutations?: boolean;
      expectedValues: unknown[];
      hasConflict: boolean;
    }>;
  }>('mv_register.json');

  for (const c of fixture.cases) {
    it(c.id, () => {
      const orders = c.permutations ? permutations(c.ops) : [c.ops];
      for (const order of orders) {
        let state = applyMvAssign(
          { policy: 'mv_register', values: [] },
          order[0] as never,
        );
        for (const op of order.slice(1)) {
          state = applyMvAssign(state, op as never);
        }
        const mat = materializeMv(state);
        expect(mat.values).toEqual(c.expectedValues);
        expect(mat.hasConflict).toBe(c.hasConflict);
      }
    });
  }
});

describe('shared CRDT vectors — G-counter', () => {
  const fixture = loadFixture<{
    cases: Array<{
      id: string;
      ops: Array<Record<string, unknown>>;
      permutations?: boolean;
      duplicates?: string[];
      expectedValue: number;
    }>;
  }>('g_counter.json');

  for (const c of fixture.cases) {
    it(c.id, () => {
      const orders = c.permutations ? permutations(c.ops) : [c.ops];
      for (const order of orders) {
        let state = emptyGCounter();
        for (const op of order) {
          state = applyGIncrement(state, op as never);
        }
        for (const dup of c.duplicates ?? []) {
          const original = order.find((o) => o.opId === dup);
          if (original) {
            state = applyGIncrement(state, original as never);
          }
        }
        expect(state.value).toBe(c.expectedValue);
      }
    });
  }
});

describe('shared CRDT vectors — PN-counter', () => {
  const fixture = loadFixture<{
    cases: Array<{
      id: string;
      ops: Array<Record<string, unknown>>;
      permutations?: boolean;
      duplicates?: string[];
      expectedValue: number;
    }>;
  }>('pn_counter.json');

  for (const c of fixture.cases) {
    it(c.id, () => {
      const orders = c.permutations ? permutations(c.ops) : [c.ops];
      for (const order of orders) {
        let state = emptyPnCounter();
        for (const op of order) {
          state = applyPnOp(state, op as never);
        }
        for (const dup of c.duplicates ?? []) {
          const original = order.find((o) => o.opId === dup);
          if (original) state = applyPnOp(state, original as never);
        }
        expect(state.value).toBe(c.expectedValue);
      }
    });
  }
});

describe('shared CRDT vectors — OR-set', () => {
  const fixture = loadFixture<{
    cases: Array<{
      id: string;
      ops: Array<Record<string, unknown>>;
      permutations?: boolean;
      expectedElements: string[];
    }>;
  }>('or_set.json');

  for (const c of fixture.cases) {
    it(c.id, () => {
      const orders = c.permutations ? permutations(c.ops) : [c.ops];
      for (const order of orders) {
        let state = emptyOrSet();
        for (const op of order) {
          state = applyOrSetOp(state, op as never);
        }
        expect(materializeOrSet(state)).toEqual(c.expectedElements);
      }
    });
  }
});

describe('shared CRDT vectors — remove-wins set', () => {
  const fixture = loadFixture<{
    cases: Array<{
      id: string;
      ops: Array<Record<string, unknown>>;
      permutations?: boolean;
      expectedElements: string[];
    }>;
  }>('remove_wins_set.json');

  for (const c of fixture.cases) {
    it(c.id, () => {
      const orders = c.permutations ? permutations(c.ops) : [c.ops];
      for (const order of orders) {
        let state = emptyRemoveWinsSet();
        for (const op of order) {
          state = applyRemoveWinsSetOp(state, op as never);
        }
        expect(materializeRemoveWinsSet(state)).toEqual(c.expectedElements);
      }
    });
  }
});

describe('shared CRDT vectors — lifecycle', () => {
  const fixture = loadFixture<{
    cases: Array<{
      id: string;
      ops: LifecycleOp[];
      permutations?: boolean;
      expected: {
        deleted: boolean;
        generation: number;
        staleRejected?: boolean;
      };
    }>;
  }>('lifecycle.json');

  for (const c of fixture.cases) {
    it(c.id, () => {
      const orders = c.permutations ? permutations(c.ops) : [c.ops];
      for (const order of orders) {
        const state = foldLifecycle(order);
        expect(state.deleted).toBe(c.expected.deleted);
        expect(state.generation).toBe(c.expected.generation);
        if (c.expected.staleRejected != null) {
          expect(state.staleRejected).toBe(c.expected.staleRejected);
        }
      }
    });
  }
});

describe('shared CRDT vectors — map CRDT', () => {
  const fixture = loadFixture<{
    cases: Array<{
      id: string;
      ops: MapCrdtOp[];
      permutations?: boolean;
      expectedObject: Record<string, unknown>;
    }>;
  }>('map_crdt.json');

  for (const c of fixture.cases) {
    it(c.id, () => {
      const orders = c.permutations ? permutations(c.ops) : [c.ops];
      for (const order of orders) {
        let state = emptyMapCrdt();
        for (const op of order) {
          state = applyMapCrdtOp(state, op);
        }
        expect(state.value).toEqual(c.expectedObject);
      }
    });
  }
});
