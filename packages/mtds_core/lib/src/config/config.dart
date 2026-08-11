import 'package:meta/meta.dart';

import '../conflict/conflict_policy.dart';
import '../protocol/v2/version.dart';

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
    this.maxConcurrentSyncStreams = 4,
    this.maxConcurrentSnapshots = 1,
    this.eventHeartbeatGrace = const Duration(seconds: 90),
    this.preferredTransports = kMtdsDefaultPreferredTransports,
    this.clientSdkVersion = '0.1.0',
    this.enableCdcCompaction = true,
    this.preferV3Replication = true,
  });

  final bool autoDiscoverTables;
  final List<MtdsTableConfig> tables;
  final List<String> excludedTablePrefixes;
  final Set<String> excludedTables;
  final Duration discoveryRefresh;
  final int mutationBatchSize;

  /// Max changes requested per sync pull (V1 name).
  final int syncBatchLimit;

  /// Alias for [syncBatchLimit] used by V2 session config call sites.
  int get syncBatchSize => syncBatchLimit;

  /// Concurrent table sync streams (HTTP/2+/HTTP/3 multiplexing).
  final int maxConcurrentSyncStreams;

  /// Concurrent snapshot streams (defaults to 1 to bound memory).
  final int maxConcurrentSnapshots;

  /// How long after the last `/events` heartbeat before the stream is unhealthy.
  final Duration eventHeartbeatGrace;

  /// Ordered transport preference: HTTP/3 → HTTP/2 → WebSocket V1.
  final List<String> preferredTransports;

  final String clientSdkVersion;
  final bool enableCdcCompaction;

  /// When true and HTTP session transport is used, [MtdsClient.syncNow] uses
  /// [MtdsReplicationEngine] + opaque cursors instead of per-table v2 sync.
  final bool preferV3Replication;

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
