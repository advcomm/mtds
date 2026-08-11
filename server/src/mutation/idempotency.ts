import type { PgClient } from '../postgres/pool.js';
import type { MutationAckMessage } from '../protocol/messages.js';

export type AppliedMutationStatus = 'processing' | 'completed' | 'rejected';

export interface AppliedMutationRow {
  tenant_id: string;
  replica_id: string;
  mutation_seq: string;
  status: AppliedMutationStatus;
  server_version: string | null;
  response_payload: MutationAckMessage | null;
}

/**
 * Claim (tid, replica_id, mutation_seq) inside an open transaction.
 * Returns an existing completed ACK when the mutation was already applied.
 */
export async function claimOrLoadMutation(
  client: PgClient,
  tenantId: string,
  replicaId: string,
  mutationSeq: number,
): Promise<
  | { kind: 'claimed' }
  | { kind: 'duplicate'; ack: MutationAckMessage }
  | { kind: 'in_progress' }
> {
  const insert = await client.query<AppliedMutationRow>(
    `INSERT INTO mtds_applied_mutation (
       tenant_id, replica_id, mutation_seq, status
     ) VALUES ($1, $2::uuid, $3, 'processing')
     ON CONFLICT (tenant_id, replica_id, mutation_seq) DO NOTHING
     RETURNING *`,
    [tenantId, replicaId, mutationSeq],
  );

  if ((insert.rowCount ?? 0) > 0) {
    return { kind: 'claimed' };
  }

  const existing = await client.query<AppliedMutationRow>(
    `SELECT * FROM mtds_applied_mutation
     WHERE tenant_id = $1 AND replica_id = $2::uuid AND mutation_seq = $3
     FOR UPDATE`,
    [tenantId, replicaId, mutationSeq],
  );

  const row = existing.rows[0];
  if (!row) {
    // Extremely unlikely race: retry claim once.
    const retry = await client.query<AppliedMutationRow>(
      `INSERT INTO mtds_applied_mutation (
         tenant_id, replica_id, mutation_seq, status
       ) VALUES ($1, $2::uuid, $3, 'processing')
       ON CONFLICT (tenant_id, replica_id, mutation_seq) DO NOTHING
       RETURNING *`,
      [tenantId, replicaId, mutationSeq],
    );
    if ((retry.rowCount ?? 0) > 0) return { kind: 'claimed' };
    return { kind: 'in_progress' };
  }

  if (row.status === 'completed' || row.status === 'rejected') {
    if (row.response_payload) {
      const ack = { ...row.response_payload } as MutationAckMessage;
      if (row.status === 'completed') {
        ack.status = 'duplicate';
        if (row.server_version != null) {
          ack.serverVersion = Number(row.server_version);
        }
      }
      return { kind: 'duplicate', ack };
    }
  }

  // Concurrent claim still in-flight after FOR UPDATE: do not execute again.
  if (row.status === 'processing') {
    return { kind: 'in_progress' };
  }

  return { kind: 'in_progress' };
}

export async function completeMutation(
  client: PgClient,
  tenantId: string,
  replicaId: string,
  mutationSeq: number,
  ack: MutationAckMessage,
): Promise<void> {
  const status =
    ack.status === 'rejected' || ack.status === 'conflict'
      ? 'rejected'
      : 'completed';

  await client.query(
    `UPDATE mtds_applied_mutation
     SET status = $4,
         server_version = $5,
         response_payload = $6::jsonb,
         committed_at = now()
     WHERE tenant_id = $1
       AND replica_id = $2::uuid
       AND mutation_seq = $3`,
    [
      tenantId,
      replicaId,
      mutationSeq,
      status,
      ack.serverVersion ?? null,
      JSON.stringify(ack),
    ],
  );
}
