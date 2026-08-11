import 'package:collection/collection.dart';
import 'package:mtds_core/mtds_core.dart';

import '../executor/sql_executor.dart';
import 'inspector.dart';

/// Discovers application tables eligible for replication.
class MtdsTableDiscovery {
  MtdsTableDiscovery(this.executor, {this.config = const MtdsConfig()});

  final MtdsSqlExecutor executor;
  final MtdsConfig config;

  static const _driftHousekeeping = {
    'drift',
    '__drizzle_migrations',
    'moor_schema_version',
  };

  Future<List<SqliteTableInfo>> discover() async {
    final inspector = SqliteSchemaInspector(executor);
    final names = await inspector.listUserTables();
    final explicit = {
      for (final t in config.tables.where((t) => t.enabled)) t.name,
    };

    final result = <SqliteTableInfo>[];
    for (final name in names) {
      if (_shouldExclude(name)) continue;
      if (!config.autoDiscoverTables && !explicit.contains(name)) continue;
      if (config.autoDiscoverTables &&
          config.tables.isNotEmpty &&
          explicit.isNotEmpty &&
          !explicit.contains(name) &&
          config.tables.any((t) => !t.enabled && t.name == name)) {
        continue;
      }

      final info = await inspector.tableInfo(name);
      if (info == null || info.isView) continue;
      if (info.primaryKeyColumns.isEmpty) {
        final override = config.tables
            .where((t) => t.name == name)
            .map((t) => t.replicationKeyColumns)
            .firstOrNull;
        if (override == null || override.isEmpty) {
          // Skip tables without a stable replication key.
          continue;
        }
      }
      result.add(info);
    }

    // Also include explicitly configured tables even if autoDiscover is on.
    if (!config.autoDiscoverTables) {
      for (final name in explicit) {
        if (result.any((t) => t.name == name)) continue;
        final info = await inspector.tableInfo(name);
        if (info == null) {
          throw TableReplicationError(
            'Configured table not found',
            table: name,
          );
        }
        result.add(info);
      }
    }

    return result;
  }

  bool _shouldExclude(String name) {
    if (config.isTableExcluded(name)) return true;
    if (_driftHousekeeping.contains(name)) return true;
    if (name.startsWith('sqlite_')) return true;
    if (name.startsWith('mtds_')) return true;
    // FTS shadow tables
    if (name.endsWith('_content') ||
        name.endsWith('_segments') ||
        name.endsWith('_segdir') ||
        name.endsWith('_docsize') ||
        name.endsWith('_stat')) {
      // Only exclude when paired with FTS — conservative: leave if has PK.
    }
    return false;
  }
}
