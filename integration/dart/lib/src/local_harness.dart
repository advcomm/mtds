import 'dart:convert';

import 'package:mtds_core/mtds_core.dart';
import 'package:mtds_sqlite/mtds_sqlite.dart';
import 'package:sqlite3/sqlite3.dart';

/// Lightweight local harness using sqlite3 (no Flutter / Drift required).
class MtdsLocalHarness {
  MtdsLocalHarness({
    this.tenantId = 'tenant-a',
    this.config = const MtdsConfig(autoDiscoverTables: true),
  });

  final String tenantId;
  final MtdsConfig config;

  late final Database db;
  late final Sqlite3Executor executor;
  late final MtdsSqliteStore store;

  Future<void> setUp({
    String schemaSql = '''
CREATE TABLE customers (
  id TEXT PRIMARY KEY,
  name TEXT NOT NULL
);
''',
  }) async {
    db = sqlite3.openInMemory();
    executor = Sqlite3Executor(db);
    store = MtdsSqliteStore(executor, config: config);
    await executor.execute(schemaSql);
    await store.init(tenantId: tenantId);
  }

  Future<void> tearDown() async {
    db.dispose();
  }

  /// Build an unsigned JWT-like token with a tid claim for client-side binding.
  static String fakeJwt(String tid) {
    final header =
        base64Url.encode(utf8.encode('{"alg":"none"}')).replaceAll('=', '');
    final payload =
        base64Url.encode(utf8.encode('{"tid":"$tid"}')).replaceAll('=', '');
    return '$header.$payload.sig';
  }
}
