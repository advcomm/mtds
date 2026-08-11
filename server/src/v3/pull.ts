import type { PgPool } from '../postgres/pool.js';
import {
  DEFAULT_SUBSCRIPTION_ID,
  issueCursor,
  validateCursor,
  cursorFingerprint,
  type CursorError,
} from './cursor.js';
import { getClusterMeta, loadTenantReplication } from './generation.js';

export interface PullV3Request {
  tenantId: string;
  subscriptionId?: string;
  cursor?: string | null;
  maxBytes?: number;
  maxTransactions?: number;
}

export interface PullV3Operation {
  table: string;
  operation: 'upsert' | 'delete';
  primaryKey: Record<string, unknown>;
  row: Record<string, unknown> | null;
  mtdsLastModifiedTs: number;
  origin: {
    deviceId: string | null;
    opId: string | null;
    replicaId: string | null;
    mutationSeq: number | null;
  };
  causalMeta?: Record<string, unknown> | null;
}

export interface PullV3Transaction {
  txId: string;
  commitSeq: number;
  commitTs: string;
  operations: PullV3Operation[];
}

export interface PullV3Response {
  fromCursor: string | null;
  transactions: PullV3Transaction[];
  nextCursor: string;
  hasMore: boolean;
  generation: number;
  subscriptionId: string;
}

export interface PullV3Options {
  pool: PgPool;
  cursorSecret: string;
  maxBytesHardLimit: number;
  maxTransactionsHardLimit: number;
  oversizedTransactionPolicy: 'allow' | 'reject';
}

interface CommitRow {
  commit_seq: string;
  commit_ts_ns: string;
  operation_count: number;
}

interface OpRow {
  commit_seq: string;
  operation_seq: number;
  table_name: string;
  operation: 'upsert' | 'delete';
  primary_key: Record<string, unknown>;
  row_data: Record<string, unknown> | null;
  mtds_lastupdated_ts: string;
  commit_ts_ns: string;
  origin_replica_id: string | null;
  origin_mutation_seq: string | null;
  causal_meta: Record<string, unknown> | null;
}

function opId(
  replicaId: string | null,
  mutationSeq: number | null,
): string | null {
  if (replicaId == null || mutationSeq == null) return null;
  return `${replicaId}:${mutationSeq}`;
}

function estimateBytes(tx: PullV3Transaction): number {
  return Buffer.byteLength(JSON.stringify(tx), 'utf8');
}

/**
 * Cursor-based multi-table pull returning complete authoritative transactions.
 *
 * Never splits a commit mid-transaction for soft batch limits.
 * If a single commit exceeds maxBytes, either emit it alone (allow) or fail.
 */
