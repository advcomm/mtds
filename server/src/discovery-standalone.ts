import http from 'node:http';
import { loadEnv } from './config/env.js';
import { buildDiscoveryDocument } from './discovery/document.js';
import { createLogger } from './observability/logger.js';

async function main(): Promise<void> {
  const env = loadEnv({
    ...process.env,
    MTDS_JWT_SECRET:
      process.env.MTDS_JWT_SECRET ?? 'discovery-standalone-unused-secret',
  });
  const logger = createLogger(env.MTDS_LOG_LEVEL, { component: 'discovery' });
  const document = buildDiscoveryDocument(env);
  const body = JSON.stringify(document, null, 2);

  const server = http.createServer((req, res) => {
    if (req.method === 'GET' && req.url?.startsWith('/.well-known/mtds_server.json')) {
      res.writeHead(200, {
        'content-type': 'application/json; charset=utf-8',
        'cache-control': 'public, max-age=60',
      });
      res.end(body);
      return;
    }
    if (req.method === 'GET' && req.url === '/healthz') {
      res.writeHead(200, { 'content-type': 'application/json' });
      res.end(JSON.stringify({ ok: true }));
      return;
    }
    res.writeHead(404);
    res.end();
  });

  await new Promise<void>((resolve, reject) => {
    server.listen(env.MTDS_DISCOVERY_PORT, () => resolve());
    server.once('error', reject);
  });

  logger.info('Discovery endpoint listening', {
    port: env.MTDS_DISCOVERY_PORT,
    path: '/.well-known/mtds_server.json',
    version: document.version,
    epoch: document.epoch,
    servers: document.servers.length,
    transports:
      document.version === 2
        ? document.servers.map((s) => s.transports ?? []).flat()
        : undefined,
  });

  const shutdown = () => {
    server.close(() => process.exit(0));
  };
  process.on('SIGINT', shutdown);
  process.on('SIGTERM', shutdown);
}

main().catch((err) => {
  console.error(err);
  process.exit(1);
});
