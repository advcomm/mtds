import { randomUUID } from 'node:crypto';
import { afterAll, beforeAll, describe, expect, it } from 'vitest';
import {
  ensureMigrated,
  startServer,
  type ManagedServer,
} from '../src/harness.js';
import { withDb } from '../src/test_client.js';
import { V3HttpClient } from '../src/v3_http_client.js';
import { runReplicationRetention } from '../../../server/src/v3/retention.js';
import { createPool } from '../../../server/src/postgres/pool.js';
import { createLogger } from '../../../server/src/observability/logger.js';
import { bumpGeneration } from '../../../server/src/v3/generation.js';
import { issueCursor, subscriptionHash, tenantHash } from '../../../server/src/v3/cursor.js';
import { DATABASE_URL, TEST_JWT } from '../src/test_client.js';

const port = Number(process.env.MTDS_TEST_PORT_A ?? 18081) + 200;

describe('MTDS HTTP V3 replication', () => {
  let server: ManagedServer;

  beforeAll(async () => {
    await ensureMigrated();
    server = await startServer({ id: 'mtds-v3-a', port });
  }, 60_000);

  afterAll(async () => {
    await server?.stop();
  });

  it('pulls bootstrap cursor then multi-table batch as one commit (ordering)', async () => {
    const tid = `tenant-${randomUUID()}`;
    const client = new V3HttpClient({
      baseUrl: `http://127.0.0.1:${port}`,
      tid,
    });
    await client.authenticate();

    const customerId = randomUUID();
    const orderId = randomUUID();

    const mut = await client.mutate([
      {
        mutationSeq: 1,
        table: 'customers',
        operation: 'upsert',
        baseVersion: 0,
        key: { id: customerId },
        payload: { id: customerId, name: 'Parent', email: 'p@example.com' },
      },
      {
        mutationSeq: 2,
        table: 'orders',
        operation: 'upsert',
        baseVersion: 0,
        key: { id: orderId },
        payload: {
          id: orderId,
          customer_id: customerId,
          status: 'open',
          total_cents: 100,
        },
      },
    ]);
    expect(mut.status).toBe(200);

    const commits = await withDb(async (db) => {
      const r = await db.query(
        `SELECT commit_seq, operation_count
         FROM mtds_commit_log WHERE tenant_id = $1
         ORDER BY commit_seq`,
        [tid],
      );
      return r.rows;
    });
    expect(commits).toHaveLength(1);
    expect(Number(commits[0]!.operation_count)).toBe(2);

    const pull = await client.pull({ cursor: null });
    expect(pull.status).toBe(200);
    const body = pull.body as {
      transactions: Array<{ operations: unknown[]; commitSeq: number }>;
      nextCursor: string;
      hasMore: boolean;
    };
    expect(body.transactions).toHaveLength(1);
    expect(body.transactions[0]!.operations).toHaveLength(2);
    expect(body.nextCursor.startsWith('mtds3.')).toBe(true);

    // Second pull from nextCursor returns empty (case C cursor persisted).
    const pull2 = await client.pull({ cursor: body.nextCursor });
    expect(pull2.status).toBe(200);
    const body2 = pull2.body as { transactions: unknown[] };
    expect(body2.transactions).toHaveLength(0);
  });

  it('deduplicates retry of same op_id (case D)', async () => {
    const tid = `tenant-${randomUUID()}`;
    const client = new V3HttpClient({
      baseUrl: `http://127.0.0.1:${port}`,
      tid,
    });
    await client.authenticate();
    const rowId = randomUUID();
    const mutation = {
      mutationSeq: 1,
      table: 'customers',
      operation: 'upsert',
      baseVersion: 0,
      key: { id: rowId },
      payload: { id: rowId, name: 'Dup', email: null },
    };
    const first = await client.mutate([mutation]);
    expect(first.status).toBe(200);
    const second = await client.mutate([mutation]);
    expect(second.status).toBe(200);
    const results = (second.body as { results: Array<{ status: string }> })
      .results;
    expect(results[0]!.status).toBe('duplicate');

    const streamCount = await withDb(async (db) => {
      const r = await db.query(
        `SELECT count(*)::int AS c FROM mtds_stream_change
         WHERE tenant_id = $1 AND origin_replica_id = $2::uuid
           AND origin_mutation_seq = 1`,
        [tid, client.replicaId],
      );
      return r.rows[0]!.c as number;
    });
    expect(streamCount).toBe(1);
  });

  it('rejects tampered cursor with INVALID_CURSOR (case I)', async () => {
    const tid = `tenant-${randomUUID()}`;
    const client = new V3HttpClient({
      baseUrl: `http://127.0.0.1:${port}`,
      tid,
    });
    await client.authenticate();
    const pull = await client.pull({
      cursor: 'mtds3.this-is-not-a-valid-hmac-cursor-payloadxx',
    });
    expect(pull.status).toBe(400);
    const err = (pull.body as { error: { code: string } }).error;
    expect(err.code).toBe('INVALID_CURSOR');
  });

  it('returns CURSOR_GENERATION_EXPIRED after generation bump (case H)', async () => {
    const tid = `tenant-${randomUUID()}`;
    const client = new V3HttpClient({
      baseUrl: `http://127.0.0.1:${port}`,
      tid,
    });
    await client.authenticate();
    const rowId = randomUUID();
    await client.mutate([
      {
        mutationSeq: 1,
        table: 'customers',
        operation: 'upsert',
        baseVersion: 0,
        key: { id: rowId },
        payload: { id: rowId, name: 'Gen', email: null },
      },
    ]);
    const pull1 = await client.pull({ cursor: null });
    const cursor = (pull1.body as { nextCursor: string }).nextCursor;

    await withDb(async (db) => {
      await db.query('BEGIN');
      await bumpGeneration(db, tid, 'test_restore');
      await db.query('COMMIT');
    });

    const pull2 = await client.pull({ cursor });
    expect(pull2.status).toBe(409);
    const err = (pull2.body as { error: { code: string; recovery?: string } })
      .error;
    expect(err.code).toBe('CURSOR_GENERATION_EXPIRED');
    expect(err.recovery).toBe('RESNAPSHOT');
  });

  it('returns CURSOR_EXPIRED when history is GC’d (case G)', async () => {
    const tid = `tenant-${randomUUID()}`;
    const client = new V3HttpClient({
      baseUrl: `http://127.0.0.1:${port}`,
      tid,
    });
    await client.authenticate();
    const rowId = randomUUID();
    await client.mutate([
      {
        mutationSeq: 1,
        table: 'customers',
        operation: 'upsert',
        baseVersion: 0,
        key: { id: rowId },
        payload: { id: rowId, name: 'Retain', email: null },
      },
    ]);
    const pull1 = await client.pull({ cursor: null });
    const cursor = (pull1.body as { nextCursor: string }).nextCursor;

    // Age the commit and run retention with 0-day effective cutoff via direct retained bump.
    await withDb(async (db) => {
      await db.query(
        `UPDATE mtds_commit_log SET created_at = now() - interval '90 days'
         WHERE tenant_id = $1`,
        [tid],
      );
      await db.query(
        `UPDATE mtds_device SET revoked = true WHERE tenant_id = $1`,
        [tid],
      );
    });

    const pool = createPool(DATABASE_URL, createLogger('error'));
    try {
      const result = await runReplicationRetention({
        pool,
        retentionDays: 1,
        respectDeviceHints: true,
      });
      expect(result.commitsDeleted).toBeGreaterThanOrEqual(1);
    } finally {
      await pool.end();
    }

    const pull2 = await client.pull({ cursor });
    expect(pull2.status).toBe(409);
    const err = (pull2.body as { error: { code: string; recovery?: string } })
      .error;
    expect(err.code).toBe('CURSOR_EXPIRED');
    expect(err.recovery).toBe('RESNAPSHOT');
  });

  it('snapshot issues a continuation cursor without gap', async () => {
    const tid = `tenant-${randomUUID()}`;
    const client = new V3HttpClient({
      baseUrl: `http://127.0.0.1:${port}`,
      tid,
    });
    await client.authenticate();
    const rowId = randomUUID();
    await client.mutate([
      {
        mutationSeq: 1,
        table: 'customers',
        operation: 'upsert',
        baseVersion: 0,
        key: { id: rowId },
        payload: { id: rowId, name: 'Snap', email: null },
      },
    ]);

    const snap = await client.snapshot();
    expect(snap.status).toBe(200);
    const body = snap.body as {
      cursor: string;
      tables: Array<{ table: string; rows: unknown[] }>;
    };
    expect(body.cursor.startsWith('mtds3.')).toBe(true);
    const customers = body.tables.find((t) => t.table === 'customers');
    expect(customers?.rows.length).toBeGreaterThanOrEqual(1);

    const pull = await client.pull({ cursor: body.cursor });
    expect(pull.status).toBe(200);
    const txs = (pull.body as { transactions: unknown[] }).transactions;
    expect(txs).toHaveLength(0);
  });

  it('rejects tenant mismatch for foreign cursor', async () => {
    const secret = TEST_JWT.secret;
    const foreign = issueCursor(secret, {
      clusterEpoch: 1n,
      subscriptionHash: subscriptionHash('default'),
      generation: 1n,
      commitSeq: 1n,
      tenantHash: tenantHash('other-tenant'),
    });
    const tid = `tenant-${randomUUID()}`;
    const client = new V3HttpClient({
      baseUrl: `http://127.0.0.1:${port}`,
      tid,
    });
    await client.authenticate();
    // Ensure cluster epoch / generation rows exist.
    await client.pull({ cursor: null });
    const pull = await client.pull({ cursor: foreign });
    expect([400, 409]).toContain(pull.status);
    const code = (pull.body as { error: { code: string } }).error.code;
    expect(code).toBe('CURSOR_TENANT_MISMATCH');
  });
});
