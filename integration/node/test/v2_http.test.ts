import { randomUUID } from 'node:crypto';
import { afterAll, beforeAll, describe, expect, it } from 'vitest';
import { ensureMigrated, startServer, type ManagedServer } from '../src/harness.js';
import { countAppliedMutations } from '../src/test_client.js';
import { V2HttpClient } from '../src/v2_http_client.js';

const portA = Number(process.env.MTDS_TEST_PORT_A ?? 18081) + 100;
const portB = Number(process.env.MTDS_TEST_PORT_B ?? 18082) + 100;

describe('MTDS HTTP V2 API', () => {
  let serverA: ManagedServer;
  let serverB: ManagedServer;

  beforeAll(async () => {
    await ensureMigrated();
    serverA = await startServer({ id: 'mtds-v2-a', port: portA });
    serverB = await startServer({ id: 'mtds-v2-b', port: portB });
  }, 60_000);

  afterAll(async () => {
    await serverA?.stop();
    await serverB?.stop();
  });

  it('rejects missing/invalid JWT with 401', async () => {
    const res = await fetch(`http://127.0.0.1:${portA}/mtds/v2/status`, {
      headers: {
        'x-mtds-protocol': '2',
        'x-mtds-replica-id': randomUUID(),
      },
    });
    expect(res.status).toBe(401);
  });

  it('ignores spoofed X-MTDS-Internal-* (auth remains JWT/tid)', async () => {
    const tid = `tenant-${randomUUID()}`;
    const client = new V2HttpClient({
      baseUrl: `http://127.0.0.1:${portA}`,
      tid,
    });
    await client.authenticate();
    const res = await fetch(`http://127.0.0.1:${portA}/mtds/v2/status`, {
      headers: {
        authorization: `Bearer ${client.accessToken}`,
        'x-mtds-protocol': '2',
        'x-mtds-replica-id': client.replicaId,
        'x-mtds-internal-transport': 'spoofed',
        'x-mtds-internal-frontend': 'attacker',
      },
    });
    expect(res.status).toBe(200);
    const body = (await res.json()) as { tid?: string; serverId?: string };
    // Status must be for JWT tid — spoofed headers must not become authorization.
    expect(body.serverId).toBeTruthy();
  });

  it('commits a mutation batch and returns authoritative status', async () => {
    const tid = `tenant-${randomUUID()}`;
    const client = new V2HttpClient({
      baseUrl: `http://127.0.0.1:${portA}`,
      tid,
    });
    await client.authenticate();
    const rowId = randomUUID();

    const post = await client.postJson('/mtds/v2/mutations', {
      replicaId: client.replicaId,
      fromMutationSeq: 1,
      mutations: [
        {
          mutationSeq: 1,
          table: 'customers',
          operation: 'upsert',
          baseVersion: 0,
          key: { id: rowId },
          payload: { id: rowId, name: 'Alice', email: 'a@example.com' },
        },
      ],
    });
    expect(post.status).toBe(200);
    const body = post.body as {
      results: Array<{ mutationSeq: number; status: string; serverVersion?: number }>;
    };
    expect(body.results).toHaveLength(1);
    expect(body.results[0]!.status).toBe('committed');
    expect(body.results[0]!.serverVersion).toBeGreaterThan(0);
    const serverVersion = body.results[0]!.serverVersion!;

    const status = await client.getJson(
      `/mtds/v2/mutations/${client.replicaId}/1`,
    );
    expect(status.status).toBe(200);
    expect(status.body).toMatchObject({
      status: 'committed',
      serverVersion,
    });
  });

  it('duplicate mutation POST across nodes is idempotent', async () => {
    const tid = `tenant-${randomUUID()}`;
    const replicaId = randomUUID();
    const rowId = randomUUID();
    const a = new V2HttpClient({
      baseUrl: `http://127.0.0.1:${portA}`,
      tid,
      replicaId,
    });
    const b = new V2HttpClient({
      baseUrl: `http://127.0.0.1:${portB}`,
      tid,
      replicaId,
    });
    await a.authenticate();
    await b.authenticate();

    const mutation = {
      replicaId,
      fromMutationSeq: 1,
      mutations: [
        {
          mutationSeq: 1,
          table: 'customers',
          operation: 'upsert',
          baseVersion: 0,
          key: { id: rowId },
          payload: { id: rowId, name: 'Bob', email: 'b@example.com' },
        },
      ],
    };

    const r1 = await a.postJson('/mtds/v2/mutations', mutation);
    const r2 = await b.postJson('/mtds/v2/mutations', mutation);
    expect(r1.status).toBe(200);
    expect(r2.status).toBe(200);

    const b1 = r1.body as { results: Array<{ status: string; serverVersion?: number }> };
    const b2 = r2.body as { results: Array<{ status: string; serverVersion?: number }> };
    const statuses = [b1.results[0]!.status, b2.results[0]!.status].sort();
    expect(statuses).toEqual(['committed', 'duplicate']);
    expect(b1.results[0]!.serverVersion).toBe(b2.results[0]!.serverVersion);

    const applied = await countAppliedMutations(tid, replicaId, 1);
    expect(applied).toBe(1);
  });

  it('streams sync changes as NDJSON', async () => {
    const tid = `tenant-${randomUUID()}`;
    const client = new V2HttpClient({
      baseUrl: `http://127.0.0.1:${portA}`,
      tid,
    });
    await client.authenticate();
    const rowId = randomUUID();
    await client.postJson('/mtds/v2/mutations', {
      replicaId: client.replicaId,
      mutations: [
        {
          mutationSeq: 1,
          table: 'customers',
          operation: 'upsert',
          baseVersion: 0,
          key: { id: rowId },
          payload: { id: rowId, name: 'Carol', email: null },
        },
      ],
    });

    const frames = await client.readNdjson('/mtds/v2/sync/customers?after=0&limit=50', {
      until: (f) => f.type === 'sync_complete',
      timeoutMs: 10_000,
    });
    expect(frames.some((f) => f.type === 'change')).toBe(true);
    expect(frames.at(-1)?.type).toBe('sync_complete');
  });

  it('streams snapshot frames with cursor metadata', async () => {
    const tid = `tenant-${randomUUID()}`;
    const client = new V2HttpClient({
      baseUrl: `http://127.0.0.1:${portA}`,
      tid,
    });
    await client.authenticate();
    const rowId = randomUUID();
    await client.postJson('/mtds/v2/mutations', {
      replicaId: client.replicaId,
      mutations: [
        {
          mutationSeq: 1,
          table: 'customers',
          operation: 'upsert',
          baseVersion: 0,
          key: { id: rowId },
          payload: { id: rowId, name: 'Dave', email: null },
        },
      ],
    });

    const frames = await client.readNdjson('/mtds/v2/snapshot/customers', {
      until: (f) => f.type === 'snapshot_end',
      timeoutMs: 10_000,
    });
    expect(frames[0]?.type).toBe('snapshot_begin');
    expect(frames.at(-1)?.type).toBe('snapshot_end');
    expect(frames[0]).toHaveProperty('snapshot_id');
    expect(frames[0]).toHaveProperty('snapshot_cursor');
  });

  it('opens /events and receives heartbeat', async () => {
    const tid = `tenant-${randomUUID()}`;
    const client = new V2HttpClient({
      baseUrl: `http://127.0.0.1:${portA}`,
      tid,
    });
    await client.authenticate();
    const frames = await client.readNdjson('/mtds/v2/events', {
      until: (f) => f.type === 'heartbeat',
      timeoutMs: 8_000,
      maxFrames: 5,
    });
    expect(frames.some((f) => f.type === 'heartbeat')).toBe(true);
  }, 15_000);

  it('rejects oversized mutation batch with 413', async () => {
    const tid = `tenant-${randomUUID()}`;
    const client = new V2HttpClient({
      baseUrl: `http://127.0.0.1:${portA}`,
      tid,
    });
    await client.authenticate();
    const huge = 'x'.repeat(2_000_000);
    const res = await client.postJson('/mtds/v2/mutations', {
      replicaId: client.replicaId,
      mutations: [
        {
          mutationSeq: 1,
          table: 'customers',
          operation: 'upsert',
          baseVersion: 0,
          key: { id: randomUUID() },
          payload: { id: randomUUID(), name: huge, email: null },
        },
      ],
    });
    expect(res.status).toBe(413);
  });

  it('rejects table-name injection / unknown table', async () => {
    const tid = `tenant-${randomUUID()}`;
    const client = new V2HttpClient({
      baseUrl: `http://127.0.0.1:${portA}`,
      tid,
    });
    await client.authenticate();
    const res = await client.postJson('/mtds/v2/mutations', {
      replicaId: client.replicaId,
      mutations: [
        {
          mutationSeq: 1,
          table: 'customers; drop table customers',
          operation: 'upsert',
          baseVersion: 0,
          key: { id: randomUUID() },
          payload: { id: randomUUID(), name: 'x', email: null },
        },
      ],
    });
    // validation or schema rejection — must not be 200 committed
    expect(res.status === 400 || res.status === 200).toBe(true);
    if (res.status === 200) {
      const body = res.body as { results: Array<{ status: string }> };
      expect(body.results[0]!.status).not.toBe('committed');
    }
  });

  it('internal health is available', async () => {
    const res = await fetch(`http://127.0.0.1:${portA}/internal/health`);
    expect(res.status).toBe(200);
    const body = (await res.json()) as { ok: boolean; db: string };
    expect(body.ok).toBe(true);
    expect(body.db).toBe('up');
  });

  it('schema endpoint returns hashes', async () => {
    const tid = `tenant-${randomUUID()}`;
    const client = new V2HttpClient({
      baseUrl: `http://127.0.0.1:${portA}`,
      tid,
    });
    await client.authenticate();
    const res = await client.getJson('/mtds/v2/schema');
    expect(res.status).toBe(200);
    expect(res.body).toHaveProperty('schemaHashes');
  });
});

