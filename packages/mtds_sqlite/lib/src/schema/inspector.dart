import 'package:meta/meta.dart';

import '../executor/sql_executor.dart';

@immutable
class SqliteColumnInfo {
  const SqliteColumnInfo({
    required this.cid,
    required this.name,
    required this.type,
    required this.notNull,
    required this.defaultValue,
    required this.pk,
  });

  final int cid;
  final String name;
  final String type;
  final bool notNull;
  final Object? defaultValue;
  final int pk; // 0 = not PK; otherwise ordinal in composite key

  bool get isPrimaryKey => pk > 0;
}

@immutable
class SqliteTableInfo {
  const SqliteTableInfo({
    required this.name,
    required this.columns,
    required this.sql,
    this.isView = false,
  });

  final String name;
  final List<SqliteColumnInfo> columns;
  final String? sql;
  final bool isView;

  List<SqliteColumnInfo> get primaryKeyColumns {
    final pks = columns.where((c) => c.isPrimaryKey).toList()
      ..sort((a, b) => a.pk.compareTo(b.pk));
    return pks;
  }

  bool hasColumn(String name) => columns.any((c) => c.name == name);
}

/// Schema inspection via sqlite_master / PRAGMA.
class SqliteSchemaInspector {
  SqliteSchemaInspector(this.executor);

  final MtdsSqlExecutor executor;

  Future<List<String>> listUserTables() async {
    final rows = await executor.select('''
SELECT name FROM sqlite_master
WHERE type = 'table' AND name NOT LIKE 'sqlite_%'
ORDER BY name
''');
    return rows.map((r) => r['name'] as String).toList();
  }

  Future<SqliteTableInfo?> tableInfo(String table) async {
    final master = await executor.select(
      '''
SELECT type, sql FROM sqlite_master
WHERE name = ? AND type IN ('table', 'view')
''',
      [table],
    );
    if (master.isEmpty) return null;

    final cols = await executor.select('PRAGMA table_info(${_quoteIdent(table)})');
    final columns = cols
        .map(
          (r) => SqliteColumnInfo(
            cid: (r['cid'] as num).toInt(),
            name: r['name'] as String,
            type: (r['type'] as String?) ?? '',
            notNull: ((r['notnull'] as num?)?.toInt() ?? 0) != 0,
            defaultValue: r['dflt_value'],
            pk: (r['pk'] as num?)?.toInt() ?? 0,
          ),
        )
        .toList();

    return SqliteTableInfo(
      name: table,
      columns: columns,
      sql: master.first['sql'] as String?,
      isView: master.first['type'] == 'view',
    );
  }

  Future<List<Map<String, Object?>>> indexList(String table) {
    return executor.select('PRAGMA index_list(${_quoteIdent(table)})');
  }

  Future<List<Map<String, Object?>>> indexInfo(String indexName) {
    return executor.select('PRAGMA index_info(${_quoteIdent(indexName)})');
  }

  Future<List<Map<String, Object?>>> foreignKeyList(String table) {
    return executor.select('PRAGMA foreign_key_list(${_quoteIdent(table)})');
  }

  /// Quote an identifier safely for PRAGMA table_info("name").
  static String quoteIdent(String name) => _quoteIdent(name);
}

String _quoteIdent(String name) {
  if (!RegExp(r'^[A-Za-z_][A-Za-z0-9_]*$').hasMatch(name)) {
    // Still quote, but reject bizarre names for safety.
    final escaped = name.replaceAll('"', '""');
    return '"$escaped"';
  }
  return '"$name"';
}
