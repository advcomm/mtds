import type { PgClient } from '../postgres/pool.js';
import type { MutationAckMessage, MutationMessage, RowKey } from '../protocol/messages.js';
import {
  type AllowedTable,
  SchemaError,
  schemaRegistry,
} from '../schema/registry.js';
import { lwwRemoveWins } from '../conflict/lww.js';
import { insertChangeLog } from '../replication/change_log.js';
import type { StreamOperation } from '../v3/commit_log.js';
import { claimOrLoadMutation, completeMutation } from './idempotency.js';
import { metrics } from '../observability/metrics.js';

interface LoadedRow {
  version: number;
  deleted: boolean;
  data: Record<string, unknown>;
}

export function requireUuidKey(key: RowKey): string {
  const id = key.id;
  if (typeof id !== 'string') {
    throw new Error('row key must include string id');
  }
  return id;
}

export async function loadRow(
  client: PgClient,
  table: AllowedTable,
  tenantId: string,
  id: string,
): Promise<LoadedRow | null> {
  const result = await client.query(
    `SELECT * FROM ${table} WHERE tenant_id = $1 AND id = $2::uuid`,
    [tenantId, id],
  );
  const row = result.rows[0] as Record<string, unknown> | undefined;
  if (!row) return null;
  const version = Number(row.mtds_lastupdated_ts ?? 0);
  const deletedAt = row.mtds_deleted_at;
  return {
    version,
    deleted: deletedAt != null,
    data: row,
  };
}

export function stripMeta(row: Record<string, unknown>): Record<string, unknown> {
  const out: Record<string, unknown> = {};
  for (const [k, v] of Object.entries(row)) {
    if (k === 'tenant_id') continue;
    out[k] = v;
  }
  return out;
}

export async function applyUpsert(
  client: PgClient,
  table: AllowedTable,
  tenantId: string,
  id: string,
  payload: Record<string, unknown>,
  serverVersion: number,
): Promise<Record<string, unknown>> {
  if (table === 'customers') {
    const name = String(payload.name ?? '');
    const email = payload.email == null ? null : String(payload.email);
    const result = await client.query(
      `INSERT INTO customers (
         tenant_id, id, name, email, mtds_lastupdated_ts, mtds_deleted_at
       ) VALUES ($1, $2::uuid, $3, $4, $5, NULL)
       ON CONFLICT (tenant_id, id) DO UPDATE SET
         name = EXCLUDED.name,
         email = EXCLUDED.email,
         mtds_lastupdated_ts = EXCLUDED.mtds_lastupdated_ts,
         mtds_deleted_at = NULL
       RETURNING *`,
      [tenantId, id, name, email, serverVersion],
    );
    return stripMeta(result.rows[0] as Record<string, unknown>);
  }

  if (table === 'orders') {
    const customerId = String(payload.customer_id ?? '');
    const status = String(payload.status ?? 'open');
    const totalCents = Number(payload.total_cents ?? 0);
    const result = await client.query(
      `INSERT INTO orders (
         tenant_id, id, customer_id, status, total_cents,
         mtds_lastupdated_ts, mtds_deleted_at
       ) VALUES ($1, $2::uuid, $3::uuid, $4, $5, $6, NULL)
       ON CONFLICT (tenant_id, id) DO UPDATE SET
         customer_id = EXCLUDED.customer_id,
         status = EXCLUDED.status,
         total_cents = EXCLUDED.total_cents,
         mtds_lastupdated_ts = EXCLUDED.mtds_lastupdated_ts,
         mtds_deleted_at = NULL
       RETURNING *`,
      [tenantId, id, customerId, status, totalCents, serverVersion],
    );
    return stripMeta(result.rows[0] as Record<string, unknown>);
  }

  const orderId = String(payload.order_id ?? '');
  const sku = String(payload.sku ?? '');
  const quantity = Number(payload.quantity ?? 1);
  const unitPriceCents = Number(payload.unit_price_cents ?? 0);
  const result = await client.query(
    `INSERT INTO order_items (
       tenant_id, id, order_id, sku, quantity, unit_price_cents,
       mtds_lastupdated_ts, mtds_deleted_at
     ) VALUES ($1, $2::uuid, $3::uuid, $4, $5, $6, $7, NULL)
     ON CONFLICT (tenant_id, id) DO UPDATE SET
       order_id = EXCLUDED.order_id,
       sku = EXCLUDED.sku,
       quantity = EXCLUDED.quantity,
       unit_price_cents = EXCLUDED.unit_price_cents,
       mtds_lastupdated_ts = EXCLUDED.mtds_lastupdated_ts,
       mtds_deleted_at = NULL
     RETURNING *`,
    [tenantId, id, orderId, sku, quantity, unitPriceCents, serverVersion],
  );
  return stripMeta(result.rows[0] as Record<string, unknown>);
}