export async function pullV3(
  options: PullV3Options,
  request: PullV3Request,
): Promise<PullV3Response> {
  const subscriptionId = request.subscriptionId ?? DEFAULT_SUBSCRIPTION_ID;
  const maxBytes = Math.min(
    request.maxBytes ?? options.maxBytesHardLimit,
    options.maxBytesHardLimit,
  );
  const maxTransactions = Math.min(
    request.maxTransactions ?? options.maxTransactionsHardLimit,
    options.maxTransactionsHardLimit,
  );

  const [cluster, tenant] = await Promise.all([
    getClusterMeta(options.pool),
    loadTenantReplication(options.pool, request.tenantId),
  ]);

  const validated = validateCursor({
    secret: options.cursorSecret,
    cursor: request.cursor,
    tenantId: request.tenantId,
    subscriptionId,
    clusterEpoch: cluster.clusterEpoch,
    currentGeneration: tenant.generation,
    retainedCommitSeq: tenant.retainedCommitSeq,
    allowBootstrap: true,
  });

  const fromCursor =
    request.cursor == null || request.cursor === '' ? null : request.cursor;

  // Prefetch candidate commits (exclusive afterCommitSeq).
  const commits = await options.pool.query<CommitRow>(
    `SELECT commit_seq::text, commit_ts_ns::text, operation_count
     FROM mtds_commit_log
     WHERE tenant_id = $1
       AND generation = $2
       AND commit_seq > $3
     ORDER BY commit_seq ASC
     LIMIT $4`,
    [
      request.tenantId,
      tenant.generation.toString(),
      validated.afterCommitSeq.toString(),
      maxTransactions + 1, // detect hasMore
    ],
  );

  const selected: CommitRow[] = [];
  let approxBytes = 0;
  let hasMore = false;

  for (let i = 0; i < commits.rows.length; i++) {
    const row = commits.rows[i]!;
    if (selected.length >= maxTransactions) {
      hasMore = true;
      break;
    }
    // Rough pre-check using operation_count; refine after loading ops.
    const tentative = approxBytes + row.operation_count * 256;
    if (selected.length > 0 && tentative > maxBytes) {
      hasMore = true;
      break;
    }
    selected.push(row);
  }
  if (commits.rows.length > selected.length) {
    hasMore = true;
  }

  if (selected.length === 0) {
    const nextCursor = issueCursor(options.cursorSecret, {
      clusterEpoch: cluster.clusterEpoch,
      subscriptionHash: validated.payload.subscriptionHash,
      generation: tenant.generation,
      commitSeq: validated.afterCommitSeq,
      tenantHash: validated.payload.tenantHash,
    });
    return {
      fromCursor,
      transactions: [],
      nextCursor,
      hasMore: false,
      generation: Number(tenant.generation),
      subscriptionId,
    };
  }

  const seqs = selected.map((c) => c.commit_seq);
  const opsResult = await options.pool.query<OpRow>(
    `SELECT commit_seq::text, operation_seq, table_name, operation,
            primary_key, row_data, mtds_lastupdated_ts::text, commit_ts_ns::text,
            origin_replica_id, origin_mutation_seq::text, causal_meta
     FROM mtds_stream_change
     WHERE tenant_id = $1
       AND generation = $2
       AND commit_seq = ANY($3::bigint[])
     ORDER BY commit_seq ASC, operation_seq ASC`,
    [request.tenantId, tenant.generation.toString(), seqs],
  );

  const byCommit = new Map<string, OpRow[]>();
  for (const op of opsResult.rows) {
    const list = byCommit.get(op.commit_seq) ?? [];
    list.push(op);
    byCommit.set(op.commit_seq, list);
  }

  const transactions: PullV3Transaction[] = [];
  approxBytes = 0;
  let lastIncludedSeq = validated.afterCommitSeq;

  for (const commit of selected) {
    const ops = byCommit.get(commit.commit_seq) ?? [];
    const tx: PullV3Transaction = {
      txId: `${tenant.generation}:${commit.commit_seq}`,
      commitSeq: Number(commit.commit_seq),
      commitTs: commit.commit_ts_ns,
      operations: ops.map((op) => {
        const mutationSeq =
          op.origin_mutation_seq == null
            ? null
            : Number(op.origin_mutation_seq);
        return {
          table: op.table_name,
          operation: op.operation,
          primaryKey: op.primary_key,
          row: op.row_data,
          mtdsLastModifiedTs: Number(op.mtds_lastupdated_ts),
          origin: {
            deviceId: op.origin_replica_id,
            opId: opId(op.origin_replica_id, mutationSeq),
            replicaId: op.origin_replica_id,
            mutationSeq,
          },
          ...(op.causal_meta ? { causalMeta: op.causal_meta } : {}),
        };
      }),
    };

    const size = estimateBytes(tx);
    if (transactions.length > 0 && approxBytes + size > maxBytes) {
      hasMore = true;
      break;
    }
    if (transactions.length === 0 && size > maxBytes) {
      if (options.oversizedTransactionPolicy === 'reject') {
        const err = new Error(
          'Authoritative transaction exceeds maxBytes; resnapshot or raise limit',
        ) as Error & { code?: string };
        err.code = 'TRANSACTION_TOO_LARGE';
        throw err;
      }
      // Legal oversized singleton response.
    }

    transactions.push(tx);
    approxBytes += size;
    lastIncludedSeq = BigInt(commit.commit_seq);
  }

  const nextCursor = issueCursor(options.cursorSecret, {
    clusterEpoch: cluster.clusterEpoch,
    subscriptionHash: validated.payload.subscriptionHash,
    generation: tenant.generation,
    commitSeq: lastIncludedSeq,
    tenantHash: validated.payload.tenantHash,
  });

  void cursorFingerprint; // available for metrics/logging callers

  return {
    fromCursor,
    transactions,
    nextCursor,
    hasMore,
    generation: Number(tenant.generation),
    subscriptionId,
  };
}

export function isCursorError(err: unknown): err is CursorError {
  return (
    typeof err === 'object' &&
    err !== null &&
    (err as { name?: string }).name === 'CursorError' &&
    typeof (err as { code?: unknown }).code === 'string'
  );
}
