import 'package:collection/collection.dart';
import 'package:mtds_core/mtds_core.dart';

import 'apply/inbound_apply.dart';
import 'apply/suppress_cdc.dart';
import 'cdc/compaction.dart';
import 'cdc/outbox.dart';
import 'cdc/trigger_generator.dart';
import 'discovery_cache.dart';
import 'executor/sql_executor.dart';
import 'fingerprint.dart';
import 'replica.dart';
import 'schema/inspector.dart';
import 'schema/metadata_columns.dart';
import 'schema/provisioner.dart';
import 'schema/table_discovery.dart';
import 'soft_delete.dart';

/// High-level local store façade over a single [MtdsSqlExecutor] writer.
class MtdsSqliteStore {
  MtdsSqliteStore(
    this.executor, {
    this.config = const MtdsConfig(),
  });

  final MtdsSqlExecutor executor;
  final MtdsConfig config;

  late final MtdsSchemaProvisioner provisioner =
      MtdsSchemaProvisioner(executor);
  late final SqliteSchemaInspector inspector =
      SqliteSchemaInspector(executor);
  late final MtdsTableDiscovery discovery =
      MtdsTableDiscovery(executor, config: config);
  late final MtdsMetadataColumnEnsuring metadata =
      MtdsMetadataColumnEnsuring(executor);
  late final MtdsCdcTriggerGenerator triggers =
      MtdsCdcTriggerGenerator(executor);
  late final SoftDeleteHelper softDeleteHelper = SoftDeleteHelper(executor);
  late final CdcOutbox outbox = CdcOutbox(executor);
  late final CdcCompactor compactor = CdcCompactor(executor);
  late final SuppressCdc suppressCdc = SuppressCdc(executor);
  late final TableCursorStore cursors = TableCursorStore(executor);
  late final DiscoveryCacheStore discoveryCache =
      DiscoveryCacheStore(executor);
  late final ReplicaStore replicaStore = ReplicaStore(executor);

  ReplicaId? _replicaId;

  ReplicaId get replicaId {
    final id = _replicaId;
    if (id == null) {
      throw StateError('MtdsSqliteStore.init has not completed');
    }
    return id;
  }

  Future<ReplicaId> init({required String tenantId}) async {
    await provisioner.provision();
    final id = await provisioner.ensureReplica(tenantId: tenantId);
    _replicaId = id;

    final tables = await discovery.discover();
    for (final table in tables) {
      await metadata.ensureForTable(table.name);
      // Re-read after ALTER TABLE.
      final refreshed = await inspector.tableInfo(table.name);
      if (refreshed == null) continue;
      final override = config.tables
          .where((t) => t.name == table.name)
          .map((t) => t.replicationKeyColumns)
          .firstOrNull;
      await triggers.installForTable(
        refreshed,
        replicationKeyColumns: override,
      );
      final hash = fingerprintTable(
        refreshed,
        replicationKeyColumns: override,
        policy: config.tables
                .where((t) => t.name == table.name)
                .map((t) => t.conflict.policy)
                .firstOrNull ??
            const LastWriterWinsPolicy(),
      );
      await cursors.upsertTableState(tableName: table.name, schemaHash: hash);
    }
    return id;
  }

  InboundApply inboundApply() =>
      InboundApply(executor, localReplicaId: replicaId);

  Future<void> softDelete(String table, Map<String, Object?> key) =>
      softDeleteHelper.softDelete(table, key);
}
