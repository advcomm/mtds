import { randomUUID } from 'node:crypto';
import type { TableAdvancedMessage } from '../../protocol/messages.js';
import { MTDS_V2_NDJSON } from '../../http/media-types.js';
import { writeNdjsonFrame } from '../../http/stream-utils.js';
import type { AuthedHandler } from '../context.js';

const TOKEN_EXPIRING_LEAD_SECONDS = 120;

/**
 * GET /mtds/v2/events — long-lived NDJSON notification stream.
 * Never applies rows; hints only (`table_advanced`, heartbeats, …).
 */
export const handleEvents: AuthedHandler = async (ctx, auth, req, res) => {
  const connectionId = randomUUID();
  const log = ctx.logger.child({
    connection_id: connectionId,
    tenant: auth.tid,
    replica_id: auth.replicaId,
    route: 'events',
  });

  res.writeHead(200, {
    'content-type': MTDS_V2_NDJSON,
    'cache-control': 'no-store',
    'x-mtds-request-id': connectionId,
  });

  let closed = false;
  let highWater = 0;
  /** Coalesce pending table_advanced by table → max throughVersion. */
  const pending = new Map<string, number>();
  let flushScheduled = false;
  let tokenExpiringSent = false;

  const timers: NodeJS.Timeout[] = [];

  const close = () => {
    if (closed) return;
    closed = true;
    ctx.hub.unregister(auth.tid, connectionId);
    for (const t of timers) clearInterval(t);
    log.info('Events stream closed');
  };

  const safeWrite = async (frame: unknown) => {
    if (closed || res.writableEnded) return;
    try {
      await writeNdjsonFrame(res, frame);
    } catch (err) {
      log.warn('Events write failed', {
        error: err instanceof Error ? err.message : String(err),
      });
      close();
    }
  };

  const flushCoalesced = async () => {
    flushScheduled = false;
    if (closed || pending.size === 0) return;
    const entries = [...pending.entries()];
    pending.clear();
    let maxV = highWater;
    for (const [table, throughVersion] of entries) {
      maxV = Math.max(maxV, throughVersion);
      await safeWrite({
        type: 'table_advanced',
        table,
        throughVersion,
      });
    }
    if (maxV > highWater) {
      highWater = maxV;
      await safeWrite({
        type: 'database_advanced',
        throughVersion: highWater,
      });
    }
  };

  const scheduleFlush = () => {
    if (flushScheduled) return;
    flushScheduled = true;
    queueMicrotask(() => {
      void flushCoalesced();
    });
  };

  ctx.hub.register({
    connectionId,
    tenantId: auth.tid,
    send: (msg: TableAdvancedMessage) => {
      if (closed) return;
      const prev = pending.get(msg.table) ?? 0;
      if (msg.throughVersion > prev) {
        pending.set(msg.table, msg.throughVersion);
      }
      scheduleFlush();
    },
  });

  if (ctx.env.MTDS_DRAINING) {
    await safeWrite({
      type: 'server_draining',
      serverId: ctx.env.MTDS_SERVER_ID,
      message: 'server is draining; open a session on another node',
    });
  }

  const clientEpochHeader = req.headers['x-mtds-discovery-epoch'];
  const clientEpoch =
    typeof clientEpochHeader === 'string' ? Number(clientEpochHeader) : NaN;
  if (
    Number.isFinite(clientEpoch) &&
    clientEpoch >= 0 &&
    clientEpoch < ctx.env.MTDS_DISCOVERY_EPOCH
  ) {
    await safeWrite({
      type: 'discovery_stale',
      epoch: ctx.env.MTDS_DISCOVERY_EPOCH,
      clientEpoch,
    });
  }

  const emitHeartbeat = async () => {
    if (closed) return;
    try {
      const result = await ctx.pool.query<{ m: string | null }>(
        `SELECT MAX(server_version)::text AS m
         FROM mtds_change_log
         WHERE tenant_id = $1`,
        [auth.tid],
      );
      const dbMax = Number(result.rows[0]?.m ?? 0);
      highWater = Math.max(highWater, dbMax);
    } catch (err) {
      await safeWrite({
        type: 'error',
        code: 'unavailable',
        message: err instanceof Error ? err.message : 'heartbeat query failed',
        retryable: true,
      });
      close();
      if (!res.writableEnded) res.end();
      return;
    }

    await safeWrite({
      type: 'heartbeat',
      serverVersion: highWater,
    });

    const exp = auth.claims.exp;
    if (exp !== undefined && !tokenExpiringSent) {
      const now = Math.floor(Date.now() / 1000);
      if (exp - now <= TOKEN_EXPIRING_LEAD_SECONDS) {
        tokenExpiringSent = true;
        await safeWrite({
          type: 'token_expiring',
          exp,
          secondsRemaining: Math.max(0, exp - now),
        });
      }
    }

    if (ctx.env.MTDS_DRAINING) {
      await safeWrite({
        type: 'server_draining',
        serverId: ctx.env.MTDS_SERVER_ID,
      });
    }
  };

  const heartbeatMs = ctx.env.MTDS_EVENT_HEARTBEAT_SECONDS * 1000;
  timers.push(
    setInterval(() => {
      void emitHeartbeat();
    }, heartbeatMs),
  );
  timers.push(
    setInterval(() => {
      void flushCoalesced();
    }, 50),
  );

  await emitHeartbeat();

  await new Promise<void>((resolve) => {
    const done = () => {
      close();
      resolve();
    };
    req.once('close', done);
    res.once('close', done);
  });
};
