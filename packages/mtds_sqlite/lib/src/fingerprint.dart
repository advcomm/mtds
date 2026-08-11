import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:mtds_core/mtds_core.dart';

import 'schema/inspector.dart';
import 'schema/metadata_columns.dart';

/// Deterministic schema fingerprint for a replicated table.
String fingerprintTable(
  SqliteTableInfo table, {
  List<String>? replicationKeyColumns,
  ConflictPolicy policy = const LastWriterWinsPolicy(),
}) {
  final keyCols = replicationKeyColumns ??
      table.primaryKeyColumns.map((c) => c.name).toList();

  final columns = table.columns.map((c) {
    return {
      'name': c.name,
      'type': c.type.toUpperCase(),
      'notNull': c.notNull,
      'pk': c.pk,
    };
  }).toList()
    ..sort((a, b) => (a['name'] as String).compareTo(b['name'] as String));

  final doc = {
    'table': table.name,
    'columns': columns,
    'replicationKey': List<String>.from(keyCols)..sort(),
    'mtdsColumns': List<String>.from(kMtdsMetadataColumns)..sort(),
    'conflictPolicy': policy.name,
  };

  final canonical = encodeCanonicalJson(doc);
  return sha256.convert(utf8.encode(canonical)).toString();
}
