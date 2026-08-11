import 'dart:convert';

import 'package:mtds_core/mtds_core.dart';

import 'executor/sql_executor.dart';

/// Persist/load discovery documents (never stores JWT).
class DiscoveryCacheStore {
  DiscoveryCacheStore(this.executor);

  final MtdsSqlExecutor executor;

  Future<void> save(MtdsDiscoveryDocument doc) async {
    final fetchedAt =
        (doc.fetchedAt ?? DateTime.now()).millisecondsSinceEpoch;
    await executor.execute(
      '''
INSERT INTO mtds_discovery_cache(singleton, document_json, fetched_at, epoch)
VALUES (1, ?, ?, ?)
ON CONFLICT(singleton) DO UPDATE SET
  document_json = excluded.document_json,
  fetched_at = excluded.fetched_at,
  epoch = excluded.epoch
''',
      [jsonEncode(doc.toJson()), fetchedAt, doc.epoch],
    );
  }

  Future<MtdsDiscoveryDocument?> load() async {
    final rows = await executor.select(
      'SELECT document_json, fetched_at FROM mtds_discovery_cache WHERE singleton = 1',
    );
    if (rows.isEmpty) return null;
    final raw = jsonDecode(rows.first['document_json'] as String);
    final fetchedAt = DateTime.fromMillisecondsSinceEpoch(
      (rows.first['fetched_at'] as num).toInt(),
    );
    return MtdsDiscoveryDocument.parse(raw, fetchedAt: fetchedAt);
  }
}
