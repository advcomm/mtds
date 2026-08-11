import 'package:mtds_core/mtds_core.dart';

import '../executor/sql_executor.dart';

/// Durable client HLC persisted on `mtds_replica`.
class MtdsDurableHlc {
  MtdsDurableHlc(this.executor);

  final MtdsSqlExecutor executor;

  Future<MtdsHlc> load() async {
    final rows = await executor.select(
      'SELECT hlc_physical_ns, hlc_logical FROM mtds_replica WHERE singleton = 1',
    );
    if (rows.isEmpty) return MtdsHlc.zero();
    final p = rows.first['hlc_physical_ns']?.toString() ?? '0';
    final l = (rows.first['hlc_logical'] as num?)?.toInt() ?? 0;
    return MtdsHlc(physicalNs: BigInt.parse(p), logical: l);
  }

  Future<void> store(MtdsHlc hlc) async {
    await executor.execute(
      '''
UPDATE mtds_replica
SET hlc_physical_ns = ?, hlc_logical = ?
WHERE singleton = 1
''',
      [hlc.physicalNs.toString(), hlc.logical],
    );
  }

  /// Tick local clock and persist atomically.
  Future<MtdsHlc> tickAndPersist([DateTime? now]) async {
    return executor.exclusiveTransaction((txn) async {
      final rows = await txn.select(
        'SELECT hlc_physical_ns, hlc_logical FROM mtds_replica WHERE singleton = 1',
      );
      final local = rows.isEmpty
          ? MtdsHlc.zero()
          : MtdsHlc(
              physicalNs: BigInt.parse(
                rows.first['hlc_physical_ns']?.toString() ?? '0',
              ),
              logical: (rows.first['hlc_logical'] as num?)?.toInt() ?? 0,
            );
      final next = tickHlc(local, wallNsFromDateTime(now ?? DateTime.now()));
      await txn.execute(
        '''
UPDATE mtds_replica
SET hlc_physical_ns = ?, hlc_logical = ?
WHERE singleton = 1
''',
        [next.physicalNs.toString(), next.logical],
      );
      return next;
    });
  }

  /// Merge remote HLC then persist (for inbound apply).
  Future<MtdsHlc> mergeRemoteAndPersist(
    MtdsHlc remote, [
    DateTime? now,
  ]) async {
    return executor.exclusiveTransaction((txn) async {
      final rows = await txn.select(
        'SELECT hlc_physical_ns, hlc_logical FROM mtds_replica WHERE singleton = 1',
      );
      final local = rows.isEmpty
          ? MtdsHlc.zero()
          : MtdsHlc(
              physicalNs: BigInt.parse(
                rows.first['hlc_physical_ns']?.toString() ?? '0',
              ),
              logical: (rows.first['hlc_logical'] as num?)?.toInt() ?? 0,
            );
      final next =
          mergeHlc(local, remote, wallNsFromDateTime(now ?? DateTime.now()));
      await txn.execute(
        '''
UPDATE mtds_replica
SET hlc_physical_ns = ?, hlc_logical = ?
WHERE singleton = 1
''',
        [next.physicalNs.toString(), next.logical],
      );
      return next;
    });
  }
}