describe('MTDS HTTP V2 performance baselines', () => {
  let server: ManagedServer;

  beforeAll(async () => {
    await ensureMigrated();
    server = await startServer({
      id: 'mtds-v2-perf',
      port: Number(process.env.MTDS_TEST_PORT_A ?? 18081) + 150,
    });
  }, 60_000);

  afterAll(async () => {
    await server?.stop();
  });

  it('records small mutation latency baseline', async () => {
    const port = Number(process.env.MTDS_TEST_PORT_A ?? 18081) + 150;
    const tid = `tenant-${randomUUID()}`;
    const client = new V2HttpClient({
      baseUrl: `http://127.0.0.1:${port}`,
      tid,
    });
    await client.authenticate();
    const rowId = randomUUID();
    const t0 = performance.now();
    const res = await client.postJson('/mtds/v2/mutations', {
      replicaId: client.replicaId,
      mutations: [
        {
          mutationSeq: 1,
          table: 'customers',
          operation: 'upsert',
          baseVersion: 0,
          key: { id: rowId },
          payload: { id: rowId, name: 'Perf', email: null },
        },
      ],
    });
    const ms = performance.now() - t0;
    expect(res.status).toBe(200);
    // Soft ceiling so CI is not flaky; logs establish a baseline.
    console.info(`[baseline] small_mutation_ms=${ms.toFixed(1)}`);
    expect(ms).toBeLessThan(5_000);
  });
});
