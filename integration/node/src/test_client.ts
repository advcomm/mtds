import { randomUUID } from 'node:crypto';
import { createSecretKey } from 'node:crypto';
import * as jose from 'jose';
import pg from 'pg';
import WebSocket from 'ws';

export const TEST_JWT = {
  secret: process.env.MTDS_JWT_SECRET ?? 'mtds-test-hmac-secret-change-in-production',
  issuer: process.env.MTDS_JWT_ISSUER ?? 'mtds-test',
  audience: process.env.MTDS_JWT_AUDIENCE ?? 'mtds',
};

export const DATABASE_URL =
  process.env.MTDS_DATABASE_URL ?? 'postgres://mtds:mtds@127.0.0.1:5432/mtds';

export async function signToken(tid: string): Promise<string> {
  const key = createSecretKey(Buffer.from(TEST_JWT.secret, 'utf8'));
  return new jose.SignJWT({ tid })
    .setProtectedHeader({ alg: 'HS256' })
    .setIssuer(TEST_JWT.issuer)
    .setAudience(TEST_JWT.audience)
    .setIssuedAt()
    .setExpirationTime('1h')
    .sign(key);
}

export type JsonMessage = Record<string, unknown> & { type: string };

export class TestClient {
  private ws: WebSocket | null = null;
  private readonly queue: JsonMessage[] = [];
  private waiters: Array<(msg: JsonMessage) => void> = [];

  constructor(
    readonly url: string,
    readonly replicaId: string = randomUUID(),
  ) {}

  async connect(token: string): Promise<void> {
    const sep = this.url.includes('?') ? '&' : '?';
    const wsUrl = `${this.url}${sep}token=${encodeURIComponent(token)}`;
    this.ws = new WebSocket(wsUrl);
    await new Promise<void>((resolve, reject) => {
      this.ws!.once('open', () => resolve());
      this.ws!.once('error', reject);
    });
    this.ws.on('message', (data) => {
      const msg = JSON.parse(data.toString('utf8')) as JsonMessage;
      const waiter = this.waiters.shift();
      if (waiter) waiter(msg);
      else this.queue.push(msg);
    });
  }

  send(msg: unknown): void {
    this.ws!.send(JSON.stringify(msg));
  }

  async recv(timeoutMs = 10_000): Promise<JsonMessage> {
    if (this.queue.length > 0) return this.queue.shift()!;
    return new Promise((resolve, reject) => {
      const timer = setTimeout(() => {
        this.waiters = this.waiters.filter((w) => w !== onMsg);
        reject(new Error('recv timeout'));
      }, timeoutMs);
      const onMsg = (msg: JsonMessage) => {
        clearTimeout(timer);
        resolve(msg);
      };
      this.waiters.push(onMsg);
    });
  }

  async recvOfType(type: string, timeoutMs = 10_000): Promise<JsonMessage> {
    const deadline = Date.now() + timeoutMs;
    while (Date.now() < deadline) {
      const msg = await this.recv(Math.max(1, deadline - Date.now()));
      if (msg.type === type) return msg;
      // Ignore notification hints while waiting for a specific reply.
      if (msg.type === 'table_advanced' || msg.type === 'pong') continue;
      if (msg.type === 'error') {
        throw new Error(`server error while waiting for ${type}: ${JSON.stringify(msg)}`);
      }
    }
    throw new Error(`timeout waiting for ${type}`);
  }

  async hello(tid?: string): Promise<JsonMessage> {
    this.send({
      type: 'hello',
      protocolVersion: 1,
      replicaId: this.replicaId,
      tid,
      clientSdkVersion: 'integration-0.1.0',
    });
    return this.recvOfType('hello_ack');
  }

  async close(): Promise<void> {
    if (!this.ws) return;
    await new Promise<void>((resolve) => {
      this.ws!.once('close', () => resolve());
      this.ws!.close();
    });
    this.ws = null;
  }
}

export async function withDb<T>(fn: (client: pg.Client) => Promise<T>): Promise<T> {
  const client = new pg.Client({ connectionString: DATABASE_URL });
  await client.connect();
  try {
    return await fn(client);
  } finally {
    await client.end();
  }
}

export async function countAppliedMutations(
  tenantId: string,
  replicaId: string,
  mutationSeq: number,
): Promise<number> {
  return withDb(async (client) => {
    const r = await client.query(
      `SELECT count(*)::int AS c FROM mtds_applied_mutation
       WHERE tenant_id = $1 AND replica_id = $2::uuid AND mutation_seq = $3`,
      [tenantId, replicaId, mutationSeq],
    );
    return r.rows[0].c as number;
  });
}

export async function countChangeLog(
  tenantId: string,
  table: string,
): Promise<number> {
  return withDb(async (client) => {
    const r = await client.query(
      `SELECT count(*)::int AS c FROM mtds_change_log
       WHERE tenant_id = $1 AND table_name = $2`,
      [tenantId, table],
    );
    return r.rows[0].c as number;
  });
}

export async function countCustomers(tenantId: string): Promise<number> {
  return withDb(async (client) => {
    const r = await client.query(
      `SELECT count(*)::int AS c FROM customers
       WHERE tenant_id = $1 AND mtds_deleted_at IS NULL`,
      [tenantId],
    );
    return r.rows[0].c as number;
  });
}
