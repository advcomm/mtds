import type { IncomingMessage, ServerResponse } from 'node:http';
import {
  authenticateV2Request,
  authenticateProtocolRequest,
} from '../http/auth-context.js';
import { HttpError, writeJsonError } from '../http/errors.js';
import { generateRequestId } from '../http/stream-utils.js';
import { metrics } from '../observability/metrics.js';
import type { V2HandlerContext } from '../v2/context.js';
import { handleEvents } from '../v2/events/handler.js';
import {
  handleMutationStatus,
  handleMutationsPost,
} from '../v2/mutations/handler.js';
import { handleSync } from '../v2/sync/handler.js';
import { handleSnapshot } from '../v2/snapshot/handler.js';
import { handleSchema } from '../v2/schema/handler.js';
import { handleStatus } from '../v2/status/handler.js';
import {
  handleReplicaHeartbeat,
  handleReplicaRetire,
} from '../v2/replica/handler.js';
import type { V3HandlerContext } from '../v3/context.js';
import { handlePullV3, handleSnapshotV3 } from '../v3/handlers.js';

type RouteHandler = (
  ctx: V2HandlerContext,
  req: IncomingMessage,
  res: ServerResponse,
  params: Record<string, string>,
  url: URL,
) => Promise<void>;

interface Route {
  method: string;
  pattern: string;
  handler: RouteHandler;
}

function matchRoute(
  pattern: string,
  pathname: string,
): Record<string, string> | null {
  const patternParts = pattern.split('/').filter(Boolean);
  const pathParts = pathname.split('/').filter(Boolean);
  if (patternParts.length !== pathParts.length) return null;
  const params: Record<string, string> = {};
  for (let i = 0; i < patternParts.length; i++) {
    const pp = patternParts[i]!;
    const vp = pathParts[i]!;
    if (pp.startsWith(':')) {
      params[pp.slice(1)] = decodeURIComponent(vp);
    } else if (pp !== vp) {
      return null;
    }
  }
  return params;
}

async function withAuth(
  ctx: V2HandlerContext,
  req: IncomingMessage,
  res: ServerResponse,
  params: Record<string, string>,
  url: URL,
  handler: typeof handleEvents,
): Promise<void> {
  try {
    const auth = await authenticateV2Request(req, ctx.jwt);
    await handler(ctx, auth, req, res, params, url);
  } catch (err) {
    if (err instanceof HttpError) {
      if (err.status === 401) metrics.authFailures += 1;
      writeJsonError(res, err);
      return;
    }
    throw err;
  }
}

const v2Routes: Route[] = [
  {
    method: 'GET',
    pattern: '/mtds/v2/events',
    handler: (ctx, req, res, params, url) =>
      withAuth(ctx, req, res, params, url, handleEvents),
  },
  {
    method: 'POST',
    pattern: '/mtds/v2/mutations',
    handler: (ctx, req, res, params, url) =>
      withAuth(ctx, req, res, params, url, handleMutationsPost),
  },
  {
    method: 'GET',
    pattern: '/mtds/v2/mutations/:replicaId/:mutationSeq',
    handler: (ctx, req, res, params, url) =>
      withAuth(ctx, req, res, params, url, handleMutationStatus),
  },
  {
    method: 'GET',
    pattern: '/mtds/v2/sync/:table',
    handler: (ctx, req, res, params, url) =>
      withAuth(ctx, req, res, params, url, handleSync),
  },
  {
    method: 'GET',
    pattern: '/mtds/v2/snapshot/:table',
    handler: (ctx, req, res, params, url) =>
      withAuth(ctx, req, res, params, url, handleSnapshot),
  },
  {
    method: 'GET',
    pattern: '/mtds/v2/schema',
    handler: (ctx, req, res, params, url) =>
      withAuth(ctx, req, res, params, url, handleSchema),
  },
  {
    method: 'GET',
    pattern: '/mtds/v2/status',
    handler: (ctx, req, res, params, url) =>
      withAuth(ctx, req, res, params, url, handleStatus),
  },
  {
    method: 'POST',
    pattern: '/mtds/v2/replica/heartbeat',
    handler: (ctx, req, res, params, url) =>
      withAuth(ctx, req, res, params, url, handleReplicaHeartbeat),
  },
  {
    method: 'POST',
    pattern: '/mtds/v2/replica/retire',
    handler: (ctx, req, res, params, url) =>
      withAuth(ctx, req, res, params, url, handleReplicaRetire),
  },
];

type V3RouteHandler = (
  ctx: V3HandlerContext,
  req: IncomingMessage,
  res: ServerResponse,
) => Promise<void>;

interface V3Route {
  method: string;
  pattern: string;
  handler: V3RouteHandler;
}

