import fs from 'node:fs';
import net from 'node:net';
import path from 'node:path';
import http from 'node:http';
import { WebSocketServer, type WebSocket } from 'ws';
import type { JwtVerifyOptions } from '../auth/jwt.js';
import type { Env } from '../config/env.js';
import { MutationProcessor } from '../mutation/processor.js';
import type { NotificationHub } from '../notification/hub.js';
import type { Logger } from '../observability/logger.js';
import { metrics } from '../observability/metrics.js';
import type { PgPool } from '../postgres/pool.js';
import { MtdsConnection } from '../websocket/connection.js';
import { dispatchV2, dispatchV3, handleInternalHealth } from '../http/router.js';
import { ReplicaRegistry, type V2HandlerContext } from '../v2/context.js';
import type { V3HandlerContext } from '../v3/context.js';

export interface MtdsServerOptions {
  env: Env;
  pool: PgPool;
  hub: NotificationHub;
  logger: Logger;
  jwt: JwtVerifyOptions;
}

export interface RunningMtdsServer {
  /** Primary HTTP server (TCP when enabled; also used for WS upgrade). */
  httpServer: http.Server;
  /** UDS HTTP server when listen mode includes uds; may equal httpServer when uds-only. */
  udsServer?: http.Server;
  wss: WebSocketServer;
  udsPath?: string;
  tcpPort?: number;
  close(): Promise<void>;
}

function extractToken(url: URL): string | undefined {
  return (
    url.searchParams.get('token') ??
    url.searchParams.get('access_token') ??
    undefined
  );
}

function removeStaleSocket(path: string, logger: Logger): void {
  try {
    if (fs.existsSync(path)) {
      fs.unlinkSync(path);
      logger.info('Removed stale UDS path', { path });
    }
  } catch (err) {
    logger.warn('Failed to remove stale UDS path', {
      path,
      error: err instanceof Error ? err.message : String(err),
    });
  }
}

function chmodSocket(path: string, modeOctal: string, logger: Logger): void {
  // Best-effort; Windows UDS (named pipe / AF_UNIX) may not support chmod.
  if (process.platform === 'win32') return;
  try {
    fs.chmodSync(path, Number.parseInt(modeOctal, 8));
  } catch (err) {
    logger.warn('chmod on UDS path failed (best-effort)', {
      path,
      mode: modeOctal,
      error: err instanceof Error ? err.message : String(err),
    });
  }
}

function listenUnix(server: http.Server, path: string): Promise<void> {
  return new Promise((resolve, reject) => {
    const onError = (err: Error) => {
      server.off('listening', onListening);
      reject(err);
    };
    const onListening = () => {
      server.off('error', onError);
      resolve();
    };
    server.once('error', onError);
    server.once('listening', onListening);
    server.listen(path);
  });
}

function listenTcp(server: http.Server, port: number): Promise<void> {
  return new Promise((resolve, reject) => {
    const onError = (err: Error) => {
      server.off('listening', onListening);
      reject(err);
    };
    const onListening = () => {
      server.off('error', onError);
      resolve();
    };
    server.once('error', onError);
    server.once('listening', onListening);
    server.listen(port);
  });
}

function createRequestHandler(
  options: MtdsServerOptions,
  v2ctx: V2HandlerContext,
): http.RequestListener {
  const { env, logger } = options;
  return (req, res) => {
    void (async () => {
      try {
        if (await handleInternalHealth(v2ctx, req, res)) return;

        const host = req.headers.host ?? 'localhost';
        const url = new URL(req.url ?? '/', `http://${host}`);

        if (url.pathname === '/healthz') {
          res.writeHead(200, { 'content-type': 'application/json' });
          res.end(JSON.stringify({ ok: true, serverId: env.MTDS_SERVER_ID }));
          return;
        }
        if (url.pathname === '/metrics') {
          res.writeHead(200, { 'content-type': 'application/json' });
          res.end(JSON.stringify(metrics.snapshot()));
          return;
        }

        const v2 = await dispatchV2(v2ctx, req, res);
        if (v2.handled) return;

        const v3 = await dispatchV3(v2ctx as V3HandlerContext, req, res);
        if (v3.handled) return;

        res.writeHead(404);
        res.end();
      } catch (err) {
        logger.error('HTTP request handler failed', {
          error: err instanceof Error ? err.message : String(err),
        });
        if (!res.headersSent) {
          res.writeHead(500);
          res.end();
        }
      }
    })();
  };
}

function attachWebSocket(
  httpServer: http.Server,
  options: MtdsServerOptions,
): WebSocketServer {
  const { env, pool, hub, logger, jwt } = options;
  const wss = new WebSocketServer({
    server: httpServer,
    maxPayload: env.MTDS_MAX_MESSAGE_BYTES,
  });

  wss.on('connection', (ws: WebSocket, req) => {
    const host = req.headers.host ?? 'localhost';
    const url = new URL(req.url ?? '/', `http://${host}`);
    const token = extractToken(url);

    const conn = new MtdsConnection({
      ws,
      pool,
      env,
      logger,
      hub,
      jwt,
      initialToken: token,
    });
    void conn.start();
  });

  return wss;
}

