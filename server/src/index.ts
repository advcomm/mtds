import { loadEnv } from './config/env.js';
import { createLogger } from './observability/logger.js';
import { createPool } from './postgres/pool.js';
import { runMigrations } from './postgres/migrate.js';
import { notificationHub } from './notification/hub.js';
import { startChangeListener } from './notification/listen.js';
import { startMtdsWebSocketServer } from './websocket/server.js';

async function main(): Promise<void> {
  const env = loadEnv();
  const logger = createLogger(env.MTDS_LOG_LEVEL, {
    server_id: env.MTDS_SERVER_ID,
  });

  logger.info('Running migrations');
  const applied = await runMigrations(env.MTDS_DATABASE_URL);
  if (applied.length > 0) {
    logger.info('Applied migrations', { applied });
  }

  const pool = createPool(env.MTDS_DATABASE_URL, logger);
  const listener = await startChangeListener({
    databaseUrl: env.MTDS_DATABASE_URL,
    hub: notificationHub,
    logger,
  });

  const server = await startMtdsWebSocketServer({
    env,
    pool,
    hub: notificationHub,
    logger,
    jwt: {
      secret: env.MTDS_JWT_SECRET,
      issuer: env.MTDS_JWT_ISSUER,
      audience: env.MTDS_JWT_AUDIENCE,
    },
  });

  let shuttingDown = false;
  const shutdown = async (signal: string) => {
    if (shuttingDown) return;
    shuttingDown = true;
    logger.info('Graceful shutdown starting', { signal });
    try {
      await server.close();
      await listener.stop();
      await pool.end();
      logger.info('Shutdown complete');
      process.exit(0);
    } catch (err) {
      logger.error('Shutdown failed', {
        error: err instanceof Error ? err.message : String(err),
      });
      process.exit(1);
    }
  };

  process.on('SIGINT', () => void shutdown('SIGINT'));
  process.on('SIGTERM', () => void shutdown('SIGTERM'));
}

main().catch((err) => {
  console.error(err);
  process.exit(1);
});
