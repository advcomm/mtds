import type { PgPool } from '../postgres/pool.js';
import type { ChangeMessage } from '../protocol/messages.js';
import { schemaRegistry } from '../schema/registry.js';
import { type ChangeLogRow, toChangeMessage } from './change_log.js';

export interface PullOptions {
  pool: PgPool;
  tenantId: string;
  table: string;
  cursor: number;
  batchSize: number;
  schemaHash?: string;
}

export interface PullResult {
  changes: ChangeMessage[];
  cursor: number;
  exhausted: boolean;
}

export async function pullChanges(options: PullOptions): Promise<PullResult> {
  const table = schemaRegistry.assertCompatible(
    options.table,
    options.schemaHash,
  );

  const result = await options.pool.query<ChangeLogRow>(
    `SELECT server_version, tenant_id, table_name, row_key, operation,
            origin_replica_id, origin_mutation_seq, payload, schema_hash
     FROM mtds_change_log
     WHERE tenant_id = $1
       AND table_name = $2
       AND server_version > $3
     ORDER BY server_version ASC
     LIMIT $4`,
    [options.tenantId, table, options.cursor, options.batchSize],
  );

  const changes = result.rows.map(toChangeMessage);
  const last = changes[changes.length - 1];
  return {
    changes,
    cursor: last ? last.serverVersion : options.cursor,
    exhausted: changes.length < options.batchSize,
  };
}

export async function maxServerVersion(
  pool: PgPool,
  tenantId: string,
  table: string,
): Promise<number> {
  const result = await pool.query<{ m: string | null }>(
    `SELECT MAX(server_version)::text AS m
     FROM mtds_change_log
     WHERE tenant_id = $1 AND table_name = $2`,
    [tenantId, table],
  );
  return Number(result.rows[0]?.m ?? 0);
}