export async function applyDelete(
  client: PgClient,
  table: AllowedTable,
  tenantId: string,
  id: string,
  serverVersion: number,
): Promise<Record<string, unknown> | null> {
  const updated = await client.query(
    `UPDATE ${table}
     SET mtds_lastupdated_ts = $3,
         mtds_deleted_at = $3
     WHERE tenant_id = $1 AND id = $2::uuid
     RETURNING *`,
    [tenantId, id, serverVersion],
  );
  if ((updated.rowCount ?? 0) > 0) {
    return stripMeta(updated.rows[0] as Record<string, unknown>);
  }

  let insertSql: string;
  let params: unknown[];
  if (table === 'customers') {
    insertSql = `INSERT INTO customers (
        tenant_id, id, name, email, mtds_lastupdated_ts, mtds_deleted_at
      ) VALUES ($1, $2::uuid, '', NULL, $3, $3) RETURNING *`;
    params = [tenantId, id, serverVersion];
  } else if (table === 'orders') {
    insertSql = `INSERT INTO orders (
        tenant_id, id, customer_id, status, total_cents,
        mtds_lastupdated_ts, mtds_deleted_at
      ) VALUES (
        $1, $2::uuid, '00000000-0000-0000-0000-000000000000', 'deleted', 0, $3, $3
      ) RETURNING *`;
    params = [tenantId, id, serverVersion];
  } else {
    insertSql = `INSERT INTO order_items (
        tenant_id, id, order_id, sku, quantity, unit_price_cents,
        mtds_lastupdated_ts, mtds_deleted_at
      ) VALUES (
        $1, $2::uuid, '00000000-0000-0000-0000-000000000000', '', 0, 0, $3, $3
      ) RETURNING *`;
    params = [tenantId, id, serverVersion];
  }

  const inserted = await client.query(insertSql, params);
  return stripMeta(inserted.rows[0] as Record<string, unknown>);
}

export type ApplyOneResult =
  | { kind: 'ack'; ack: MutationAckMessage; streamOp?: StreamOperation }
  | { kind: 'duplicate'; ack: MutationAckMessage }
  | { kind: 'in_progress'; ack: MutationAckMessage };

/**
 * Apply a single mutation inside an open PostgreSQL transaction.
 * When [deferCommitLog] is true, successful ops are returned as streamOps
 * for the caller to coalesce into one appendCommit.
 */
export async function applyOneMutationInTxn(
  client: PgClient,
  tenantId: string,
  message: MutationMessage,
  _options: { deferStreamCommit: boolean },
): Promise<ApplyOneResult> {
  const claim = await claimOrLoadMutation(
    client,
    tenantId,
    message.replicaId,
    message.mutationSeq,
  );

  if (claim.kind === 'duplicate') {
    metrics.duplicateMutations += 1;
    return { kind: 'duplicate', ack: claim.ack };
  }
  if (claim.kind === 'in_progress') {
    return {
      kind: 'in_progress',
      ack: {
        type: 'mutation_ack',
        replicaId: message.replicaId,
        mutationSeq: message.mutationSeq,
        status: 'rejected',
        code: 'in_progress',
        message: 'Mutation claim unavailable; retry',
      },
    };
  }

  let table: AllowedTable;
  try {
    table = schemaRegistry.assertCompatible(message.table, message.schemaHash);
  } catch (err) {
    metrics.schemaMismatches += 1;
    const code = err instanceof SchemaError ? err.code : 'schema_error';
    const ack: MutationAckMessage = {
      type: 'mutation_ack',
      replicaId: message.replicaId,
      mutationSeq: message.mutationSeq,
      status: 'rejected',
      code,
      message: err instanceof Error ? err.message : 'schema error',
    };
    await completeMutation(
      client,
      tenantId,
      message.replicaId,
      message.mutationSeq,
      ack,
    );
    return { kind: 'ack', ack };
  }

  const id = requireUuidKey(message.key);
  const current = await loadRow(client, table, tenantId, id);
  const decision = lwwRemoveWins.decide(
    current
      ? {
          version: current.version,
          deleted: current.deleted,
          data: current.data,
        }
      : null,
    {
      operation: message.operation,
      baseVersion: message.baseVersion,
      payload: message.payload ?? null,
    },
  );

  if (decision.action === 'reject') {
    const ack: MutationAckMessage = {
      type: 'mutation_ack',
      replicaId: message.replicaId,
      mutationSeq: message.mutationSeq,
      status: 'conflict',
      code: decision.code,
      message: decision.reason,
      serverVersion: current?.version,
      row: current ? stripMeta(current.data) : null,
    };
    await completeMutation(
      client,
      tenantId,
      message.replicaId,
      message.mutationSeq,
      ack,
    );
    return { kind: 'ack', ack };
  }

  const versionResult = await client.query<{ v: string }>(
    `SELECT nextval('mtds_change_seq')::text AS v`,
  );
  const serverVersion = Number(versionResult.rows[0]!.v);
  const schemaHash = schemaRegistry.hash(table);

  let row: Record<string, unknown> | null = null;
  if (message.operation === 'upsert') {
    if (!message.payload || typeof message.payload !== 'object') {
      throw new Error('upsert requires payload object');
    }
    row = await applyUpsert(
      client,
      table,
      tenantId,
      id,
      { ...message.payload, id },
      serverVersion,
    );
  } else {
    row = await applyDelete(client, table, tenantId, id, serverVersion);
  }

  await insertChangeLog(client, {
    serverVersion,
    tenantId,
    tableName: table,
    rowKey: message.key,
    operation: message.operation,
    originReplicaId: message.replicaId,
    originMutationSeq: message.mutationSeq,
    payload: row,
    schemaHash,
  });

  const streamOp: StreamOperation = {
    tableName: table,
    operation: message.operation,
    primaryKey: message.key,
    rowData: row,
    mtdsLastUpdatedTs: serverVersion,
    originReplicaId: message.replicaId,
    originMutationSeq: message.mutationSeq,
    schemaHash,
  };

  const ack: MutationAckMessage = {
    type: 'mutation_ack',
    replicaId: message.replicaId,
    mutationSeq: message.mutationSeq,
    status: 'committed',
    serverVersion,
    row,
  };
  await completeMutation(
    client,
    tenantId,
    message.replicaId,
    message.mutationSeq,
    ack,
  );

  metrics.mutationsProcessed += 1;
  return { kind: 'ack', ack, streamOp };
}
