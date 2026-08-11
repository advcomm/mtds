import 'package:mtds_core/mtds_core.dart';
import 'package:mtds_integration_dart/mtds_integration_dart.dart';
import 'package:test/test.dart';

void main() {
  late MtdsLocalHarness harness;

  setUp(() async {
    harness = MtdsLocalHarness();
    await harness.setUp();
  });

  tearDown(() async {
    await harness.tearDown();
  });

  test('local insert drains as ordered CDC mutations', () async {
    await harness.executor.execute(
      "INSERT INTO customers(id, name) VALUES ('a', 'A')",
    );
    await harness.executor.execute(
      "INSERT INTO customers(id, name) VALUES ('b', 'B')",
    );

    final batch = await harness.store.outbox.drainBatch();
    expect(batch.map((e) => e.mutationSeq.value).toList(), [1, 2]);
    expect(batch.every((e) => e.state == CdcMutationState.pending), isTrue);
  });

  test('soft delete then inbound echo purges row', () async {
    await harness.executor.execute(
      "INSERT INTO customers(id, name) VALUES ('a', 'A')",
    );
    await harness.store.softDelete('customers', {'id': 'a'});

    final pending = await harness.store.outbox.drainBatch(includeSent: false);
    final del = pending.firstWhere((e) => e.operation == CdcOperation.delete);
    await harness.store.outbox.markSent([del.mutationSeq]);
    await harness.store.outbox.markCommitted(
      del.mutationSeq,
      serverVersion: const ServerVersion(5),
    );

    await harness.store.inboundApply().applyChange(
          ChangeMessage(
            table: 'customers',
            operation: MtdsOperation.delete,
            key: const {'id': 'a'},
            serverVersion: const ServerVersion(5),
            originReplicaId: harness.store.replicaId,
            originMutationSeq: del.mutationSeq,
          ),
        );

    final rows = await harness.executor.select(
      "SELECT COUNT(*) AS c FROM customers WHERE id = 'a'",
    );
    expect(rows.first['c'], 0);
  });

  test('discovery cache round-trip', () async {
    final doc = MtdsDiscoveryDocument.parse({
      'version': 1,
      'epoch': 7,
      'refreshAfterSeconds': 60,
      'servers': [
        {'id': 'mtds-a', 'url': 'ws://localhost:8081'},
        {'id': 'mtds-b', 'url': 'ws://localhost:8082'},
      ],
    }, fetchedAt: DateTime.now());

    await harness.store.discoveryCache.save(doc);
    final loaded = await harness.store.discoveryCache.load();
    expect(loaded!.epoch, 7);
    expect(loaded.servers.map((s) => s.id).toList(), ['mtds-a', 'mtds-b']);

    final assignment =
        selectServers(tid: harness.tenantId, servers: loaded.servers);
    expect(assignment.primaryIndex, isNot(assignment.secondaryIndex));
  });

  test('fake JWT exposes tid for binding', () {
    final jwt = MtdsLocalHarness.fakeJwt('tenant-a');
    final claims = JwtPayloadClaims.decodeUnverified(jwt);
    expect(claims.tid, 'tenant-a');
  });
}
