import type { IncomingMessage, ServerResponse } from 'node:http';
import { z } from 'zod';
import { BodyTooLargeError, readRequestBody } from '../http/stream-utils.js';
import { HttpError, writeJson, writeJsonError } from '../http/errors.js';
import type { AuthContext } from '../http/auth-context.js';
import type { V3HandlerContext } from './context.js';
import { isCursorError, pullV3 } from './pull.js';
import { takeSnapshotV3 } from './snapshot.js';
import { DEFAULT_SUBSCRIPTION_ID } from './cursor.js';
import { metrics } from '../observability/metrics.js';

const pullBodySchema = z.object({
  tenantId: z.string().min(1).optional(),
  subscriptionId: z.string().min(1).max(128).default(DEFAULT_SUBSCRIPTION_ID),
  cursor: z.string().nullable().optional(),
  maxBytes: z.number().int().positive().optional(),
  maxTransactions: z.number().int().positive().optional(),
});

function writeCursorError(res: ServerResponse, err: {
  code: string;
  message: string;
  recovery?: string;
}): void {
  writeJsonError(
    res,
    new HttpError(
      err.code === 'INVALID_CURSOR' ? 400 : 409,
      err.code,
      err.message,
      false,
      err.recovery,
    ),
  );
}

/**
 * POST /mtds/v3/replicate/pull
 *
 * Auth tenant is authoritative; body.tenantId if present must match JWT tid.
 */
export async function handlePullV3(
  ctx: V3HandlerContext,
  auth: AuthContext,
  req: IncomingMessage,
  res: ServerResponse,
): Promise<void> {
  let raw: Buffer;
  try {
    raw = await readRequestBody(req, ctx.env.MTDS_MAX_MESSAGE_BYTES);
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

  const body = pullBodySchema.safeParse(parsed);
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

  if (body.data.tenantId != null && body.data.tenantId !== auth.tid) {
    writeJsonError(
      res,
      new HttpError(
        403,
        'CURSOR_TENANT_MISMATCH',
        'body tenantId must match authenticated tenant',
      ),
    );
    return;
  }

  const started = Date.now();
  try {
    const result = await pullV3(
      {
        pool: ctx.pool,
        cursorSecret: ctx.env.MTDS_CURSOR_HMAC_SECRET,
        maxBytesHardLimit: ctx.env.MTDS_V3_PULL_MAX_BYTES,
        maxTransactionsHardLimit: ctx.env.MTDS_V3_PULL_MAX_TRANSACTIONS,
        oversizedTransactionPolicy: ctx.env.MTDS_V3_OVERSIZED_TX_POLICY,
      },
      {
        tenantId: auth.tid,
        subscriptionId: body.data.subscriptionId,
        cursor: body.data.cursor,
        maxBytes: body.data.maxBytes,
        maxTransactions: body.data.maxTransactions,
      },
    );

    metrics.v3Pulls += 1;
    metrics.v3PullTransactions += result.transactions.length;
    metrics.v3PullDurationMs += Date.now() - started;

    // Upsert device last-seen / cursor hint (best-effort).
    void ctx.pool
      .query(
        `INSERT INTO mtds_device (
           tenant_id, replica_id, protocol_version, last_seen_at,
           last_subscription_id, last_cursor_hint, last_commit_seq_hint, generation_hint
         ) VALUES ($1, $2::uuid, 3, now(), $3, $4, $5, $6)
         ON CONFLICT (tenant_id, replica_id) DO UPDATE SET
           protocol_version = 3,
           last_seen_at = now(),
           last_subscription_id = EXCLUDED.last_subscription_id,
           last_cursor_hint = EXCLUDED.last_cursor_hint,
           last_commit_seq_hint = EXCLUDED.last_commit_seq_hint,
           generation_hint = EXCLUDED.generation_hint`,
        [
          auth.tid,
          auth.replicaId,
          result.subscriptionId,
          result.nextCursor,
          result.transactions.length > 0
            ? result.transactions[result.transactions.length - 1]!.commitSeq
            : null,
          result.generation,
        ],
      )
      .catch(() => {
        // Device table may be unavailable in partial test setups.
      });

    writeJson(res, 200, result);
  } catch (err) {
    if (isCursorError(err)) {
      metrics.v3CursorErrors += 1;
      if (err.code === 'CURSOR_EXPIRED' || err.code === 'CURSOR_GENERATION_EXPIRED') {
        metrics.v3ResnapshotSignals += 1;
      }
      writeCursorError(res, err);
      return;
    }
    const code =
      err instanceof Error && (err as { code?: string }).code === 'TRANSACTION_TOO_LARGE'
        ? 'transaction_too_large'
        : 'unavailable';
    writeJsonError(
      res,
      new HttpError(
        code === 'transaction_too_large' ? 413 : 503,
        code,
        err instanceof Error ? err.message : 'pull failed',
        code === 'unavailable',
      ),
    );
  }
}

const snapshotBodySchema = z.object({
  subscriptionId: z.string().min(1).max(128).default(DEFAULT_SUBSCRIPTION_ID),
  tables: z.array(z.string().min(1)).optional(),
});

/** POST /mtds/v3/replicate/snapshot — consistent multi-table snapshot + cursor. */
export async function handleSnapshotV3(
  ctx: V3HandlerContext,
  auth: AuthContext,
  req: IncomingMessage,
  res: ServerResponse,
): Promise<void> {
  let raw: Buffer;
  try {
    raw = await readRequestBody(req, ctx.env.MTDS_MAX_MESSAGE_BYTES);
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

  let parsed: unknown = {};
  if (raw.length > 0) {
    try {
      parsed = JSON.parse(raw.toString('utf8'));
    } catch {
      writeJsonError(
        res,
        new HttpError(400, 'invalid_request', 'body must be JSON'),
      );
      return;
    }
  }

  const body = snapshotBodySchema.safeParse(parsed);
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

  const started = Date.now();
  try {
    const result = await takeSnapshotV3({
      pool: ctx.pool,
      cursorSecret: ctx.env.MTDS_CURSOR_HMAC_SECRET,
      tenantId: auth.tid,
      subscriptionId: body.data.subscriptionId,
      tables: body.data.tables,
      batchSize: ctx.env.MTDS_SNAPSHOT_BATCH_SIZE,
    });
    metrics.v3Snapshots += 1;
    metrics.v3SnapshotDurationMs += Date.now() - started;
    writeJson(res, 200, {
      cursor: result.cursor,
      generation: result.generation,
      commitSeq: result.commitSeq,
      commitTs: result.commitTsNs,
      subscriptionId: result.subscriptionId,
      tables: result.tables,
    });
  } catch (err) {
    writeJsonError(
      res,
      new HttpError(
        503,
        'unavailable',
        err instanceof Error ? err.message : 'snapshot failed',
        true,
      ),
    );
  }
}
