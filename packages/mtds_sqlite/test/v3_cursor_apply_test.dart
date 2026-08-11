import 'package:mtds_core/mtds_core.dart';
import 'package:mtds_sqlite/mtds_sqlite.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:test/test.dart';

void main() {
  late Database db;
  late Sqlite3Executor executor;
  late ReplicaId replicaId;

  setUp(() async {
    db = sqlite3.openInMemory();
    executor = Sqlite3Executor(db);
    final store = MtdsSqliteStore(
      executor,
      config: const MtdsConfig(autoDiscoverTables: true),
    );
    await executor.execute('''
CREATE TABLE customers (
  id TEXT PRIMARY KEY,
  name TEXT NOT NULL
);
CREATE TABLE orders (
  id TEXT PRIMARY KEY,
  customer_id TEXT NOT NULL,
  status TEXT NOT NULL,
  FOREIGN KEY (customer_id) REFERENCES customers(id)
);
''');
    await store.init(tenantId: 'tenant-a');
    replicaId = store.replicaId!;
  });

  tearDown(() {
    db.dispose();
  });

  test('atomic apply persists cursor with multi-table transaction', () async {
    final apply = MtdsV3InboundApply(executor, localReplicaId: replicaId);
    final cursor = MtdsCursor.fromTrustedValue('mtds3.test-cursor-1');

    await apply.applyPullBatch(
      transactions: [
        MtdsPullTransaction(
          txId: '1:1',
          commitSeq: 1,
          commitTs: '100',
          operations: [
            MtdsPullOperation(
              table: 'customers',
              operation: 'upsert',
              primaryKey: {'id': 'c1'},
              row: {'id': 'c1', 'name': 'Alice'},
              mtdsLastModifiedTs: 10,
              origin: const MtdsPullOrigin(),
            ),
            MtdsPullOperation(
              table: 'orders',
              operation: 'upsert',
              primaryKey: {'id': 'o1'},
              row: {'id': 'o1', 'customer_id': 'c1', 'status': 'open'},
              mtdsLastModifiedTs: 11,
              origin: const MtdsPullOrigin(),
            ),
          ],
        ),
      ],
      nextCursor: cursor,
      serverGeneration: 1,
    );

    final customers = await executor.select('SELECT id, name FROM customers');
    final orders = await executor.select('SELECT id, customer_id FROM orders');
    expect(customers, hasLength(1));
    expect(orders, hasLength(1));

    final stored = await MtdsReplicationStateStore(executor).readCursor();
    expect(stored, cursor);
  });

  test('crash mid-batch rolls back rows and cursor (case B)', () async {
    final apply = MtdsV3InboundApply(executor, localReplicaId: replicaId);

    await expectLater(
      () async {
        // Force failure after first op by using SuppressCdc path with bad SQL
        // via applying then throwing before cursor write — simulate by applying
        // a batch where second op references missing FK with FKs enforced.
        await executor.execute('PRAGMA foreign_keys = ON');
        await apply.applyPullBatch(
          transactions: [
            MtdsPullTransaction(
              txId: '1:2',
              commitSeq: 2,
              commitTs: '200',
              operations: [
                MtdsPullOperation(
                  table: 'orders',
                  operation: 'upsert',
                  primaryKey: {'id': 'o-orphan'},
                  row: {
                    'id': 'o-orphan',
                    'customer_id': 'missing',
                    'status': 'open',
                  },
                  mtdsLastModifiedTs: 20,
                  origin: const MtdsPullOrigin(),
                ),
              ],
            ),
          ],
          nextCursor: MtdsCursor.fromTrustedValue('mtds3.should-not-persist'),
        );
      }(),
      throwsA(anything),
    );

    final orders = await executor.select('SELECT * FROM orders');
    expect(orders, isEmpty);
    final cursor = await MtdsReplicationStateStore(executor).readCursor();
    expect(cursor, isNull);
  });

  test('notification coordinator coalesces wakeups', () {
    final c = MtdsNotificationCoordinator();
    expect(c.noteWakeup(), isTrue);
    expect(c.noteWakeup(), isFalse);
    expect(c.noteWakeup(), isFalse);
    expect(c.coalesceCount, 2);
    expect(c.takeWakeup(), isTrue);
    expect(c.takeWakeup(), isFalse);
  });
}
