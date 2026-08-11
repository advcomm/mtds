import { spawn, type ChildProcess } from 'node:child_process';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { DATABASE_URL, TEST_JWT } from './test_client.js';

const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '../../..');
const serverEntry = path.join(root, 'server', 'src', 'index.ts');

export interface ManagedServer {
  id: string;
  port: number;
  url: string;
  process: ChildProcess;
  getLogs(): { stdout: string; stderr: string };
  stop(): Promise<void>;
}

async function waitForHealth(port: number, timeoutMs = 30_000): Promise<void> {
  const deadline = Date.now() + timeoutMs;
  let lastErr: unknown;
  while (Date.now() < deadline) {
    try {
      const res = await fetch(`http://127.0.0.1:${port}/healthz`);
      if (res.ok) return;
    } catch (err) {
      lastErr = err;
    }
    await new Promise((r) => setTimeout(r, 200));
  }
  throw new Error(`Server on ${port} did not become healthy: ${String(lastErr)}`);
}

export async function startServer(options: {
  id: string;
  port: number;
}): Promise<ManagedServer> {
  const env = {
    ...process.env,
    MTDS_SERVER_ID: options.id,
    MTDS_PORT: String(options.port),
    // Integration harness uses TCP only; UDS is covered by unit tests + compose v2.
    MTDS_LISTEN_MODE: 'tcp',
    MTDS_DATABASE_URL: DATABASE_URL,
    MTDS_JWT_SECRET: TEST_JWT.secret,
    MTDS_JWT_ISSUER: TEST_JWT.issuer,
    MTDS_JWT_AUDIENCE: TEST_JWT.audience,
    MTDS_ALLOW_INSECURE_WS: 'true',
    MTDS_PUBLIC_WS_URL: `ws://127.0.0.1:${options.port}`,
    MTDS_EVENT_HEARTBEAT_SECONDS: '2',
    MTDS_LOG_LEVEL: 'warn',
  };

  const child = spawn(
    process.execPath,
    ['--import', 'tsx', serverEntry],
    {
      env,
      cwd: path.join(root, 'server'),
      stdio: ['ignore', 'pipe', 'pipe'],
    },
  );

  let stdout = '';
  let stderr = '';
  child.stdout?.on('data', (chunk: Buffer) => {
    stdout += chunk.toString('utf8');
  });
  child.stderr?.on('data', (chunk: Buffer) => {
    stderr += chunk.toString('utf8');
  });

  try {
    await waitForHealth(options.port);
  } catch (err) {
    child.kill('SIGTERM');
    throw new Error(`${String(err)}\nstdout:\n${stdout}\nstderr:\n${stderr}`);
  }

  return {
    id: options.id,
    port: options.port,
    url: `ws://127.0.0.1:${options.port}`,
    process: child,
    getLogs: () => ({ stdout, stderr }),
    async stop() {
      if (child.killed || child.exitCode != null) return;
      if (process.platform === 'win32' && child.pid) {
        await new Promise<void>((resolve) => {
          const killer = spawn('taskkill', ['/pid', String(child.pid), '/T', '/F'], {
            stdio: 'ignore',
          });
          const t = setTimeout(() => resolve(), 3000);
          killer.on('exit', () => {
            clearTimeout(t);
            resolve();
          });
          killer.on('error', () => {
            clearTimeout(t);
            resolve();
          });
        });
        return;
      }
      child.kill('SIGTERM');
      await new Promise<void>((resolve) => {
        const t = setTimeout(() => {
          child.kill('SIGKILL');
          resolve();
        }, 5000);
        child.once('exit', () => {
          clearTimeout(t);
          resolve();
        });
      });
    },
  };
}

export async function ensureMigrated(): Promise<void> {
  const migrateEntry = path.join(root, 'server', 'src', 'postgres', 'migrate.ts');
  await new Promise<void>((resolve, reject) => {
    const child = spawn(
      process.execPath,
      ['--import', 'tsx', migrateEntry],
      {
        env: {
          ...process.env,
          MTDS_DATABASE_URL: DATABASE_URL,
          MTDS_JWT_SECRET: TEST_JWT.secret,
        },
        cwd: path.join(root, 'server'),
        stdio: 'inherit',
      },
    );
    child.on('exit', (code) => {
      if (code === 0) resolve();
      else reject(new Error(`migrate exited ${code}`));
    });
  });
}
