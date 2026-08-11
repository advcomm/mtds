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
} from '../src/test_client.js';

const PORT_A = Number(process.env.MTDS_TEST_PORT_A ?? 18081);
const PORT_B = Number(process.env.MTDS_TEST_PORT_B ?? 18082);

async function drainSync(
  client: TestClient,
  table: string,
  cursor: number,
): Promise<{ cursor: number; changes: Array<Record<string, unknown>> }> {
  client.send({ type: 'sync_request', table, cursor });
  const changes: Array<Record<string, unknown>> = [];
  let nextCursor = cursor;
  for (;;) {
    const msg = await client.recv(15_000);
    if (msg.type === 'change_batch') {
      const batch = msg.changes as Array<Record<string, unknown>>;
      changes.push(...batch);
    } else if (msg.type === 'sync_complete') {
      nextCursor = msg.cursor as number;
      break;
    } else if (msg.type === 'table_advanced' || msg.type === 'pong') {
      continue;
    } else if (msg.type === 'error') {
      throw new Error(`sync error: ${JSON.stringify(msg)}`);
    }
  }
  return { cursor: nextCursor, changes };
}

describe('MTDS acceptance', () => {
  let serverA: ManagedServer;
  let serverB: ManagedServer;

  beforeAll(async () => {
    await ensureMigrated();
    serverA = await startServer({ id: 'mtds-a', port: PORT_A });
    serverB = await startServer({ id: 'mtds-b', port: PORT_B });
  }, 60_000);

  afterAll(async () => {
    await serverA?.stop();
    await serverB?.stop();
  });

  it(
    'converges two replicas, survives lost ACK and secondary failover path',
    async () => {
      const tid = `accept-${randomUUID()}`;
      const token = await signToken(tid);
      const replicaA = randomUUID();
      const replicaB = randomUUID();
      const customerId = randomUUID();

      const clientA = new TestClient(serverA.url, replicaA);
      const clientB = new TestClient(serverB.url, replicaB);
      await clientA.connect(token);
      await clientB.connect(token);
      await clientA.hello(tid);
      await clientB.hello(tid);

      // Insert on A.
      clientA.send({
        type: 'mutation',
        replicaId: replicaA,
        mutationSeq: 1,
        table: 'customers',
        operation: 'upsert',
        key: { id: customerId },
        baseVersion: 0,
        payload: {
          id: customerId,
          name: 'Alice',
          email: `alice-${customerId}@example.com`,
        },
      });
      const ack1 = await clientA.recvOfType('mutation_ack');
      expect(ack1.status).toBe('committed');
      const v1 = ack1.serverVersion as number;

      // B pulls.
      const syncB1 = await drainSync(clientB, 'customers', 0);
      expect(syncB1.changes.some((c) => (c.key as { id: string }).id === customerId)).toBe(
        true,
      );

      // Own-origin echo pull on A.
      await drainSync(clientA, 'customers', 0);

      // Lost ACK: resubmit mutation 1 — identical durable result.
      clientA.send({
        type: 'mutation',
        replicaId: replicaA,
        mutationSeq: 1,
        table: 'customers',
        operation: 'upsert',
        key: { id: customerId },
        baseVersion: 0,
        payload: {
          id: customerId,
          name: 'Alice',
          email: `alice-${customerId}@example.com`,
        },
      });
      const ackDup = await clientA.recvOfType('mutation_ack');
      expect(['duplicate', 'committed']).toContain(ackDup.status);
      expect(ackDup.serverVersion).toBe(v1);
      expect(await countAppliedMutations(tid, replicaA, 1)).toBe(1);
      expect(await countChangeLog(tid, 'customers')).toBe(1);

      // Failover path: submit next mutation through secondary server B.
      const clientAOnB = new TestClient(serverB.url, replicaA);
      await clientAOnB.connect(token);
      await clientAOnB.hello(tid);
      clientAOnB.send({
        type: 'mutation',
        replicaId: replicaA,
        mutationSeq: 2,
        table: 'customers',
        operation: 'upsert',
        key: { id: customerId },
        baseVersion: v1,
        payload: {
          id: customerId,
          name: 'Alice Updated',
          email: `alice-${customerId}@example.com`,
        },
      });
      const ack2 = await clientAOnB.recvOfType('mutation_ack');
      expect(ack2.status).toBe('committed');
      const v2 = ack2.serverVersion as number;
      expect(v2).toBeGreaterThan(v1);

      // Concurrent duplicate through original primary — same ACK.
      clientA.send({
        type: 'mutation',
        replicaId: replicaA,
        mutationSeq: 2,
        table: 'customers',
        operation: 'upsert',
        key: { id: customerId },
        baseVersion: v1,
        payload: {
          id: customerId,
          name: 'Alice Updated',
          email: `alice-${customerId}@example.com`,
        },
      });
      const ack2Dup = await clientA.recvOfType('mutation_ack');
      expect(ack2Dup.serverVersion).toBe(v2);
      expect(await countAppliedMutations(tid, replicaA, 2)).toBe(1);

      // B converges on update.
      const syncB2 = await drainSync(clientB, 'customers', 0);
      const upserts = syncB2.changes.filter(
        (c) =>
          (c.key as { id: string }).id === customerId &&
          c.operation === 'upsert',
      );
      const latest = upserts.reduce<(typeof upserts)[number] | undefined>((best, cur) => {
        if (!best) return cur;
        return (cur.serverVersion as number) > (best.serverVersion as number)
          ? cur
          : best;
      }, undefined);
      expect((latest?.row as { name?: string } | undefined)?.name).toBe(
        'Alice Updated',
      );

      // Remove-wins delete.
      clientA.send({
        type: 'mutation',
        replicaId: replicaA,
        mutationSeq: 3,
        table: 'customers',
        operation: 'delete',
        key: { id: customerId },
        baseVersion: v2,
      });
      const ackDel = await clientA.recvOfType('mutation_ack');
      expect(ackDel.status).toBe('committed');
      expect(await countCustomers(tid)).toBe(0);

      const syncB3 = await drainSync(clientB, 'customers', 0);
      expect(
        syncB3.changes.some(
          (c) =>
            (c.key as { id: string }).id === customerId &&
            c.operation === 'delete',
        ),
      ).toBe(true);

      await clientA.close();
      await clientAOnB.close();
      await clientB.close();
    },
    60_000,
  );
});
