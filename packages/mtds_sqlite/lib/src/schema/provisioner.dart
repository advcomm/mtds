import 'dart:math';
import 'dart:typed_data';

import 'package:mtds_core/mtds_core.dart';

import '../executor/sql_executor.dart';

/// Provisions MTDS system tables on the supplied writer.
class MtdsSchemaProvisioner {
  MtdsSchemaProvisioner(this.executor);

  final MtdsSqlExecutor executor;

  Future<void> provision() async {
    await executor.exclusiveTransaction((txn) async {
      await txn.execute('''
CREATE TABLE IF NOT EXISTS mtds_replica (
  singleton INTEGER PRIMARY KEY CHECK (singleton = 1),
  replica_id BLOB NOT NULL CHECK (length(replica_id) = 16),
  tenant_id TEXT NOT NULL,
  next_mutation_seq INTEGER NOT NULL DEFAULT 1,
  last_committed_mutation_seq INTEGER NOT NULL DEFAULT 0,
  last_echoed_mutation_seq INTEGER NOT NULL DEFAULT 0,
  sdk_schema_version INTEGER NOT NULL,
  created_at INTEGER NOT NULL,
  device_epoch INTEGER NOT NULL DEFAULT 1,
  hlc_physical_ns TEXT NOT NULL DEFAULT '0',
  hlc_logical INTEGER NOT NULL DEFAULT 0
)
''');

      // Migrate older replica tables that predate durable HLC / device epoch.
      await _ensureColumn(txn, 'mtds_replica', 'device_epoch',
          'INTEGER NOT NULL DEFAULT 1');
      await _ensureColumn(txn, 'mtds_replica', 'hlc_physical_ns',
          "TEXT NOT NULL DEFAULT '0'");
      await _ensureColumn(
          txn, 'mtds_replica', 'hlc_logical', 'INTEGER NOT NULL DEFAULT 0');

      await txn.execute('''
CREATE TABLE IF NOT EXISTS mtds_cdc (
  mutation_seq INTEGER PRIMARY KEY,
  transaction_id INTEGER NULL,
  table_name TEXT NOT NULL,
  row_key BLOB NOT NULL,
  operation INTEGER NOT NULL,
  base_version INTEGER NOT NULL,
  payload BLOB NULL,
  state INTEGER NOT NULL,
  retry_count INTEGER NOT NULL DEFAULT 0,
  last_error TEXT NULL,
  created_at INTEGER NOT NULL,
  hlc_physical_ns TEXT,
  hlc_logical INTEGER,
  causal_context_json TEXT,
  field_changes_json TEXT,
  device_epoch INTEGER
)
''');

      await _ensureColumn(txn, 'mtds_cdc', 'hlc_physical_ns', 'TEXT');
      await _ensureColumn(txn, 'mtds_cdc', 'hlc_logical', 'INTEGER');
      await _ensureColumn(txn, 'mtds_cdc', 'causal_context_json', 'TEXT');
      await _ensureColumn(txn, 'mtds_cdc', 'field_changes_json', 'TEXT');
      await _ensureColumn(txn, 'mtds_cdc', 'device_epoch', 'INTEGER');

      await txn.execute('''
CREATE INDEX IF NOT EXISTS mtds_cdc_state_seq
ON mtds_cdc(state, mutation_seq)
''');

      await txn.execute('''
CREATE TABLE IF NOT EXISTS mtds_table_state (
  table_name TEXT PRIMARY KEY,
  schema_hash TEXT NOT NULL,
  server_cursor INTEGER NOT NULL DEFAULT 0,
  highest_notified_version INTEGER NOT NULL DEFAULT 0,
  snapshot_state INTEGER NOT NULL DEFAULT 0,
  last_sync_at INTEGER NULL
)
''');

      await txn.execute('''
CREATE TABLE IF NOT EXISTS mtds_runtime_state (
  singleton INTEGER PRIMARY KEY CHECK (singleton = 1),
  suppress_cdc INTEGER NOT NULL DEFAULT 0
)
''');

      await txn.execute('''
INSERT OR IGNORE INTO mtds_runtime_state(singleton, suppress_cdc)
VALUES (1, 0)
''');

      await txn.execute('''
CREATE TABLE IF NOT EXISTS mtds_discovery_cache (
  singleton INTEGER PRIMARY KEY CHECK (singleton = 1),
  document_json TEXT NOT NULL,
  fetched_at INTEGER NOT NULL,
  epoch INTEGER NOT NULL
)
''');

      await txn.execute('''
CREATE TABLE IF NOT EXISTS mtds_replication_state (
  subscription_id TEXT PRIMARY KEY,
  cursor TEXT,
  server_generation INTEGER,
  updated_at INTEGER NOT NULL
)
''');

      // Ensure suppress_cdc is never left sticky from a prior crash mid-txn.
      await txn.execute(
        'UPDATE mtds_runtime_state SET suppress_cdc = 0 WHERE singleton = 1',
      );
    });
  }

  Future<void> _ensureColumn(
    MtdsSqlTxn txn,
    String table,
    String column,
    String typeSql,
  ) async {
    final info = await txn.select('PRAGMA table_info($table)');
    final exists = info.any((r) => r['name'] == column);
    if (!exists) {
      await txn.execute('ALTER TABLE $table ADD COLUMN $column $typeSql');
    }
  }

  /// Bind or verify replica identity for [tenantId].
  Future<ReplicaId> ensureReplica({
    required String tenantId,
    ReplicaId? preferredReplicaId,
  }) async {
    return executor.exclusiveTransaction((txn) async {
      final rows = await txn.select(
        'SELECT replica_id, tenant_id FROM mtds_replica WHERE singleton = 1',
      );
      if (rows.isEmpty) {
        final id = preferredReplicaId ?? _randomReplicaId();
        final now = DateTime.now().millisecondsSinceEpoch;
        await txn.execute(
          '''
INSERT INTO mtds_replica(
  singleton, replica_id, tenant_id, next_mutation_seq,
  last_committed_mutation_seq, last_echoed_mutation_seq,
  sdk_schema_version, created_at
) VALUES (1, ?, ?, 1, 0, 0, ?, ?)
''',
          [id.bytes, tenantId, kMtdsSdkSchemaVersion, now],
        );
        return id;
      }

      final boundTid = rows.first['tenant_id'] as String;
      if (boundTid != tenantId) {
        throw TenantBindingError(
          'SQLite replica bound to tenant "$boundTid" but token tid is "$tenantId"',
          boundTenantId: boundTid,
          tokenTenantId: tenantId,
        );
      }
      final bytes = rows.first['replica_id'];
      if (bytes is! List<int>) {
        throw const ReplicationInvariantError('replica_id must be a blob');
      }
      return ReplicaId(Uint8List.fromList(bytes));
    });
  }
}

ReplicaId _randomReplicaId() {
  final rnd = Random.secure();
  final bytes = Uint8List(16);
  for (var i = 0; i < 16; i++) {
    bytes[i] = rnd.nextInt(256);
  }
  bytes[6] = (bytes[6] & 0x0f) | 0x40;
  bytes[8] = (bytes[8] & 0x3f) | 0x80;
  return ReplicaId(bytes);
}
