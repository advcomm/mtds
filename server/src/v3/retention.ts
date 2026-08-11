import type { PgPool } from '../postgres/pool.js';

export interface RetentionOptions {
  pool: PgPool;
  /** Keep commits newer than this many days (wall clock on commit_log.created_at). */
  retentionDays: number;
  /**
   * Optional floor: do not delete commits at or after the minimum last_commit_seq_hint
   * across non-revoked devices for the tenant. Correctness still relies on
   * retained_commit_seq updates for CURSOR_EXPIRED detection.
   */
  respectDeviceHints?: boolean;
}

export interface RetentionResult {
  tenantsProcessed: number;
  commitsDeleted: number;
}

/**
 * Garbage-collect commit/stream history older than retentionDays.
 *
 * Safety:
 * - Never deletes history still required by retained_commit_seq after update.
 * - Advances retained_commit_seq only to the earliest commit kept.
 * - Stream rows cascade-delete via FK.
 */
export async function runReplicationRetention(
  options: RetentionOptions,
): Promise<RetentionResult> {
  const client = await options.pool.connect();
  let tenantsProcessed = 0;
  let commitsDeleted = 0;
  try {
    await client.query('BEGIN');
    const tenants = await client.query<{ tenant_id: string }>(
      `SELECT tenant_id FROM mtds_tenant_replication`,
    );

    for (const t of tenants.rows) {
      tenantsProcessed += 1;
      const tenantId = t.tenant_id;

      let deviceFloor: bigint | null = null;
      if (options.respectDeviceHints !== false) {
        const hint = await client.query<{ m: string | null }>(
          `SELECT MIN(last_commit_seq_hint)::text AS m
           FROM mtds_device
           WHERE tenant_id = $1
             AND revoked = false
             AND last_commit_seq_hint IS NOT NULL`,
          [tenantId],
        );
        if (hint.rows[0]?.m != null) {
          deviceFloor = BigInt(hint.rows[0].m);
        }
      }

      // Cutoff by age.
      const cutoff = await client.query<{ cutoff_seq: string | null }>(
        `SELECT MAX(commit_seq)::text AS cutoff_seq
         FROM mtds_commit_log
         WHERE tenant_id = $1
           AND created_at < now() - ($2::text || ' days')::interval`,
        [tenantId, String(options.retentionDays)],
      );

      let deleteThrough = cutoff.rows[0]?.cutoff_seq
        ? BigInt(cutoff.rows[0].cutoff_seq)
        : null;
      if (deleteThrough == null) continue;

      // Keep device-hinted progress.
      if (deviceFloor != null && deleteThrough >= deviceFloor) {
        deleteThrough = deviceFloor - 1n;
      }
      if (deleteThrough < 1n) continue;

      const del = await client.query(
        `DELETE FROM mtds_commit_log
         WHERE tenant_id = $1
           AND commit_seq <= $2`,
        [tenantId, deleteThrough.toString()],
      );
      commitsDeleted += del.rowCount ?? 0;

      // retained_commit_seq = oldest still available + 0 means all from 1.
      const minKept = await client.query<{ m: string | null }>(
        `SELECT MIN(commit_seq)::text AS m
         FROM mtds_commit_log WHERE tenant_id = $1`,
        [tenantId],
      );
      const retained = minKept.rows[0]?.m != null ? BigInt(minKept.rows[0].m) : deleteThrough + 1n;

      await client.query(
        `UPDATE mtds_tenant_replication
         SET retained_commit_seq = $2,
             updated_at = now()
         WHERE tenant_id = $1`,
        [tenantId, retained.toString()],
      );
    }

    await client.query('COMMIT');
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

  return { tenantsProcessed, commitsDeleted };
}
