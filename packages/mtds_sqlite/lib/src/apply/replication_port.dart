import 'package:mtds_core/mtds_core.dart';

import '../executor/sql_executor.dart';
import 'v3_inbound_apply.dart';

/// Bridges SQLite persistence to [MtdsReplicationEngine].
class SqliteReplicationStatePort implements MtdsReplicationStateStorePort {
  SqliteReplicationStatePort({
    required this.executor,
    required this.localReplicaId,
  });

  final MtdsSqlExecutor executor;
  final ReplicaId localReplicaId;

  late final _store = MtdsReplicationStateStore(executor);
  late final _apply = MtdsV3InboundApply(
    executor,
    localReplicaId: localReplicaId,
  );

  @override
  Future<MtdsCursor?> readCursor(String subscriptionId) {
    return _store.readCursor(subscriptionId);
  }

  @override
  Future<void> persistAppliedBatch({
    required List<MtdsPullTransaction> transactions,
    required MtdsCursor nextCursor,
    required String subscriptionId,
    int? generation,
  }) {
    return _apply.applyPullBatch(
      transactions: transactions,
      nextCursor: nextCursor,
      serverGeneration: generation,
      subscriptionId: subscriptionId,
    );
  }
}

/// [MtdsPullClient] over DualSessionManager / session pullV3.
class SessionPullClient implements MtdsPullClient {
  SessionPullClient(this._pull);

  final Future<MtdsPullResponse> Function(MtdsPullRequest request) _pull;

  @override
  Future<MtdsPullResponse> pull(MtdsPullRequest request) => _pull(request);
}
