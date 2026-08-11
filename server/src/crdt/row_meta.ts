import type { PgClient } from '../postgres/pool.js';
import type { Hlc } from '../causal/hlc.js';
import type { RowKey } from '../protocol/messages.js';

export interface RowCrdtMeta {
  fields: Record<string, unknown>;
  lifecycle: unknown;
  policyVersion: number;
  updatedHlc: Hlc | null;
}

export async function loadRowCrdtMeta(
  client: PgClient,
  tenantId: string,
  tableName: string,
  primaryKey: RowKey,
): Promise<RowCrdtMeta | null> {
  const result = await client.query<{
    fields: Record<string, unknown>;
    lifecycle: unknown;
    policy_version: number;
    updated_hlc: unknown;
  }>(
    `SELECT fields, lifecycle, policy_version, updated_hlc
     FROM mtds_row_crdt_meta
     WHERE tenant_id = $1 AND table_name = $2 AND primary_key = $3::jsonb`,
    [tenantId, tableName, JSON.stringify(primaryKey)],
  );
  const row = result.rows[0];
  if (!row) return null;
  return {
    fields: row.fields ?? {},
    lifecycle: row.lifecycle,
    policyVersion: Number(row.policy_version),
    updatedHlc: (row.updated_hlc as Hlc) ?? null,
  };
}

export async function upsertRowCrdtMeta(
  client: PgClient,
  args: {
    tenantId: string;
    tableName: string;
    primaryKey: RowKey;
    fields: Record<string, unknown>;
    lifecycle: unknown;
    policyVersion: number;
    updatedHlc: Hlc;
  },
): Promise<void> {
  await client.query(
    `INSERT INTO mtds_row_crdt_meta (
       tenant_id, table_name, primary_key, fields, lifecycle,
       policy_version, updated_hlc, updated_at
     ) VALUES ($1, $2, $3::jsonb, $4::jsonb, $5::jsonb, $6, $7::jsonb, now())
     ON CONFLICT (tenant_id, table_name, primary_key) DO UPDATE SET
       fields = EXCLUDED.fields,
       lifecycle = EXCLUDED.lifecycle,
       policy_version = EXCLUDED.policy_version,
       updated_hlc = EXCLUDED.updated_hlc,
       updated_at = now()`,
    [
      args.tenantId,
      args.tableName,
      JSON.stringify(args.primaryKey),
      JSON.stringify(args.fields),
      JSON.stringify(args.lifecycle),
      args.policyVersion,
      JSON.stringify(args.updatedHlc),
    ],
  );
}

export async function insertConflictAudit(
  client: PgClient,
  args: {
    tenantId: string;
    tableName: string;
    primaryKey: RowKey;
    fieldPath: string;
    policy: string;
    causalRelation: string;
    ops: unknown;
    resultState: unknown;
    resolutionSource: string;
  },
): Promise<void> {
  await client.query(
    `INSERT INTO mtds_conflict_audit (
       tenant_id, table_name, primary_key, field_path, policy,
       causal_relation, ops, result_state, resolution_source
     ) VALUES ($1, $2, $3::jsonb, $4, $5, $6, $7::jsonb, $8::jsonb, $9)`,
    [
      args.tenantId,
      args.tableName,
      JSON.stringify(args.primaryKey),
      args.fieldPath,
      args.policy,
      args.causalRelation,
      JSON.stringify(args.ops),
      JSON.stringify(args.resultState),
      args.resolutionSource,
    ],
  );
}
