import 'package:meta/meta.dart';

import '../conflict/conflict_policy.dart';

@immutable
class MtdsTableConfig {
  const MtdsTableConfig({
    required this.name,
    this.replicationKeyColumns,
    this.conflict = const TableConflictConfig(),
    this.enabled = true,
  });

  final String name;

  /// Override primary-key as replication key when needed.
  final List<String>? replicationKeyColumns;
  final TableConflictConfig conflict;
  final bool enabled;
}

@immutable
class MtdsConfig {
  const MtdsConfig({
    this.autoDiscoverTables = true,
    this.tables = const [],
    this.excludedTablePrefixes = const [
      'sqlite_',
      'mtds_',
    ],
    this.excludedTables = const {
      // Drift housekeeping
      'drift',
      '__drizzle_migrations',
      'moor_schema_version', // legacy
    },
    this.discoveryRefresh = const Duration(hours: 24),
    this.mutationBatchSize = 50,
    this.syncBatchLimit = 500,
    this.clientSdkVersion = '0.1.0',
    this.enableCdcCompaction = true,
  });

  final bool autoDiscoverTables;
  final List<MtdsTableConfig> tables;
  final List<String> excludedTablePrefixes;
  final Set<String> excludedTables;
  final Duration discoveryRefresh;
  final int mutationBatchSize;
  final int syncBatchLimit;
  final String clientSdkVersion;
  final bool enableCdcCompaction;

  bool isTableExcluded(String name) {
    if (excludedTables.contains(name)) return true;
    for (final prefix in excludedTablePrefixes) {
      if (name.startsWith(prefix)) return true;
    }
    // Drift internal tables often use this prefix.
    if (name.startsWith('sqlite_')) return true;
    return false;
  }
}

/// Current local metadata schema version written into mtds_replica.
const int kMtdsSdkSchemaVersion = 1;
