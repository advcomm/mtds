import { z } from 'zod';
import type { MutationMessage } from '../../protocol/messages.js';
import { BodyTooLargeError, readRequestBody } from '../../http/stream-utils.js';
import { HttpError, writeJson, writeJsonError } from '../../http/errors.js';
import type { AuthedHandler } from '../context.js';

const uuidLike = z.string().uuid();

const mutationItemSchema = z.object({
  mutationSeq: z.number().int().positive(),
  table: z.string().min(1).max(128),
  operation: z.enum(['upsert', 'delete']),
  key: z
    .record(z.union([z.string(), z.number(), z.boolean()]))
    .refine((v) => Object.keys(v).length > 0, 'row key must not be empty'),
  baseVersion: z.number().int().nonnegative(),
  payload: z.record(z.unknown()).nullable().optional(),
  schemaHash: z.string().min(1).max(128).optional(),
});

const batchBodySchema = z.object({
  replicaId: uuidLike,
  fromMutationSeq: z.number().int().positive().optional(),
  mutations: z.array(mutationItemSchema).min(1),
});

export interface MutationBatchResultItem {
  mutationSeq: number;
  status: string;
  serverVersion?: number;
  row?: Record<string, unknown> | null;
  code?: string;
  message?: string;
}

/**
 * Map a MutationProcessor ACK into the HTTP V2 result row.
 * Duplicate replays (idempotent reuse) already carry status `duplicate`.
 */
export function ackToResult(
  ack: {
    mutationSeq: number;
    status: string;
    serverVersion?: number;
    row?: Record<string, unknown> | null;
    code?: string;
    message?: string;
  },
): MutationBatchResultItem {
  return {
    mutationSeq: ack.mutationSeq,
    status: ack.status,
    ...(ack.serverVersion !== undefined
      ? { serverVersion: ack.serverVersion }
      : {}),
    ...(ack.row !== undefined ? { row: ack.row } : {}),
    ...(ack.code !== undefined ? { code: ack.code } : {}),
    ...(ack.message !== undefined ? { message: ack.message } : {}),
  };
}

/** POST /mtds/v2/mutations — ordered batch apply via MutationProcessor. */
export const handleMutationsPost: AuthedHandler = async (
  ctx,
  auth,
  req,
  res,
) => {
  let raw: Buffer;
  try {
    raw = await readRequestBody(req, ctx.env.MTDS_MUTATION_BATCH_MAX_BYTES);
  } catch (err) {
    if (err instanceof BodyTooLargeError) {
      writeJsonError(
        res,
        new HttpError(413, 'payload_too_large', err.message),
      );
      return;
    }
    throw err;
  }

  let parsed: unknown;
  try {
    parsed = JSON.parse(raw.toString('utf8'));
  } catch {
    writeJsonError(
      res,
      new HttpError(400, 'invalid_request', 'body must be JSON'),
    );
    return;
  }

  const body = batchBodySchema.safeParse(parsed);
  if (!body.success) {
    writeJsonError(
      res,
      new HttpError(
        400,
        'validation_error',
        body.error.issues.map((i) => i.message).join('; '),
      ),
    );
    return;
  }

  if (body.data.replicaId !== auth.replicaId) {
    writeJsonError(
      res,
      new HttpError(
        403,
        'replica_mismatch',
        'body replicaId must match X-MTDS-Replica-ID',
      ),
    );
    return;
  }

  // Process in order; ACK after COMMIT (MutationProcessor contract).
  const results: MutationBatchResultItem[] = [];
  for (const item of body.data.mutations) {
    const message: MutationMessage = {
      type: 'mutation',
      replicaId: body.data.replicaId,
      mutationSeq: item.mutationSeq,
      table: item.table,
      operation: item.operation,
      key: item.key,
      baseVersion: item.baseVersion,
      payload: item.payload,
      schemaHash: item.schemaHash,
    };
    const ack = await ctx.processor.process(auth.tid, message);
    results.push(ackToResult(ack));
  }

  writeJson(res, 200, { results });
};

/** GET /mtds/v2/mutations/:replicaId/:mutationSeq */
export const handleMutationStatus: AuthedHandler = async (
  ctx,
  auth,
  _req,
  res,
  params,
) => {
  const replicaId = params['replicaId'];
  const mutationSeqRaw = params['mutationSeq'];
  if (!replicaId || !mutationSeqRaw) {
    writeJsonError(
      res,
      new HttpError(400, 'invalid_request', 'replicaId and mutationSeq required'),
    );
    return;
  }

  const mutationSeq = Number(mutationSeqRaw);
  if (!Number.isInteger(mutationSeq) || mutationSeq < 1) {
    writeJsonError(
      res,
      new HttpError(400, 'invalid_request', 'mutationSeq must be a positive integer'),
    );
    return;
  }

  if (replicaId !== auth.replicaId) {
    // Still allow status for the authenticated replica identity match.
    // Reject cross-replica probes that don't match the session header.
    writeJsonError(
      res,
      new HttpError(
        403,
        'replica_mismatch',
        'replicaId must match X-MTDS-Replica-ID',
      ),
    );
    return;
  }

  const result = await ctx.pool.query<{
    status: string;
    server_version: string | null;
    response_payload: unknown;
  }>(
    `SELECT status, server_version, response_payload
     FROM mtds_applied_mutation
     WHERE tenant_id = $1 AND replica_id = $2::uuid AND mutation_seq = $3`,
    [auth.tid, replicaId, mutationSeq],
  );

  const row = result.rows[0];
  if (!row) {
    writeJsonError(
      res,
      new HttpError(404, 'mutation_not_found', 'mutation not found'),
    );
    return;
  }

  const payload =
    row.response_payload && typeof row.response_payload === 'object'
      ? (row.response_payload as Record<string, unknown>)
      : null;

  let status: string;
  if (row.status === 'completed') {
    status = 'committed';
  } else if (row.status === 'rejected') {
    status =
      typeof payload?.status === 'string' ? payload.status : 'rejected';
  } else {
    status = 'processing';
  }

  writeJson(res, 200, {
    replicaId,
    mutationSeq,
    status,
    ...(row.server_version != null
      ? { serverVersion: Number(row.server_version) }
      : {}),
    ...(payload?.code !== undefined ? { code: payload.code } : {}),
    ...(payload?.message !== undefined ? { message: payload.message } : {}),
    ...(payload?.row !== undefined ? { row: payload.row } : {}),
  });
};
