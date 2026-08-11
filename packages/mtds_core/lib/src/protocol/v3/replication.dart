import 'package:meta/meta.dart';

import 'cursor.dart';
import 'pull.dart';

/// Client replication state machine (notifications only wake pulls).
enum MtdsReplicationState {
  disconnected,
  connecting,
  syncing,
  current,
  resnapshotRequired,
  snapshotting,
  error,
}

@immutable
class MtdsReplicationTransition {
  const MtdsReplicationTransition({
    required this.from,
    required this.to,
    this.reason,
  });

  final MtdsReplicationState from;
  final MtdsReplicationState to;
  final String? reason;
}

/// Coalesces advisory notifications into a single pending pull wake-up.
class MtdsNotificationCoordinator {
  bool _pending = false;
  int coalesceCount = 0;

  /// Record a notification. Returns true if this is the first pending wake-up.
  bool noteWakeup() {
    if (_pending) {
      coalesceCount += 1;
      return false;
    }
    _pending = true;
    return true;
  }

  /// Consume a coalesce window; caller should then [pull].
  bool takeWakeup() {
    if (!_pending) return false;
    _pending = false;
    return true;
  }

  bool get hasPending => _pending;
}

/// Tracks resumable snapshot / resnapshot workflow without inventing cursors.
class MtdsSnapshotManager {
  MtdsSnapshotManager();

  MtdsReplicationState state = MtdsReplicationState.disconnected;
  MtdsResnapshotReason? reason;
  MtdsCursor? snapshotCursor;

  void requireResnapshot(MtdsResnapshotReason why) {
    reason = why;
    state = MtdsReplicationState.resnapshotRequired;
  }

  void beginDownload() {
    state = MtdsReplicationState.snapshotting;
  }

  void complete(MtdsCursor cursor) {
    snapshotCursor = cursor;
    state = MtdsReplicationState.current;
    reason = null;
  }
}
