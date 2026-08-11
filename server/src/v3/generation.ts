import type { PgClient, PgPool } from '../postgres/pool.js';

export interface TenantReplicationState {
  tenantId: string;
  generation: bigint;
  nextCommitSeq: bigint;
  retainedCommitSeq: bigint;
}

export interface ClusterMeta {
  clusterEpoch: bigint;
  cursorCodecVersion: number;
}

export async function getClusterMeta(client: PgClient | PgPool): Promise<ClusterMeta> {
  const result = await client.query<{
    cluster_epoch: string;
    cursor_codec_version: number;
  }>(
    `SELECT cluster_epoch::text, cursor_codec_version
     FROM mtds_cluster_meta WHERE singleton = 1`,
  );
  const row = result.rows[0];
  if (!row) {
    throw new Error('mtds_cluster_meta missing; run migrations');
  }
  return {
    clusterEpoch: BigInt(row.cluster_epoch),
    cursorCodecVersion: row.cursor_codec_version,
  };
}

/**
 * Ensure tenant replication row exists; returns locked state when `forUpdate`.
 */
export async function ensureTenantReplication(
  client: PgClient,
  tenantId: string,
  forUpdate = false,
): Promise<TenantReplicationState> {
  await client.query(
    `INSERT INTO mtds_tenant_replication (tenant_id)
     VALUES ($1)
     ON CONFLICT (tenant_id) DO NOTHING`,
    [tenantId],
  );
  const lock = forUpdate ? ' FOR UPDATE' : '';
  const result = await client.query<{
    tenant_id: string;
    generation: string;
    next_commit_seq: string;
    retained_commit_seq: string;
  }>(
    `SELECT tenant_id, generation::text, next_commit_seq::text, retained_commit_seq::text
     FROM mtds_tenant_replication
     WHERE tenant_id = $1${lock}`,
    [tenantId],
  );
  const row = result.rows[0]!;
  return {
    tenantId: row.tenant_id,
    generation: BigInt(row.generation),
    nextCommitSeq: BigInt(row.next_commit_seq),
    retainedCommitSeq: BigInt(row.retained_commit_seq),
  };
}

/**
 * Bump generation when continuity cannot be guaranteed (PITR, restore, etc.).
 * Resets commit sequence to 1 and retention boundary.
 */
export async function bumpGeneration(
  client: PgClient,
  tenantId: string,
  reason: string,
): Promise<TenantReplicationState> {
  await ensureTenantReplication(client, tenantId, true);
  const result = await client.query<{
    generation: string;
    next_commit_seq: string;
    retained_commit_seq: string;
  }>(
    `UPDATE mtds_tenant_replication
     SET generation = generation + 1,
         next_commit_seq = 1,
         retained_commit_seq = 1,
         updated_at = now()
     WHERE tenant_id = $1
     RETURNING generation::text, next_commit_seq::text, retained_commit_seq::text`,
    [tenantId],
  );
  const row = result.rows[0]!;
  // reason is for caller logging; not persisted in this migration.
  void reason;
  return {
    tenantId,
    generation: BigInt(row.generation),
    nextCommitSeq: BigInt(row.next_commit_seq),
    retainedCommitSeq: BigInt(row.retained_commit_seq),
  };
}

export async function loadTenantReplication(
  pool: PgPool,
  tenantId: string,
): Promise<TenantReplicationState> {
  const client = await pool.connect();
  try {
    return await ensureTenantReplication(client, tenantId, false);
  } finally {
    client.release();
  }
}
