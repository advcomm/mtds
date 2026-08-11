import { readdir, readFile } from 'node:fs/promises';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import pg from 'pg';
import { loadEnv } from '../config/env.js';
import { createLogger } from '../observability/logger.js';

const { Client } = pg;

function migrationsDir(): string {
  const here = path.dirname(fileURLToPath(import.meta.url));
  // src/postgres -> ../../migrations ; dist/postgres -> ../../migrations
  return path.resolve(here, '../../migrations');
}

export async function runMigrations(databaseUrl: string): Promise<string[]> {
  const client = new Client({ connectionString: databaseUrl });
  await client.connect();
  const applied: string[] = [];
  try {
    await client.query(`
      CREATE TABLE IF NOT EXISTS mtds_schema_migrations (
        id TEXT PRIMARY KEY,
        applied_at TIMESTAMPTZ NOT NULL DEFAULT now()
      )
    `);

    const dir = migrationsDir();
    const files = (await readdir(dir))
      .filter((f) => f.endsWith('.sql'))
      .sort();

    for (const file of files) {
      const exists = await client.query(
        'SELECT 1 FROM mtds_schema_migrations WHERE id = $1',
        [file],
      );
      if ((exists.rowCount ?? 0) > 0) continue;

      const sql = await readFile(path.join(dir, file), 'utf8');
      await client.query('BEGIN');
      try {
        await client.query(sql);
        await client.query(
          'INSERT INTO mtds_schema_migrations (id) VALUES ($1)',
          [file],
        );
        await client.query('COMMIT');
        applied.push(file);
      } catch (err) {
        await client.query('ROLLBACK');
        throw err;
      }
    }
  } finally {
    await client.end();
  }
  return applied;
}

async function main(): Promise<void> {
  const env = loadEnv();
  const logger = createLogger(env.MTDS_LOG_LEVEL, { component: 'migrate' });
  const applied = await runMigrations(env.MTDS_DATABASE_URL);
  logger.info('Migrations complete', { applied });
}

const isDirect =
  process.argv[1] &&
  fileURLToPath(import.meta.url) === path.resolve(process.argv[1]);

if (isDirect) {
  main().catch((err) => {
    console.error(err);
    process.exit(1);
  });
}
