import 'package:mtds_core/mtds_core.dart';
import 'package:mtds_sqlite/mtds_sqlite.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:test/test.dart';

void main() {
  late Database db;
  late Sqlite3Executor executor;
  late MtdsSqliteStore store;

  setUp(() async {
    db = sqlite3.openInMemory();
    executor = Sqlite3Executor(db);
    store = MtdsSqliteStore(
      executor,
      config: const MtdsConfig(autoDiscoverTables: true),
    );

    await executor.execute('''
CREATE TABLE customers (
  id TEXT PRIMARY KEY,
  name TEXT NOT NULL
)
''');
    await store.init(tenantId: 'tenant-a');
  });

  tearDown(() {
    db.dispose();
  });

  test('schema provision creates system tables', () async {
    final tables = await executor.select(
      "SELECT name FROM sqlite_master WHERE type='table' AND name LIKE 'mtds_%'",
    );
    final names = tables.map((t) => t['name']).toSet();
    expect(
      names,
      containsAll([
        'mtds_replica',
        'mtds_cdc',
        'mtds_table_state',
        'mtds_runtime_state',
        'mtds_discovery_cache',
        'mtds_replication_state',
      ]),
    );

    final cols = await executor.select('PRAGMA table_info(customers)');
    final colNames = cols.map((c) => c['name']).toSet();
    expect(colNames, containsAll(kMtdsMetadataColumns));
  });

  test('suppress_cdc restores after error', () async {
    expect(await store.suppressCdc.currentFlag(), 0);
    await expectLater(
      store.suppressCdc.run((txn) async {
        expect(await store.suppressCdc.currentFlag(), 1);
        throw StateError('boom');
      }),
      throwsA(isA<StateError>()),
    );
    expect(await store.suppressCdc.currentFlag(), 0);
  });

  test('local insert creates pending CDC', () async {
    await executor.execute(
      "INSERT INTO customers(id, name) VALUES ('1', 'Alice')",
    );
    final cdc = await store.outbox.drainBatch(includeSent: false);
    expect(cdc, hasLength(1));
    expect(cdc.first.tableName, 'customers');
    expect(cdc.first.operation, CdcOperation.upsert);
    expect(cdc.first.state, CdcMutationState.pending);
  });

  test('soft delete creates CDC delete and keeps row', () async {
    await executor.execute(
      "INSERT INTO customers(id, name) VALUES ('1', 'Alice')",
    );
    await store.softDelete('customers', {'id': '1'});

    final rows = await executor.select('SELECT * FROM customers WHERE id = ?', [
      '1',
    ]);
    expect(rows, hasLength(1));
    expect(rows.first['mtds_pending_delete'], 1);

    final cdc = await store.outbox.drainBatch(includeSent: false);
    final deletes =
        cdc.where((r) => r.operation == CdcOperation.delete).toList();
    expect(deletes, isNotEmpty);
  });

  test('physical DELETE without suppress is aborted', () async {
    await executor.execute(
      "INSERT INTO customers(id, name) VALUES ('1', 'Alice')",
    );
    expect(
      () => db.execute("DELETE FROM customers WHERE id = '1'"),
      throwsA(anything),
    );
    final rows = await executor.select('SELECT COUNT(*) AS c FROM customers');
    expect(rows.first['c'], 1);
  });

  test('inbound apply ignores stale versions', () async {
    await store.suppressCdc.run((txn) async {
      await txn.execute(
        "INSERT INTO customers(id, name, mtds_lastupdated_ts) VALUES ('1', 'Alice', 50)",
      );
    });

    final apply = store.inboundApply();
    await apply.applyChange(
      ChangeMessage(
        table: 'customers',
        operation: MtdsOperation.upsert,
        key: const {'id': '1'},
        serverVersion: const ServerVersion(40),
        row: const {'id': '1', 'name': 'Stale'},
      ),
    );

    final rows = await executor.select(
      "SELECT name, mtds_lastupdated_ts FROM customers WHERE id = '1'",
    );
    expect(rows.first['name'], 'Alice');
    expect(rows.first['mtds_lastupdated_ts'], 50);
  });

  test('inbound apply updates newer version without CDC', () async {
    await store.suppressCdc.run((txn) async {
      await txn.execute(
        "INSERT INTO customers(id, name, mtds_lastupdated_ts) VALUES ('1', 'Alice', 10)",
      );
    });
    // Clear any accidental CDC (should be none due to suppress).
    await executor.execute('DELETE FROM mtds_cdc');

    await store.inboundApply().applyChange(
          ChangeMessage(
            table: 'customers',
            operation: MtdsOperation.upsert,
            key: const {'id': '1'},
            serverVersion: const ServerVersion(20),
            row: const {'id': '1', 'name': 'Bob'},
            originReplicaId: ReplicaId.fromHex(
              'ffffffffffffffffffffffffffffffff',
            ),
            originMutationSeq: const MutationSeq(1),
          ),
        );

    final rows = await executor.select(
      "SELECT name, mtds_lastupdated_ts FROM customers WHERE id = '1'",
    );
    expect(rows.first['name'], 'Bob');
    expect(rows.first['mtds_lastupdated_ts'], 20);

    final cdc = await executor.select('SELECT COUNT(*) AS c FROM mtds_cdc');
    expect(cdc.first['c'], 0);
  });

  test('own-origin echo marks CDC replicated', () async {
    await executor.execute(
      "INSERT INTO customers(id, name) VALUES ('1', 'Alice')",
    );
    final pending = await store.outbox.drainBatch(includeSent: false);
    expect(pending, hasLength(1));
    final seq = pending.first.mutationSeq;
    await store.outbox.markSent([seq]);
    await store.outbox.markCommitted(seq, serverVersion: const ServerVersion(99));

    await store.inboundApply().applyChange(
          ChangeMessage(
            table: 'customers',
            operation: MtdsOperation.upsert,
            key: const {'id': '1'},
            serverVersion: const ServerVersion(99),
            row: const {'id': '1', 'name': 'Alice'},
            originReplicaId: store.replicaId,
            originMutationSeq: seq,
          ),
        );

    final rows = await executor.select(
      'SELECT state FROM mtds_cdc WHERE mutation_seq = ?',
      [seq.value],
    );
    expect(rows.first['state'], CdcMutationState.replicated.code);
  });

  test('tenant binding mismatch fails hard', () async {
    await expectLater(
      store.provisioner.ensureReplica(tenantId: 'other-tenant'),
      throwsA(isA<TenantBindingError>()),
    );
  });
}
