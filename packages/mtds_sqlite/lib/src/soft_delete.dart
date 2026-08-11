import 'executor/sql_executor.dart';
import 'schema/inspector.dart';
import 'schema/metadata_columns.dart';

/// Application-level soft delete helper (preferred path).
///
/// Soft-delete strategy documentation:
/// Prefer calling this helper rather than issuing DELETE SQL. It marks the row
/// with `mtds_pending_delete = 1`, which fires the AFTER UPDATE CDC DELETE
/// trigger. Physical purge happens only after authoritative server echo.
class SoftDeleteHelper {
  SoftDeleteHelper(this.executor);

  final MtdsSqlExecutor executor;

  Future<void> softDelete(
    String table,
    Map<String, Object?> key,
  ) async {
    if (key.isEmpty) {
      throw ArgumentError('softDelete key must not be empty');
    }

    final where = <String>[];
    final params = <Object?>[];
    for (final entry in key.entries) {
      where.add('${SqliteSchemaInspector.quoteIdent(entry.key)} = ?');
      params.add(entry.value);
    }

    await executor.exclusiveTransaction((txn) async {
      await txn.execute(
        '''
UPDATE ${SqliteSchemaInspector.quoteIdent(table)}
SET $kMtdsPendingDelete = 1
WHERE ${where.join(' AND ')}
  AND $kMtdsPendingDelete = 0
''',
        params,
      );
    });
  }
}
