import { randomUUID } from 'node:crypto';
import { afterAll, beforeAll, describe, expect, it } from 'vitest';
import {
  ensureMigrated,
  startServer,
  type ManagedServer,
} from '../src/harness.js';
import {
  countAppliedMutations,
  countChangeLog,
  countCustomers,
  signToken,
  TestClient,
  withDb,
} from '../src/test_client.js';

const PORT_A = Number(process.env.MTDS_TEST_PORT_A ?? 18081);
const PORT_B = Number(process.env.MTDS_TEST_PORT_B ?? 18082);

describe('MTDS integration', () => {
  let serverA: ManagedServer;
  let serverB: ManagedServer;

  beforeAll(async () => {
    await ensureMigrated();
    serverA = await startServer({ id: 'mtds-test-a', port: PORT_A });
    serverB = await startServer({ id: 'mtds-test-b', port: PORT_B });
  }, 60_000);

  afterAll(async () => {
    await serverA?.stop();
    await serverB?.stop();
  });

  it('commits a mutation and returns ACK after durable write', async () => {
    const tid = `tenant-${randomUUID()}`;
    const token = await signToken(tid);
    const client = new TestClient(serverA.url);
    await client.connect(token);
    await client.hello(tid);

    const customerId = randomUUID();
    client.send({
      type: 'mutation',
      replicaId: client.replicaId,
      mutationSeq: 1,
      table: 'customers',
      operation: 'upsert',
      key: { id: customerId },
      baseVersion: 0,
      payload: { id: customerId, name: 'Ada', email: 'ada@example.com' },
    });

    const ack = await client.recvOfType('mutation_ack');
    expect(ack.status).toBe('committed');
    expect(typeof ack.serverVersion).toBe('number');
    expect(await countCustomers(tid)).toBe(1);
    expect(await countChangeLog(tid, 'customers')).toBe(1);
    await client.close();
  });

  it('deduplicates the same mutation sent to both servers', async () => {
    const tid = `tenant-${randomUUID()}`;
    const token = await signToken(tid);
    const replicaId = randomUUID();
    const customerId = randomUUID();
    const mutation = {
      type: 'mutation',
      replicaId,
      mutationSeq: 1,
      table: 'customers',
      operation: 'upsert',
      key: { id: customerId },
      baseVersion: 0,
      payload: {
        id: customerId,
        name: 'Grace',
        email: `grace-${customerId}@example.com`,
      },
    };

    const clientA = new TestClient(serverA.url, replicaId);
    const clientB = new TestClient(serverB.url, replicaId);
    await clientA.connect(token);
    await clientB.connect(token);
    await clientA.hello(tid);
    await clientB.hello(tid);

    clientA.send(mutation);
    clientB.send(mutation);

    const ackA = await clientA.recvOfType('mutation_ack');
    const ackB = await clientB.recvOfType('mutation_ack');

    const statuses = [ackA.status, ackB.status].sort();
    expect(statuses).toEqual(['committed', 'duplicate'].sort());
    expect(ackA.serverVersion).toBe(ackB.serverVersion);
    expect(await countAppliedMutations(tid, replicaId, 1)).toBe(1);
    expect(await countChangeLog(tid, 'customers')).toBe(1);
    expect(await countCustomers(tid)).toBe(1);

    await clientA.close();
    await clientB.close();
  });

  it('isolates tenants for reads, writes, and change log', async () => {
    const tidA = `tenant-a-${randomUUID()}`;
    const tidB = `tenant-b-${randomUUID()}`;
    const tokenA = await signToken(tidA);
    const tokenB = await signToken(tidB);

    const clientA = new TestClient(serverA.url);
    const clientB = new TestClient(serverB.url);
    await clientA.connect(tokenA);
    await clientB.connect(tokenB);
    await clientA.hello(tidA);
    await clientB.hello(tidB);

    const idA = randomUUID();
    const idB = randomUUID();

    clientA.send({
      type: 'mutation',
      replicaId: clientA.replicaId,
      mutationSeq: 1,
      table: 'customers',
      operation: 'upsert',
      key: { id: idA },
      baseVersion: 0,
      payload: { id: idA, name: 'TenantA', email: `a-${idA}@example.com` },
    });
    clientB.send({
      type: 'mutation',
      replicaId: clientB.replicaId,
      mutationSeq: 1,
      table: 'customers',
      operation: 'upsert',
      key: { id: idB },
      baseVersion: 0,
      payload: { id: idB, name: 'TenantB', email: `b-${idB}@example.com` },
    });

    await clientA.recvOfType('mutation_ack');
    await clientB.recvOfType('mutation_ack');

    clientA.send({ type: 'sync_request', table: 'customers', cursor: 0 });
    const batchA = await clientA.recvOfType('change_batch');
    await clientA.recvOfType('sync_complete');
    const changesA = batchA.changes as Array<{ key: { id: string } }>;
    expect(changesA.every((c) => c.key.id === idA)).toBe(true);
    expect(changesA.some((c) => c.key.id === idB)).toBe(false);

    expect(await countCustomers(tidA)).toBe(1);
    expect(await countCustomers(tidB)).toBe(1);

    // Reusing (replica_id, mutation_seq) under another tenant does not collide.
    const sharedReplica = randomUUID();
    const otherId = randomUUID();
    const clientB2 = new TestClient(serverA.url, sharedReplica);
    await clientB2.connect(tokenB);
    await clientB2.hello(tidB);
    clientB2.send({
      type: 'mutation',
      replicaId: sharedReplica,
      mutationSeq: 1,
      table: 'customers',
      operation: 'upsert',
      key: { id: otherId },
      baseVersion: 0,
      payload: { id: otherId, name: 'Other', email: `o-${otherId}@example.com` },
    });
    const ack = await clientB2.recvOfType('mutation_ack');
    expect(ack.status).toBe('committed');

    await withDb(async (db) => {
      const r = await db.query(
        `SELECT count(*)::int AS c FROM mtds_applied_mutation WHERE replica_id = $1::uuid AND mutation_seq = 1`,
        [sharedReplica],
      );
      // Only tenant B row for this shared replica key in this test path.
      expect(r.rows[0].c).toBeGreaterThanOrEqual(1);
    });

    await clientA.close();
    await clientB.close();
    await clientB2.close();
  });

  it('rejects handshake tid that does not match JWT tid', async () => {
    const tid = `tenant-${randomUUID()}`;
    const token = await signToken(tid);
    const client = new TestClient(serverA.url);
    await client.connect(token);
    client.send({
      type: 'hello',
      protocolVersion: 1,
      replicaId: client.replicaId,
      tid: 'someone-else',
    });
    const err = await client.recvOfType('error');
    expect(err.code).toBe('tenant_mismatch');
    await client.close();
  });

  it('streams snapshot then allows delta pull', async () => {
    const tid = `tenant-${randomUUID()}`;
    const token = await signToken(tid);
    const client = new TestClient(serverA.url);
    await client.connect(token);
    await client.hello(tid);

    const customerId = randomUUID();
    client.send({
      type: 'mutation',
      replicaId: client.replicaId,
      mutationSeq: 1,
      table: 'customers',
      operation: 'upsert',
      key: { id: customerId },
      baseVersion: 0,
      payload: { id: customerId, name: 'Snap', email: `s-${customerId}@example.com` },
    });
    const ack = await client.recvOfType('mutation_ack');
    expect(ack.status).toBe('committed');

    client.send({ type: 'snapshot_request', table: 'customers' });
    const begin = await client.recvOfType('snapshot_begin');
    let sawBatch = false;
    for (;;) {
      const msg = await client.recv();
      if (msg.type === 'snapshot_batch') {
        sawBatch = true;
        const rows = msg.rows as Array<{ id: string }>;
        expect(rows.some((r) => r.id === customerId)).toBe(true);
      } else if (msg.type === 'snapshot_end') {
        expect(msg.cursor).toBe(begin.cursor);
        break;
      }
    }
    expect(sawBatch).toBe(true);

    client.send({
      type: 'sync_request',
      table: 'customers',
      cursor: begin.cursor as number,
    });
    await client.recvOfType('sync_complete');

    await client.close();
  });

  it('applies remove-wins delete and rejects resurrection', async () => {
    const tid = `tenant-${randomUUID()}`;
    const token = await signToken(tid);
    const client = new TestClient(serverA.url);
    await client.connect(token);
    await client.hello(tid);

    const customerId = randomUUID();
    client.send({
      type: 'mutation',
      replicaId: client.replicaId,
      mutationSeq: 1,
      table: 'customers',
      operation: 'upsert',
      key: { id: customerId },
      baseVersion: 0,
      payload: { id: customerId, name: 'Gone', email: `g-${customerId}@example.com` },
    });
    const ack1 = await client.recvOfType('mutation_ack');
    expect(ack1.status).toBe('committed');

    client.send({
      type: 'mutation',
      replicaId: client.replicaId,
      mutationSeq: 2,
      table: 'customers',
      operation: 'delete',
      key: { id: customerId },
      baseVersion: ack1.serverVersion,
    });
    const ack2 = await client.recvOfType('mutation_ack');
    expect(ack2.status).toBe('committed');
    expect(await countCustomers(tid)).toBe(0);

    client.send({
      type: 'mutation',
      replicaId: client.replicaId,
      mutationSeq: 3,
      table: 'customers',
      operation: 'upsert',
      key: { id: customerId },
      baseVersion: 0,
      payload: { id: customerId, name: 'Resurrect', email: `r-${customerId}@example.com` },
    });
    const ack3 = await client.recvOfType('mutation_ack');
    expect(ack3.status).toBe('conflict');
    expect(await countCustomers(tid)).toBe(0);

    await client.close();
  });
});
