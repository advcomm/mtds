import '../executor/sql_executor.dart';
import 'inspector.dart';

const kMtdsLastUpdatedTs = 'mtds_lastupdated_ts';
const kMtdsDeletedAt = 'mtds_deleted_at';
const kMtdsPendingDelete = 'mtds_pending_delete';

const kMtdsMetadataColumns = [
  kMtdsLastUpdatedTs,
  kMtdsDeletedAt,
  kMtdsPendingDelete,
];

/// Ensures MTDS metadata columns exist on application tables.
class MtdsMetadataColumnEnsuring {
  MtdsMetadataColumnEnsuring(this.executor);

  final MtdsSqlExecutor executor;

  Future<void> ensureForTable(String table) async {
    final inspector = SqliteSchemaInspector(executor);
    final info = await inspector.tableInfo(table);
    if (info == null) {
      throw StateError('Table not found: $table');
    }

    await executor.exclusiveTransaction((txn) async {
      if (!info.hasColumn(kMtdsLastUpdatedTs)) {
        await txn.execute(
          'ALTER TABLE ${SqliteSchemaInspector.quoteIdent(table)} '
          'ADD COLUMN $kMtdsLastUpdatedTs INTEGER NOT NULL DEFAULT 0',
        );
      }
      if (!info.hasColumn(kMtdsDeletedAt)) {
        await txn.execute(
          'ALTER TABLE ${SqliteSchemaInspector.quoteIdent(table)} '
          'ADD COLUMN $kMtdsDeletedAt INTEGER NULL',
        );
      }
      if (!info.hasColumn(kMtdsPendingDelete)) {
        await txn.execute(
          'ALTER TABLE ${SqliteSchemaInspector.quoteIdent(table)} '
          'ADD COLUMN $kMtdsPendingDelete INTEGER NOT NULL DEFAULT 0',
        );
      }
    });
  }

  Future<void> ensureForTables(Iterable<String> tables) async {
    for (final t in tables) {
      await ensureForTable(t);
    }
  }
}