async function withV3Auth(
  ctx: V3HandlerContext,
  req: IncomingMessage,
  res: ServerResponse,
  handler: (
    ctx: V3HandlerContext,
    auth: Awaited<ReturnType<typeof authenticateProtocolRequest>>,
    req: IncomingMessage,
    res: ServerResponse,
  ) => Promise<void>,
): Promise<void> {
  try {
    const auth = await authenticateProtocolRequest(req, ctx.jwt, [3]);
    await handler(ctx, auth, req, res);
  } catch (err) {
    if (err instanceof HttpError) {
      if (err.status === 401) metrics.authFailures += 1;
      writeJsonError(res, err);
      return;
    }
    throw err;
  }
}

const v3Routes: V3Route[] = [
  {
    method: 'POST',
    pattern: '/mtds/v3/replicate/pull',
    handler: (ctx, req, res) => withV3Auth(ctx, req, res, handlePullV3),
  },
  {
    method: 'POST',
    pattern: '/mtds/v3/replicate/snapshot',
    handler: (ctx, req, res) => withV3Auth(ctx, req, res, handleSnapshotV3),
  },
];

export interface RouterResult {
  handled: boolean;
}

/**
 * Dispatch `/mtds/v2/*` routes. Returns `{ handled: false }` when no match.
 */
export async function dispatchV2(
  ctx: V2HandlerContext,
  req: IncomingMessage,
  res: ServerResponse,
): Promise<RouterResult> {
  const host = req.headers.host ?? 'localhost';
  const url = new URL(req.url ?? '/', `http://${host}`);
  const method = (req.method ?? 'GET').toUpperCase();

  for (const route of v2Routes) {
    if (route.method !== method) continue;
    const params = matchRoute(route.pattern, url.pathname);
    if (!params) continue;
    const requestId = generateRequestId();
    res.setHeader('x-mtds-request-id', requestId);
    try {
      await route.handler(ctx, req, res, params, url);
    } catch (err) {
      ctx.logger.error('V2 handler error', {
        error: err instanceof Error ? err.message : String(err),
        path: url.pathname,
        request_id: requestId,
      });
      if (!res.headersSent) {
        writeJsonError(
          res,
          new HttpError(
            503,
            'unavailable',
            err instanceof Error ? err.message : 'internal error',
            true,
          ),
        );
      } else if (!res.writableEnded) {
        res.end();
      }
    }
    return { handled: true };
  }

  return { handled: false };
}

/**
 * Dispatch `/mtds/v3/*` routes.
 */
export async function dispatchV3(
  ctx: V3HandlerContext,
  req: IncomingMessage,
  res: ServerResponse,
): Promise<RouterResult> {
  const host = req.headers.host ?? 'localhost';
  const url = new URL(req.url ?? '/', `http://${host}`);
  const method = (req.method ?? 'GET').toUpperCase();

  for (const route of v3Routes) {
    if (route.method !== method) continue;
    const params = matchRoute(route.pattern, url.pathname);
    if (!params) continue;
    const requestId = generateRequestId();
    res.setHeader('x-mtds-request-id', requestId);
    try {
      await route.handler(ctx, req, res);
    } catch (err) {
      ctx.logger.error('V3 handler error', {
        error: err instanceof Error ? err.message : String(err),
        path: url.pathname,
        request_id: requestId,
      });
      if (!res.headersSent) {
        writeJsonError(
          res,
          new HttpError(
            503,
            'unavailable',
            err instanceof Error ? err.message : 'internal error',
            true,
          ),
        );
      } else if (!res.writableEnded) {
        res.end();
      }
    }
    return { handled: true };
  }

  return { handled: false };
}

/**
 * GET /internal/health — process + optional DB ping.
 * Used by HAProxy backend checks over UDS.
 */
export async function handleInternalHealth(
  ctx: Pick<V2HandlerContext, 'pool' | 'env' | 'logger'>,
  req: IncomingMessage,
  res: ServerResponse,
): Promise<boolean> {
  const host = req.headers.host ?? 'localhost';
  const url = new URL(req.url ?? '/', `http://${host}`);
  if (url.pathname !== '/internal/health') return false;
  if ((req.method ?? 'GET').toUpperCase() !== 'GET') {
    res.writeHead(405);
    res.end();
    return true;
  }

  let dbOk = false;
  let dbError: string | undefined;
  try {
    await ctx.pool.query('SELECT 1');
    dbOk = true;
  } catch (err) {
    dbError = err instanceof Error ? err.message : String(err);
  }

  const ok = dbOk && !ctx.env.MTDS_DRAINING;
  const body = {
    ok,
    serverId: ctx.env.MTDS_SERVER_ID,
    draining: ctx.env.MTDS_DRAINING,
    db: dbOk ? 'up' : 'down',
    ...(dbError ? { dbError } : {}),
  };
  res.writeHead(ok ? 200 : 503, { 'content-type': 'application/json' });
  res.end(JSON.stringify(body));
  return true;
}
