import type { PgClient } from '../postgres/pool.js';
import type { ChangeMessage, RowKey } from '../protocol/messages.js';

export interface ChangeLogInsert {
  serverVersion: number;
  tenantId: string;
  tableName: string;
  rowKey: RowKey;
  operation: 'upsert' | 'delete';
  originReplicaId: string | null;
  originMutationSeq: number | null;
  payload: Record<string, unknown> | null;
  schemaHash: string;
  transactionId?: string | null;
}

export async function insertChangeLog(
  client: PgClient,
  entry: ChangeLogInsert,
): Promise<void> {
  await client.query(
    `INSERT INTO mtds_change_log (
       server_version, tenant_id, table_name, row_key, operation,
       origin_replica_id, origin_mutation_seq, transaction_id,
       payload, schema_hash
     ) VALUES (
       $1, $2, $3, $4::jsonb, $5,
       $6::uuid, $7, $8::uuid,
       $9::jsonb, $10
     )`,
    [
      entry.serverVersion,
      entry.tenantId,
      entry.tableName,
      JSON.stringify(entry.rowKey),
      entry.operation,
      entry.originReplicaId,
      entry.originMutationSeq,
      entry.transactionId ?? null,
      entry.payload ? JSON.stringify(entry.payload) : null,
      entry.schemaHash,
    ],
  );
}

export interface ChangeLogRow {
  server_version: string;
  tenant_id: string;
  table_name: string;
  row_key: RowKey;
  operation: 'upsert' | 'delete';
  origin_replica_id: string | null;
  origin_mutation_seq: string | null;
  payload: Record<string, unknown> | null;
  schema_hash: string;
}

export function toChangeMessage(row: ChangeLogRow): ChangeMessage {
  return {
    type: 'change',
    table: row.table_name,
    operation: row.operation,
    key: row.row_key,
    serverVersion: Number(row.server_version),
    originReplicaId: row.origin_replica_id,
    originMutationSeq:
      row.origin_mutation_seq == null
        ? null
        : Number(row.origin_mutation_seq),
    row: row.payload,
    schemaHash: row.schema_hash,
  };
}
