import 'dart:convert';
import 'dart:typed_data';

import 'package:mtds_core/mtds_core.dart';

import '../executor/sql_executor.dart';
import '../schema/inspector.dart';
import '../schema/metadata_columns.dart';
import 'suppress_cdc.dart';

/// Applies inbound change messages with version checks and own-origin handling.
///
/// Invariants:
/// - Ignore if incoming.serverVersion <= local.mtds_lastupdated_ts
/// - Remove-wins: delete at version V hides older upserts
/// - Own-origin echo applies under suppress_cdc and marks CDC replicated
/// - Cursor advances only in the same transaction as applied rows
class InboundApply {
  InboundApply(this.executor, {required this.localReplicaId});

  final MtdsSqlExecutor executor;
  final ReplicaId localReplicaId;

  Future<void> applyChanges({
    required String table,
    required List<ChangeMessage> changes,
    ServerVersion? advanceCursorTo,
  }) async {
    final suppress = SuppressCdc(executor);
    await suppress.run((txn) async {
      await txn.execute('PRAGMA defer_foreign_keys = ON');
      for (final change in changes) {
        await _applyOne(txn, change);
      }
      if (advanceCursorTo != null) {
        await txn.execute(
          '''
UPDATE mtds_table_state
SET server_cursor = MAX(server_cursor, ?),
    last_sync_at = ?
WHERE table_name = ?
''',
          [
            advanceCursorTo.value,
            DateTime.now().millisecondsSinceEpoch,
            table,
          ],
        );
      }
    });
  }

  Future<void> applyChange(ChangeMessage change) {
    return applyChanges(table: change.table, changes: [change]);
  }

  /// Apply a single change inside an already-open exclusive/suppress_cdc txn.
  /// Used by v3 multi-table batch apply so cursor+rows share one COMMIT.
  Future<void> applyOneInTxn(MtdsSqlTxn txn, ChangeMessage change) {
    return _applyOne(txn, change);
  }

  Future<void> _applyOne(MtdsSqlTxn txn, ChangeMessage change) async {
    final qTable = SqliteSchemaInspector.quoteIdent(change.table);
    final local = await _readLocalVersion(txn, change.table, change.key);
    final localVersion = local?.version ?? const ServerVersion(0);
    final localDeleted = local?.deletedAt != null;

    if (change.serverVersion.value <= localVersion.value) {
      // Stale or duplicate — still mark own-origin if applicable.
      await _maybeMarkOwnOrigin(txn, change);
      return;
    }

    // Remove-wins: do not resurrect a row deleted at a newer/eq version.
    // (Already handled by version check when deleted_at carries version.)
    if (change.operation == MtdsOperation.upsert) {
      if (localDeleted &&
          (local!.deletedAt ?? 0) >= change.serverVersion.value) {
        await _maybeMarkOwnOrigin(txn, change);
        return;
      }
      await _upsertRow(txn, qTable, change);
    } else if (change.operation == MtdsOperation.delete) {
      await _deleteRow(txn, qTable, change);
    }

    await _maybeMarkOwnOrigin(txn, change);
  }

  Future<void> _upsertRow(
    MtdsSqlTxn txn,
    String qTable,
    ChangeMessage change,
  ) async {
    final row = Map<String, Object?>.from(change.row ?? change.key);
    row[kMtdsLastUpdatedTs] = change.serverVersion.value;
    row[kMtdsDeletedAt] = null;
    row[kMtdsPendingDelete] = 0;

    final cols = row.keys.toList();
    final placeholders = List.filled(cols.length, '?').join(', ');
    final colList =
        cols.map(SqliteSchemaInspector.quoteIdent).join(', ');
    final updates = cols
        .where((c) => !change.key.containsKey(c))
        .map((c) => '${SqliteSchemaInspector.quoteIdent(c)} = excluded.${SqliteSchemaInspector.quoteIdent(c)}')
        .toList();
    // Always refresh metadata on conflict.
    for (final meta in kMtdsMetadataColumns) {
      final stmt =
          '${SqliteSchemaInspector.quoteIdent(meta)} = excluded.${SqliteSchemaInspector.quoteIdent(meta)}';
      if (!updates.contains(stmt)) updates.add(stmt);
    }

    final conflictCols =
        change.key.keys.map(SqliteSchemaInspector.quoteIdent).join(', ');

    await txn.execute(
      '''
INSERT INTO $qTable ($colList) VALUES ($placeholders)
ON CONFLICT($conflictCols) DO UPDATE SET
${updates.join(',\n')}
''',
      cols.map((c) => row[c]).toList(),
    );
  }