/**
 * Unified MTDS server: HTTP V2 over UDS (and/or TCP) + WebSocket V1 upgrade.
 *
 * Listen modes:
 * - `uds` — no public TCP (production behind HAProxy)
 * - `tcp` — TCP only (dev / legacy)
 * - `both` — UDS + TCP (default for tests / migration)
 *
 * Trust boundary: HAProxy strips client `X-MTDS-Internal-*` and injects trusted
 * copies onto the UDS hop. Node's auth-context also strips untrusted copies
 * (see `stripInternalHeaders`).
 */
export async function startMtdsServer(
  options: MtdsServerOptions,
): Promise<RunningMtdsServer> {
  const { env, pool, hub, logger, jwt } = options;

  if (!env.MTDS_ALLOW_INSECURE_WS) {
    logger.warn(
      'MTDS_ALLOW_INSECURE_WS is false; ensure TLS termination is configured in front of this process',
    );
  }

  const processor = new MutationProcessor({ pool, logger });
  const replicas = new ReplicaRegistry();
  const v2ctx: V2HandlerContext = {
    env,
    pool,
    hub,
    logger,
    jwt,
    processor,
    replicas,
  };

  const handler = createRequestHandler(options, v2ctx);
  const mode = env.MTDS_LISTEN_MODE;

  let httpServer: http.Server;
  let udsServer: http.Server | undefined;
  let wss: WebSocketServer;
  let udsPath: string | undefined;
  let tcpPort: number | undefined;

  const serversToClose: http.Server[] = [];
  const wssList: WebSocketServer[] = [];

  if (mode === 'uds' || mode === 'both') {
    udsPath = env.MTDS_UDS_PATH;
    removeStaleSocket(udsPath, logger);
    // Ensure parent directory exists when possible (e.g. /run/mtds).
    try {
      const dir = path.dirname(udsPath);
      if (dir && dir !== '.') fs.mkdirSync(dir, { recursive: true });
    } catch {
      // Parent may already exist or be managed by the OS (/run).
    }

    const udsHttp = http.createServer(handler);
    await listenUnix(udsHttp, udsPath);
    chmodSocket(udsPath, env.MTDS_UDS_MODE, logger);
    udsServer = udsHttp;
    serversToClose.push(udsHttp);
    // Attach WS on UDS as well so V1 remains available behind HAProxy if needed.
    const udsWss = attachWebSocket(udsHttp, options);
    wssList.push(udsWss);
    httpServer = udsHttp;
    wss = udsWss;
    logger.info('MTDS listening on Unix domain socket', {
      server_id: env.MTDS_SERVER_ID,
      path: udsPath,
    });
  }

  if (mode === 'tcp' || mode === 'both') {
    tcpPort = env.MTDS_PORT;
    const tcpHttp = http.createServer(handler);
    await listenTcp(tcpHttp, tcpPort);
    serversToClose.push(tcpHttp);
    const tcpWss = attachWebSocket(tcpHttp, options);
    wssList.push(tcpWss);
    // Prefer TCP as the primary handle when both are enabled (dev/tests).
    httpServer = tcpHttp;
    wss = tcpWss;
    logger.info('MTDS listening on TCP', {
      server_id: env.MTDS_SERVER_ID,
      port: tcpPort,
    });
  }

  if (!httpServer! || !wss!) {
    throw new Error(`invalid MTDS_LISTEN_MODE: ${mode}`);
  }

  let closed = false;
  return {
    httpServer,
    ...(udsServer ? { udsServer } : {}),
    wss,
    ...(udsPath ? { udsPath } : {}),
    ...(tcpPort !== undefined ? { tcpPort } : {}),
    async close() {
      if (closed) return;
      closed = true;
      // Stop accepting; drain by closing WS + HTTP servers.
      for (const w of wssList) {
        await new Promise<void>((resolve, reject) => {
          w.close((err) => (err ? reject(err) : resolve()));
        });
      }
      for (const s of serversToClose) {
        await new Promise<void>((resolve, reject) => {
          s.close((err) => (err ? reject(err) : resolve()));
        });
      }
      if (udsPath) {
        try {
          if (fs.existsSync(udsPath)) fs.unlinkSync(udsPath);
        } catch (err) {
          logger.warn('Failed to unlink UDS path on shutdown', {
            path: udsPath,
            error: err instanceof Error ? err.message : String(err),
          });
        }
      }
    },
  };
}

/** @deprecated Prefer startMtdsServer; retained for call-site compatibility. */
export async function startMtdsWebSocketServer(
  options: MtdsServerOptions,
): Promise<RunningMtdsServer> {
  return startMtdsServer(options);
}

export function isServerListeningOnPath(path: string): Promise<boolean> {
  return new Promise((resolve) => {
    const client = net.createConnection({ path }, () => {
      client.end();
      resolve(true);
    });
    client.on('error', () => resolve(false));
  });
}
