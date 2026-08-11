import type { PgPool } from '../postgres/pool.js';
import { schemaRegistry, type AllowedTable } from '../schema/registry.js';

export interface SnapshotOptions {
  pool: PgPool;
  tenantId: string;
  table: string;
  batchSize: number;
  schemaHash?: string;
}

export interface SnapshotResult {
  cursor: number;
  rows: Array<Record<string, unknown>>;
}

/**
 * Transactionally consistent snapshot for V1 test datasets:
 * capture max change-log cursor and live rows in one READ ONLY transaction.
 */
export async function takeSnapshot(
  options: SnapshotOptions,
): Promise<SnapshotResult> {
  const table = schemaRegistry.assertCompatible(
    options.table,
    options.schemaHash,
  );

  const client = await options.pool.connect();
  try {
    await client.query('BEGIN READ ONLY');

    const cursorResult = await client.query<{ m: string | null }>(
      `SELECT MAX(server_version)::text AS m
       FROM mtds_change_log
       WHERE tenant_id = $1 AND table_name = $2`,
      [options.tenantId, table],
    );
    const cursor = Number(cursorResult.rows[0]?.m ?? 0);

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

    await client.query('COMMIT');
    return { cursor, rows };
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

export function chunkRows<T>(rows: T[], batchSize: number): T[][] {
  if (rows.length === 0) return [[]];
  const batches: T[][] = [];
  for (let i = 0; i < rows.length; i += batchSize) {
    batches.push(rows.slice(i, i + batchSize));
  }
  return batches;
}

export type { AllowedTable };