  Future<void> _deleteRow(
    MtdsSqlTxn txn,
    String qTable,
    ChangeMessage change,
  ) async {
    // Authoritative delete: set metadata then physically purge.
    final where = <String>[];
    final params = <Object?>[];
    for (final e in change.key.entries) {
      where.add('${SqliteSchemaInspector.quoteIdent(e.key)} = ?');
      params.add(e.value);
    }

    // First stamp deletion metadata for any lingering readers.
    await txn.execute(
      '''
UPDATE $qTable
SET $kMtdsLastUpdatedTs = ?,
    $kMtdsDeletedAt = ?,
    $kMtdsPendingDelete = 0
WHERE ${where.join(' AND ')}
''',
      [change.serverVersion.value, change.serverVersion.value, ...params],
    );

    await txn.execute(
      'DELETE FROM $qTable WHERE ${where.join(' AND ')}',
      params,
    );
  }

  Future<void> _maybeMarkOwnOrigin(
    MtdsSqlTxn txn,
    ChangeMessage change,
  ) async {
    if (change.originReplicaId == null || change.originMutationSeq == null) {
      return;
    }
    if (change.originReplicaId != localReplicaId) return;

    await txn.execute(
      '''
UPDATE mtds_cdc SET state = ?
WHERE mutation_seq = ?
  AND state IN (?, ?, ?)
''',
      [
        CdcMutationState.replicated.code,
        change.originMutationSeq!.value,
        CdcMutationState.pending.code,
        CdcMutationState.sent.code,
        CdcMutationState.committed.code,
      ],
    );
    await txn.execute(
      '''
UPDATE mtds_replica
SET last_echoed_mutation_seq = MAX(last_echoed_mutation_seq, ?)
WHERE singleton = 1
''',
      [change.originMutationSeq!.value],
    );
  }

  Future<_LocalRowMeta?> _readLocalVersion(
    MtdsSqlTxn txn,
    String table,
    Map<String, Object?> key,
  ) async {
    final where = <String>[];
    final params = <Object?>[];
    for (final e in key.entries) {
      where.add('${SqliteSchemaInspector.quoteIdent(e.key)} = ?');
      params.add(e.value);
    }
    final rows = await txn.select(
      '''
SELECT $kMtdsLastUpdatedTs AS v, $kMtdsDeletedAt AS d
FROM ${SqliteSchemaInspector.quoteIdent(table)}
WHERE ${where.join(' AND ')}
LIMIT 1
''',
      params,
    );
    if (rows.isEmpty) return null;
    return _LocalRowMeta(
      version: ServerVersion((rows.first['v'] as num?)?.toInt() ?? 0),
      deletedAt: (rows.first['d'] as num?)?.toInt(),
    );
  }
}

class _LocalRowMeta {
  _LocalRowMeta({required this.version, this.deletedAt});
  final ServerVersion version;
  final int? deletedAt;
}

/// Cursor helpers on mtds_table_state.
class TableCursorStore {
  TableCursorStore(this.executor);
  final MtdsSqlExecutor executor;

  Future<void> upsertTableState({
    required String tableName,
    required String schemaHash,
  }) async {
    await executor.execute(
      '''
INSERT INTO mtds_table_state(table_name, schema_hash, server_cursor, highest_notified_version, snapshot_state)
VALUES (?, ?, 0, 0, 0)
ON CONFLICT(table_name) DO UPDATE SET schema_hash = excluded.schema_hash
''',
      [tableName, schemaHash],
    );
  }

  Future<ServerVersion> serverCursor(String table) async {
    final rows = await executor.select(
      'SELECT server_cursor FROM mtds_table_state WHERE table_name = ?',
      [table],
    );
    if (rows.isEmpty) return const ServerVersion(0);
    return ServerVersion((rows.first['server_cursor'] as num).toInt());
  }

  Future<void> noteNotification(String table, ServerVersion through) async {
    await executor.execute(
      '''
UPDATE mtds_table_state
SET highest_notified_version = MAX(highest_notified_version, ?)
WHERE table_name = ?
''',
      [through.value, table],
    );
  }

  Future<List<Map<String, Object?>>> allStates() {
    return executor.select('SELECT * FROM mtds_table_state ORDER BY table_name');
  }
}

/// Encode helpers re-exported for apply payloads.
Uint8List encodeJsonBlob(Map<String, Object?> map) =>
    Uint8List.fromList(utf8.encode(jsonEncode(map)));
