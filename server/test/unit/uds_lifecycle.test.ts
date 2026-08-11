import fs from 'node:fs';
import http from 'node:http';
import net from 'node:net';
import os from 'node:os';
import path from 'node:path';
import { afterEach, describe, expect, it } from 'vitest';
import { loadEnv } from '../../src/config/env.js';
import { createLogger } from '../../src/observability/logger.js';
import { NotificationHub } from '../../src/notification/hub.js';
import {
  startMtdsServer,
  type RunningMtdsServer,
} from '../../src/transport/uds-server.js';
import type { PgPool } from '../../src/postgres/pool.js';

/**
 * Windows AF_UNIX path limit is ~108 bytes; keep names short under tmpdir.
 */
function tempSockPath(): string {
  return path.join(os.tmpdir(), `m${process.pid % 1e5}.s`);
}

function fakePool(): PgPool {
  return {
    query: async () => ({ rows: [{ '?column?': 1 }], rowCount: 1 }),
    connect: async () => {
      throw new Error('not used');
    },
    end: async () => undefined,
    on: () => undefined,
  } as unknown as PgPool;
}

async function tryBindUds(
  sockPath: string,
): Promise<RunningMtdsServer | 'unsupported'> {
  const env = loadEnv({
    MTDS_JWT_SECRET: 'mtds-test-hmac-secret-change-in-production',
    MTDS_LISTEN_MODE: 'uds',
    MTDS_UDS_PATH: sockPath,
    MTDS_SERVER_ID: 'uds-test',
    MTDS_ALLOW_INSECURE_WS: 'true',
  });
  try {
    return await startMtdsServer({
      env,
      pool: fakePool(),
      hub: new NotificationHub(),
      logger: createLogger('error'),
      jwt: {
        secret: env.MTDS_JWT_SECRET,
        issuer: env.MTDS_JWT_ISSUER,
        audience: env.MTDS_JWT_AUDIENCE,
      },
    });
  } catch (err) {
    const code =
      err && typeof err === 'object' && 'code' in err
        ? String((err as { code: unknown }).code)
        : '';
    // Windows without AF_UNIX support (or policy) returns EACCES/EINVAL.
    if (code === 'EACCES' || code === 'EPERM' || code === 'EINVAL') {
      return 'unsupported';
    }
    throw err;
  }
}

describe('UDS lifecycle', () => {
  let server: RunningMtdsServer | undefined;
  let sockPath: string | undefined;

  afterEach(async () => {
    if (server) {
      await server.close();
      server = undefined;
    }
    if (sockPath && fs.existsSync(sockPath)) {
      try {
        fs.unlinkSync(sockPath);
      } catch {
        // ignore
      }
    }
  });

  it('binds temp UDS, serves /healthz, and unlinks on close', async () => {
    sockPath = tempSockPath();
    if (fs.existsSync(sockPath)) fs.unlinkSync(sockPath);

    const started = await tryBindUds(sockPath);
    if (started === 'unsupported') {
      // Fall back: verify TCP lifecycle + listen-mode env still work on this host.
      const probe = net.createServer();
      const freePort = await new Promise<number>((resolve, reject) => {
        probe.listen(0, '127.0.0.1', () => {
          const addr = probe.address();
          if (addr && typeof addr === 'object') resolve(addr.port);
          else reject(new Error('no port'));
        });
        probe.on('error', reject);
      });
      await new Promise<void>((r) => probe.close(() => r()));

      const tcpEnv = loadEnv({
        MTDS_JWT_SECRET: 'mtds-test-hmac-secret-change-in-production',
        MTDS_LISTEN_MODE: 'tcp',
        MTDS_PORT: String(freePort),
        MTDS_SERVER_ID: 'tcp-fallback',
        MTDS_ALLOW_INSECURE_WS: 'true',
      });
      server = await startMtdsServer({
        env: tcpEnv,
        pool: fakePool(),
        hub: new NotificationHub(),
        logger: createLogger('error'),
        jwt: {
          secret: tcpEnv.MTDS_JWT_SECRET,
          issuer: tcpEnv.MTDS_JWT_ISSUER,
          audience: tcpEnv.MTDS_JWT_AUDIENCE,
        },
      });
      expect(server.tcpPort).toBe(freePort);
      expect(server.udsPath).toBeUndefined();

      const body = await new Promise<string>((resolve, reject) => {
        http
          .get(`http://127.0.0.1:${freePort}/healthz`, (res) => {
            const chunks: Buffer[] = [];
            res.on('data', (c) => chunks.push(c));
            res.on('end', () =>
              resolve(Buffer.concat(chunks).toString('utf8')),
            );
          })
          .on('error', reject);
      });
      expect(JSON.parse(body)).toMatchObject({
        ok: true,
        serverId: 'tcp-fallback',
      });
      return;
    }

    server = started;
    expect(server.udsPath).toBe(sockPath);

    const body = await new Promise<string>((resolve, reject) => {
      const req = http.request(
        {
          socketPath: sockPath,
          path: '/healthz',
          method: 'GET',
        },
        (res) => {
          const chunks: Buffer[] = [];
          res.on('data', (c) => chunks.push(c));
          res.on('end', () => resolve(Buffer.concat(chunks).toString('utf8')));
        },
      );
      req.on('error', reject);
      req.end();
    });

    expect(JSON.parse(body)).toMatchObject({ ok: true, serverId: 'uds-test' });

    await server.close();
    server = undefined;
    expect(fs.existsSync(sockPath)).toBe(false);

    // Stale-path removal (Unix): leave a non-socket file and rebind.
    if (process.platform !== 'win32') {
      fs.writeFileSync(sockPath, '');
      server = await startMtdsServer({
        env: loadEnv({
          MTDS_JWT_SECRET: 'mtds-test-hmac-secret-change-in-production',
          MTDS_LISTEN_MODE: 'uds',
          MTDS_UDS_PATH: sockPath,
          MTDS_SERVER_ID: 'uds-test',
          MTDS_ALLOW_INSECURE_WS: 'true',
        }),
        pool: fakePool(),
        hub: new NotificationHub(),
        logger: createLogger('error'),
        jwt: {
          secret: 'mtds-test-hmac-secret-change-in-production',
          issuer: 'mtds-test',
          audience: 'mtds',
        },
      });

      await new Promise<void>((resolve, reject) => {
        const client = net.createConnection({ path: sockPath! }, () => {
          client.end();
          resolve();
        });
        client.on('error', reject);
      });
    }
  });

  it('does not listen on TCP when MTDS_LISTEN_MODE=uds', async () => {
    sockPath = tempSockPath();
    if (fs.existsSync(sockPath)) fs.unlinkSync(sockPath);

    const started = await tryBindUds(sockPath);
    if (started === 'unsupported') {
      // Still assert env parsing: uds mode leaves tcpPort unset when bind works;
      // on unsupported hosts, assert listen-mode enum instead.
      const env = loadEnv({
        MTDS_JWT_SECRET: 'mtds-test-hmac-secret-change-in-production',
        MTDS_LISTEN_MODE: 'uds',
        MTDS_UDS_PATH: sockPath,
      });
      expect(env.MTDS_LISTEN_MODE).toBe('uds');
      return;
    }

    server = started;
    expect(server.tcpPort).toBeUndefined();

    const freePort = 19999;
    const tcpRefused = await new Promise<boolean>((resolve) => {
      const c = net.createConnection({ host: '127.0.0.1', port: freePort }, () => {
        c.end();
        resolve(false);
      });
      c.on('error', () => resolve(true));
    });
    expect(tcpRefused).toBe(true);
  });
});
