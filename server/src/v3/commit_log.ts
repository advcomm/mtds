import { createHash } from 'node:crypto';
import type { PgClient } from '../postgres/pool.js';
import { ensureTenantReplication } from './generation.js';

export interface StreamOperation {
  tableName: string;
  operation: 'upsert' | 'delete';
  primaryKey: Record<string, unknown>;
  rowData: Record<string, unknown> | null;
  /** Maps to mtds_lastupdated_ts / LWW stamp — NOT the replication cursor. */
  mtdsLastUpdatedTs: number;
  originReplicaId: string | null;
  originMutationSeq: number | null;
  schemaHash: string;
  causalMeta?: Record<string, unknown> | null;
}

export interface AppendCommitResult {
  generation: bigint;
  commitSeq: bigint;
  commitTsNs: bigint;
  operationCount: number;
}

function nowNs(): bigint {
  // Wall-clock nanoseconds since epoch (approximation via Date + process hrtime).
  const ms = BigInt(Date.now());
  const extra = process.hrtime.bigint() % 1_000_000n;
  return ms * 1_000_000n + extra;
}

function hashPayload(ops: StreamOperation[]): Buffer {
  const h = createHash('sha256');
  for (const op of ops) {
    h.update(op.tableName);
    h.update(op.operation);
    h.update(JSON.stringify(op.primaryKey));
    h.update(String(op.mtdsLastUpdatedTs));
    if (op.rowData) h.update(JSON.stringify(op.rowData));
  }
  return h.digest();
}

/**
 * Append one authoritative commit with one or more cross-table operations.
 *
 * Must be called inside an open PostgreSQL transaction so that:
 * - app row mutations
 * - v2 change_log rows (if dual-written)
 * - this commit + stream_change rows
 * share one TX boundary.
 *
 * Ordering: commit_seq is allocated under row-lock on mtds_tenant_replication,
 * so concurrent writers for the same tenant cannot produce ambiguous order.
 */
export async function appendCommit(
  client: PgClient,
  tenantId: string,
  operations: StreamOperation[],
): Promise<AppendCommitResult> {
  if (operations.length === 0) {
    throw new Error('appendCommit requires at least one operation');
  }

  const state = await ensureTenantReplication(client, tenantId, true);
  const commitSeq = state.nextCommitSeq;
  const commitTsNs = nowNs();
  const payloadHash = hashPayload(operations);

  let txid: string | null = null;
  try {
    const tx = await client.query<{ x: string }>(
      `SELECT pg_current_xact_id()::text AS x`,
    );
    txid = tx.rows[0]?.x ?? null;
  } catch {
    txid = null;
  }

  await client.query(
    `INSERT INTO mtds_commit_log (
       tenant_id, generation, commit_seq, postgres_txid, commit_ts_ns,
       operation_count, payload_hash
     ) VALUES (
       $1, $2, $3, $4::xid8, $5, $6, $7
     )`,
    [
      tenantId,
      state.generation.toString(),
      commitSeq.toString(),
      txid,
      commitTsNs.toString(),
      operations.length,
      payloadHash,
    ],
  );

  let opSeq = 1;
  for (const op of operations) {
    await client.query(
      `INSERT INTO mtds_stream_change (
         tenant_id, generation, commit_seq, operation_seq,
         table_name, operation, primary_key, row_data,
         mtds_lastupdated_ts, commit_ts_ns,
         origin_replica_id, origin_mutation_seq, schema_hash, causal_meta
       ) VALUES (
         $1, $2, $3, $4,
         $5, $6, $7::jsonb, $8::jsonb,
         $9, $10,
         $11::uuid, $12, $13, $14::jsonb
       )`,
      [
        tenantId,
        state.generation.toString(),
        commitSeq.toString(),
        opSeq,
        op.tableName,
        op.operation,
        JSON.stringify(op.primaryKey),
        op.rowData ? JSON.stringify(op.rowData) : null,
        op.mtdsLastUpdatedTs,
        commitTsNs.toString(),
        op.originReplicaId,
        op.originMutationSeq,
        op.schemaHash,
        op.causalMeta ? JSON.stringify(op.causalMeta) : null,
      ],
    );
    opSeq += 1;
  }

  await client.query(
    `UPDATE mtds_tenant_replication
     SET next_commit_seq = next_commit_seq + 1,
         updated_at = now()
     WHERE tenant_id = $1`,
    [tenantId],
  );

  return {
    generation: state.generation,
    commitSeq,
    commitTsNs,
    operationCount: operations.length,
  };
}
