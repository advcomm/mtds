import '../../identifiers/identifiers.dart';
import 'cursor.dart';
import 'pull.dart';
import 'replication.dart';

/// Abstract pull transport used by [MtdsReplicationEngine].
abstract interface class MtdsPullClient {
  Future<MtdsPullResponse> pull(MtdsPullRequest request);
}

/// Abstract persistence for opaque cursors.
abstract interface class MtdsReplicationStateStorePort {
  Future<MtdsCursor?> readCursor(String subscriptionId);
  Future<void> persistAppliedBatch({
    required List<MtdsPullTransaction> transactions,
    required MtdsCursor nextCursor,
    required String subscriptionId,
    int? generation,
  });
}

/// High-level v3 sync API: `await engine.sync()` — apps do not manipulate cursors.
class MtdsReplicationEngine {
  MtdsReplicationEngine({
    required this.pullClient,
    required this.stateStore,
    this.subscriptionId = kMtdsDefaultSubscriptionId,
    MtdsNotificationCoordinator? notifications,
  }) : notifications = notifications ?? MtdsNotificationCoordinator();

  final MtdsPullClient pullClient;
  final MtdsReplicationStateStorePort stateStore;
  final String subscriptionId;
  final MtdsNotificationCoordinator notifications;

  MtdsSyncStatus status = const MtdsSyncStatus(phase: MtdsSyncPhase.disconnected);
  final MtdsSnapshotManager snapshots = MtdsSnapshotManager();

  /// Advisory wakeup from either notification server.
  void onNotification() {
    notifications.noteWakeup();
  }

  /// Drain coalesced wakeups → pull.
  Future<MtdsSyncStatus> handlePendingWakeups() async {
    if (!notifications.takeWakeup()) return status;
    return sync();
  }

  /// Pull until caught up or resnapshot required.
  Future<MtdsSyncStatus> sync({int maxRounds = 64}) async {
    status = status.copyWith(phase: MtdsSyncPhase.syncing);
    try {
      for (var i = 0; i < maxRounds; i++) {
        final cursor = await stateStore.readCursor(subscriptionId);
        final response = await pullClient.pull(
          MtdsPullRequest(subscriptionId: subscriptionId, cursor: cursor),
        );

        if (response.transactions.isNotEmpty || cursor != response.nextCursor) {
          await stateStore.persistAppliedBatch(
            transactions: response.transactions,
            nextCursor: response.nextCursor,
            subscriptionId: subscriptionId,
            generation: response.generation,
          );
        }

        status = MtdsSyncStatus(
          phase: response.hasMore ? MtdsSyncPhase.syncing : MtdsSyncPhase.current,
          subscriptionId: subscriptionId,
          cursor: response.nextCursor,
          generation: response.generation,
        );
        if (!response.hasMore) break;
      }
      return status;
    } on MtdsSyncError catch (err) {
      if (err.requiresResnapshot) {
        snapshots.requireResnapshot(
          err.resnapshotReason ?? MtdsResnapshotReason.unknown,
        );
        status = MtdsSyncStatus(
          phase: MtdsSyncPhase.resnapshotRequired,
          subscriptionId: subscriptionId,
          lastError: err,
        );
        return status;
      }
      status = MtdsSyncStatus(
        phase: MtdsSyncPhase.error,
        subscriptionId: subscriptionId,
        lastError: err,
      );
      return status;
    }
  }
}

extension MtdsSyncStatusCopy on MtdsSyncStatus {
  MtdsSyncStatus copyWith({
    MtdsSyncPhase? phase,
    String? subscriptionId,
    MtdsCursor? cursor,
    int? generation,
    MtdsSyncError? lastError,
    int? pendingLocalOps,
  }) {
    return MtdsSyncStatus(
      phase: phase ?? this.phase,
      subscriptionId: subscriptionId ?? this.subscriptionId,
      cursor: cursor ?? this.cursor,
      generation: generation ?? this.generation,
      lastError: lastError ?? this.lastError,
      pendingLocalOps: pendingLocalOps ?? this.pendingLocalOps,
    );
  }
}

/// Maps `(replicaId, mutationSeq)` to the v3 `op_id` string form.
String mtdsOpId(ReplicaId replicaId, MutationSeq mutationSeq) =>
    '${replicaId.toHex(dashed: true)}:${mutationSeq.value}';
