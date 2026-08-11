import http from 'node:http';
import { WebSocketServer, type WebSocket } from 'ws';
import type { JwtVerifyOptions } from '../auth/jwt.js';
import type { Env } from '../config/env.js';
import type { NotificationHub } from '../notification/hub.js';
import type { Logger } from '../observability/logger.js';
import { metrics } from '../observability/metrics.js';
import type { PgPool } from '../postgres/pool.js';
import { MtdsConnection } from './connection.js';

export interface MtdsWebSocketServerOptions {
  env: Env;
  pool: PgPool;
  hub: NotificationHub;
  logger: Logger;
  jwt: JwtVerifyOptions;
}

export interface RunningServer {
  httpServer: http.Server;
  wss: WebSocketServer;
  close(): Promise<void>;
}

function extractToken(url: URL): string | undefined {
  return (
    url.searchParams.get('token') ??
    url.searchParams.get('access_token') ??
    undefined
  );
}

export async function startMtdsWebSocketServer(
  options: MtdsWebSocketServerOptions,
): Promise<RunningServer> {
  const { env, pool, hub, logger, jwt } = options;

  if (!env.MTDS_ALLOW_INSECURE_WS) {
    logger.warn(
      'MTDS_ALLOW_INSECURE_WS is false; ensure TLS termination is configured in front of this process',
    );
  }

  const httpServer = http.createServer((req, res) => {
    if (req.url === '/healthz') {
      res.writeHead(200, { 'content-type': 'application/json' });
      res.end(JSON.stringify({ ok: true, serverId: env.MTDS_SERVER_ID }));
      return;
    }
    if (req.url === '/metrics') {
      res.writeHead(200, { 'content-type': 'application/json' });
      res.end(JSON.stringify(metrics.snapshot()));
      return;
    }
    res.writeHead(404);
    res.end();
  });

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

  await new Promise<void>((resolve, reject) => {
    httpServer.listen(env.MTDS_PORT, () => resolve());
    httpServer.once('error', reject);
  });

  logger.info('MTDS WebSocket server listening', {
    server_id: env.MTDS_SERVER_ID,
    port: env.MTDS_PORT,
  });

  return {
    httpServer,
    wss,
    async close() {
      await new Promise<void>((resolve, reject) => {
        wss.close((err) => (err ? reject(err) : resolve()));
      });
      await new Promise<void>((resolve, reject) => {
        httpServer.close((err) => (err ? reject(err) : resolve()));
      });
    },
  };
}
