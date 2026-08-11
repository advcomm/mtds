import { MTDS_V2_NDJSON } from '../../http/media-types.js';
import { writeNdjsonFrame } from '../../http/stream-utils.js';
import { HttpError, writeJsonError } from '../../http/errors.js';
import { pullChanges } from '../../replication/pull.js';
import { SchemaError } from '../../schema/registry.js';
import { metrics } from '../../observability/metrics.js';
import type { AuthedHandler } from '../context.js';

/** GET /mtds/v2/sync/:table?after=&limit= — stream change frames + sync_complete. */
export const handleSync: AuthedHandler = async (
  ctx,
  auth,
  _req,
  res,
  params,
  url,
) => {
  const table = params['table'];
  if (!table) {
    writeJsonError(
      res,
      new HttpError(400, 'invalid_request', 'table path parameter required'),
    );
    return;
  }

  const afterRaw = url.searchParams.get('after') ?? '0';
  const after = Number(afterRaw);
  if (!Number.isInteger(after) || after < 0) {
    writeJsonError(
      res,
      new HttpError(400, 'invalid_request', 'after must be a non-negative integer'),
    );
    return;
  }

  const limitRaw = url.searchParams.get('limit');
  const limit = limitRaw
    ? Number(limitRaw)
    : ctx.env.MTDS_SYNC_BATCH_SIZE;
  if (!Number.isInteger(limit) || limit < 1) {
    writeJsonError(
      res,
      new HttpError(400, 'invalid_request', 'limit must be a positive integer'),
    );
    return;
  }

  const schemaHash = url.searchParams.get('schemaHash') ?? undefined;

  res.writeHead(200, {
    'content-type': MTDS_V2_NDJSON,
    'cache-control': 'no-store',
  });

  try {
    let cursor = after;
    let remaining = limit;
    for (;;) {
      const batchSize = Math.min(remaining, ctx.env.MTDS_SYNC_BATCH_SIZE);
      const batch = await pullChanges({
        pool: ctx.pool,
        tenantId: auth.tid,
        table,
        cursor,
        batchSize,
        schemaHash,
      });
      metrics.syncBatches += 1;

      for (const change of batch.changes) {
        await writeNdjsonFrame(res, change);
        remaining -= 1;
      }
      cursor = batch.cursor;

      if (batch.exhausted || remaining <= 0) break;
    }

    await writeNdjsonFrame(res, {
      type: 'sync_complete',
      table,
      cursor,
    });
    res.end();
  } catch (err) {
    if (err instanceof SchemaError) {
      metrics.schemaMismatches += 1;
      if (!res.headersSent) {
        const status = err.code === 'table_not_allowed' ? 404 : 409;
        writeJsonError(
          res,
          new HttpError(status, err.code, err.message),
        );
        return;
      }
      await writeNdjsonFrame(res, {
        type: 'error',
        code: err.code,
        message: err.message,
        retryable: false,
      });
      res.end();
      return;
    }
    if (!res.headersSent) {
      writeJsonError(
        res,
        new HttpError(
          503,
          'unavailable',
          err instanceof Error ? err.message : 'sync failed',
          true,
        ),
      );
      return;
    }
    await writeNdjsonFrame(res, {
      type: 'error',
      code: 'unavailable',
      message: err instanceof Error ? err.message : 'sync failed',
      retryable: true,
    });
    res.end();
  }
};
