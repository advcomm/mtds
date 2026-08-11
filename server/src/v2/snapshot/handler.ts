import { randomUUID } from 'node:crypto';
import { MTDS_V2_NDJSON } from '../../http/media-types.js';
import { writeNdjsonFrame } from '../../http/stream-utils.js';
import { HttpError, writeJsonError } from '../../http/errors.js';
import { chunkRows, takeSnapshot } from '../../replication/snapshot.js';
import { SchemaError } from '../../schema/registry.js';
import { metrics } from '../../observability/metrics.js';
import type { AuthedHandler } from '../context.js';

/**
 * GET /mtds/v2/snapshot/:table — snapshot_begin / batch / end with resume metadata.
 */
export const handleSnapshot: AuthedHandler = async (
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

  const schemaHash = url.searchParams.get('schemaHash') ?? undefined;
  const snapshotId = randomUUID();

  try {
    const snapshot = await takeSnapshot({
      pool: ctx.pool,
      tenantId: auth.tid,
      table,
      batchSize: ctx.env.MTDS_SNAPSHOT_BATCH_SIZE,
      schemaHash,
    });

    res.writeHead(200, {
      'content-type': MTDS_V2_NDJSON,
      'cache-control': 'no-store',
    });

    await writeNdjsonFrame(res, {
      type: 'snapshot_begin',
      table,
      cursor: snapshot.cursor,
      snapshot_id: snapshotId,
      snapshot_cursor: snapshot.cursor,
      chunk_index: 0,
    });

    let chunkIndex = 0;
    for (const rows of chunkRows(
      snapshot.rows,
      ctx.env.MTDS_SNAPSHOT_BATCH_SIZE,
    )) {
      if (rows.length === 0) continue;
      chunkIndex += 1;
      await writeNdjsonFrame(res, {
        type: 'snapshot_batch',
        table,
        rows,
        snapshot_id: snapshotId,
        snapshot_cursor: snapshot.cursor,
        chunk_index: chunkIndex,
      });
    }

    await writeNdjsonFrame(res, {
      type: 'snapshot_end',
      table,
      cursor: snapshot.cursor,
      snapshot_id: snapshotId,
      snapshot_cursor: snapshot.cursor,
      chunk_index: chunkIndex,
    });
    res.end();
  } catch (err) {
    if (err instanceof SchemaError) {
      metrics.schemaMismatches += 1;
      const status = err.code === 'table_not_allowed' ? 404 : 409;
      writeJsonError(res, new HttpError(status, err.code, err.message));
      return;
    }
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
};
