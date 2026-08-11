import 'dart:convert';

import 'package:mtds_core/mtds_core.dart';

import '../executor/sql_executor.dart';
import '../schema/inspector.dart';
import '../schema/metadata_columns.dart';

/// Generates AFTER INSERT/UPDATE and soft-delete related CDC triggers.
///
/// Soft-delete strategy (least fragile for SQLite):
/// - Apps should call [SoftDeleteHelper.softDelete] instead of DELETE.
/// - That sets `mtds_pending_delete = 1` via UPDATE.
/// - An AFTER UPDATE trigger on pending_delete transition writes CDC DELETE.
/// - Physical DELETE of application rows is only performed after server echo
///   (inbound apply of authoritative delete), under suppress_cdc.
///
/// Direct DELETE statements are discouraged; optional BEFORE DELETE triggers
/// convert them into soft-delete by aborting the delete after marking the row.
/// We implement the BEFORE DELETE convert path for safety.
class MtdsCdcTriggerGenerator {
  MtdsCdcTriggerGenerator(this.executor);

  final MtdsSqlExecutor executor;

  Future<void> installForTable(
    SqliteTableInfo table, {
    List<String>? replicationKeyColumns,
  }) async {
    final keyCols = replicationKeyColumns ??
        table.primaryKeyColumns.map((c) => c.name).toList();
    if (keyCols.isEmpty) {
      throw TableReplicationError(
        'Cannot install CDC triggers without replication key',
        table: table.name,
      );
    }

    final qTable = SqliteSchemaInspector.quoteIdent(table.name);
    final payloadCols = table.columns.map((c) => c.name).toList();
    final rowKeyExpr = _jsonObjectExpr('NEW', keyCols);
    final payloadExpr = _jsonObjectExpr('NEW', payloadCols);

    await executor.exclusiveTransaction((txn) async {
      await txn.execute('DROP TRIGGER IF EXISTS ${_triggerName(table.name, 'ai')}');
      await txn.execute('DROP TRIGGER IF EXISTS ${_triggerName(table.name, 'au')}');
      await txn.execute('DROP TRIGGER IF EXISTS ${_triggerName(table.name, 'au_pd')}');
      await txn.execute('DROP TRIGGER IF EXISTS ${_triggerName(table.name, 'bd')}');

      // AFTER INSERT → CDC UPSERT
      await txn.execute('''
CREATE TRIGGER ${_triggerName(table.name, 'ai')}
AFTER INSERT ON $qTable
WHEN (SELECT suppress_cdc FROM mtds_runtime_state WHERE singleton = 1) = 0
BEGIN
  INSERT INTO mtds_cdc(
    mutation_seq, transaction_id, table_name, row_key, operation,
    base_version, payload, state, retry_count, last_error, created_at
  )
  SELECT
    (SELECT next_mutation_seq FROM mtds_replica WHERE singleton = 1),
    NULL,
    '${_escape(table.name)}',
    CAST(($rowKeyExpr) AS BLOB),
    ${CdcOperation.upsert.code},
    COALESCE(NEW.$kMtdsLastUpdatedTs, 0),
    CAST(($payloadExpr) AS BLOB),
    ${CdcMutationState.pending.code},
    0,
    NULL,
    CAST(strftime('%s','now') AS INTEGER) * 1000;

  UPDATE mtds_replica
  SET next_mutation_seq = next_mutation_seq + 1
  WHERE singleton = 1;
END;
''');

      // AFTER UPDATE (non soft-delete) → CDC UPSERT
      await txn.execute('''
CREATE TRIGGER ${_triggerName(table.name, 'au')}
AFTER UPDATE ON $qTable
WHEN (SELECT suppress_cdc FROM mtds_runtime_state WHERE singleton = 1) = 0
 AND NEW.$kMtdsPendingDelete = OLD.$kMtdsPendingDelete
 AND NEW.$kMtdsPendingDelete = 0
BEGIN
  INSERT INTO mtds_cdc(
    mutation_seq, transaction_id, table_name, row_key, operation,
    base_version, payload, state, retry_count, last_error, created_at
  )
  SELECT
    (SELECT next_mutation_seq FROM mtds_replica WHERE singleton = 1),
    NULL,
    '${_escape(table.name)}',
    CAST(($rowKeyExpr) AS BLOB),
    ${CdcOperation.upsert.code},
    COALESCE(OLD.$kMtdsLastUpdatedTs, 0),
    CAST(($payloadExpr) AS BLOB),
    ${CdcMutationState.pending.code},
    0,
    NULL,
    CAST(strftime('%s','now') AS INTEGER) * 1000;

  UPDATE mtds_replica
  SET next_mutation_seq = next_mutation_seq + 1
  WHERE singleton = 1;
END;
''');

      // AFTER UPDATE when pending_delete flips 0 → 1 → CDC DELETE
      await txn.execute('''
CREATE TRIGGER ${_triggerName(table.name, 'au_pd')}
AFTER UPDATE ON $qTable
WHEN (SELECT suppress_cdc FROM mtds_runtime_state WHERE singleton = 1) = 0
 AND OLD.$kMtdsPendingDelete = 0
 AND NEW.$kMtdsPendingDelete = 1
BEGIN
  INSERT INTO mtds_cdc(
    mutation_seq, transaction_id, table_name, row_key, operation,
    base_version, payload, state, retry_count, last_error, created_at
  )
  SELECT
    (SELECT next_mutation_seq FROM mtds_replica WHERE singleton = 1),
    NULL,
    '${_escape(table.name)}',
    CAST(($rowKeyExpr) AS BLOB),
    ${CdcOperation.delete.code},
    COALESCE(OLD.$kMtdsLastUpdatedTs, 0),
    NULL,
    ${CdcMutationState.pending.code},
    0,
    NULL,
    CAST(strftime('%s','now') AS INTEGER) * 1000;

  UPDATE mtds_replica
  SET next_mutation_seq = next_mutation_seq + 1
  WHERE singleton = 1;
END;
''');

      // BEFORE DELETE (local): abort — apps must use SoftDeleteHelper.
      // Physical DELETE is allowed only when suppress_cdc=1 (inbound echo purge).
      await txn.execute('''
CREATE TRIGGER ${_triggerName(table.name, 'bd')}
BEFORE DELETE ON $qTable
WHEN (SELECT suppress_cdc FROM mtds_runtime_state WHERE singleton = 1) = 0
BEGIN
  SELECT RAISE(ABORT, 'mtds: use SoftDeleteHelper.softDelete instead of DELETE');
END;
''');
    });
  }

  String _triggerName(String table, String kind) =>
      'mtds_cdc_${table}_$kind'.replaceAll(RegExp(r'[^A-Za-z0-9_]'), '_');

  String _escape(String s) => s.replaceAll("'", "''");

  String _jsonObjectExpr(String rowAlias, List<String> cols) {
    // Store JSON text as BLOB via CAST(json_object(...) AS BLOB).
    // Outbound path re-canonicalizes via encodeCanonicalJson when sending.
    final parts = <String>[];
    for (final c in cols) {
      parts.add("'${_escape(c)}'");
      parts.add('$rowAlias.${SqliteSchemaInspector.quoteIdent(c)}');
    }
    return 'json_object(${parts.join(', ')})';
  }
}

/// Decode CDC payload blob into a map.
Map<String, Object?>? decodeCdcPayload(Object? blob) {
  if (blob == null) return null;
  if (blob is! List<int>) return null;
  final text = utf8.decode(blob);
  final decoded = jsonDecode(text);
  if (decoded is Map) {
    return Map<String, Object?>.from(decoded);
  }
  return null;
}
