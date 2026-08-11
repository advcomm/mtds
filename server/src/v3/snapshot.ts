import type { PgPool } from '../postgres/pool.js';
import { schemaRegistry } from '../schema/registry.js';
import {
  DEFAULT_SUBSCRIPTION_ID,
  issueCursor,
  subscriptionHash,
  tenantHash,
} from './cursor.js';
import { getClusterMeta, loadTenantReplication } from './generation.js';

export interface SnapshotV3Options {
  pool: PgPool;
  cursorSecret: string;
  tenantId: string;
  subscriptionId?: string;
  tables?: string[];
  batchSize: number;
}

export interface SnapshotV3TableBatch {
  table: string;
  rows: Array<Record<string, unknown>>;
}

export interface SnapshotV3Result {
  /** Cursor representing continuation immediately AFTER this consistent snapshot. */
  cursor: string;
  generation: number;
  commitSeq: number;
  commitTsNs: string;
  subscriptionId: string;
  tables: SnapshotV3TableBatch[];
}

/**
 * Take a tenant-wide consistent snapshot under one READ ONLY transaction and
 * issue a cursor at the current commit_seq boundary (exclusive watermark).
 *
 * Incremental pull with that cursor will not see a gap relative to exported rows.
 */
export async function takeSnapshotV3(
  options: SnapshotV3Options,
): Promise<SnapshotV3Result> {
  const subscriptionId = options.subscriptionId ?? DEFAULT_SUBSCRIPTION_ID;
  const tables =
    options.tables ??
    (['customers', 'orders', 'order_items'] as const).map(String);

  for (const t of tables) {
    schemaRegistry.assertCompatible(t, undefined);
  }

  const client = await options.pool.connect();
  try {
    // Ensure tenant row exists outside the read-only snapshot transaction.
    await client.query(
      `INSERT INTO mtds_tenant_replication (tenant_id)
       VALUES ($1)
       ON CONFLICT (tenant_id) DO NOTHING`,
      [options.tenantId],
    );

    await client.query('BEGIN ISOLATION LEVEL REPEATABLE READ READ ONLY');

    const cluster = await getClusterMeta(client);
    const tenantResult = await client.query<{
      generation: string;
      next_commit_seq: string;
    }>(
      `SELECT generation::text, next_commit_seq::text
       FROM mtds_tenant_replication WHERE tenant_id = $1`,
      [options.tenantId],
    );
    const tenant = tenantResult.rows[0]!;
    const generation = BigInt(tenant.generation);
    // Cursor after all commits with seq < next_commit_seq, i.e. last assigned.
    const afterCommitSeq = BigInt(tenant.next_commit_seq) - 1n;
    const commitSeq = afterCommitSeq < 0n ? 0n : afterCommitSeq;

    let commitTsNs = '0';
    if (commitSeq > 0n) {
      const ts = await client.query<{ commit_ts_ns: string }>(
        `SELECT commit_ts_ns::text FROM mtds_commit_log
         WHERE tenant_id = $1 AND generation = $2 AND commit_seq = $3`,
        [options.tenantId, generation.toString(), commitSeq.toString()],
      );
      commitTsNs = ts.rows[0]?.commit_ts_ns ?? '0';
    }

    const tableBatches: SnapshotV3TableBatch[] = [];
    for (const table of tables) {
      const rowsResult = await client.query(
        `SELECT * FROM ${table}
         WHERE tenant_id = $1 AND mtds_deleted_at IS NULL
         ORDER BY id`,
        [options.tenantId],
      );
      const rows = rowsResult.rows.map((row) => {
        const data = row as Record<string, unknown>;
        const { tenant_id: _tid, ...rest } = data;
        void _tid;
        return rest;
      });
      tableBatches.push({ table, rows });
    }

    await client.query('COMMIT');

    const cursor = issueCursor(options.cursorSecret, {
      clusterEpoch: cluster.clusterEpoch,
      subscriptionHash: subscriptionHash(subscriptionId),
      generation,
      commitSeq,
      tenantHash: tenantHash(options.tenantId),
    });

    return {
      cursor,
      generation: Number(generation),
      commitSeq: Number(commitSeq),
      commitTsNs,
      subscriptionId,
      tables: tableBatches,
    };
  } catch (err) {
    try {
      await client.query('ROLLBACK');
    } catch {
      // ignore
    }
    throw err;
  } finally {
    client.release();
  }
}

/** Thin wrapper kept for typing convenience. */
export async function loadTenantState(pool: PgPool, tenantId: string) {
  return loadTenantReplication(pool, tenantId);
}
