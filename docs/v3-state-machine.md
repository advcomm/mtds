# MTDS v3 Client Replication State Machine

## States

| State | Meaning |
|---|---|
| `DISCONNECTED` | No session; cursor may still be durable in SQLite |
| `CONNECTING` | Establishing notification and/or HTTP session(s) |
| `SYNCING` | `pull(current_cursor)` in flight or applying |
| `CURRENT` | Caught up for last successful pull (`hasMore=false`) |
| `RESNAPSHOT_REQUIRED` | Typed cursor error with `recovery=RESNAPSHOT` |
| `SNAPSHOTTING` | Snapshot download + atomic apply + cursor store |
| `ERROR` | Non-recoverable without operator intervention (auth, schema) |

Dart enums: `MtdsReplicationState` / `MtdsSyncPhase` in `mtds_core`.

## Transitions

```mermaid
stateDiagram-v2
  [*] --> DISCONNECTED
  DISCONNECTED --> CONNECTING: start / reconnect
  CONNECTING --> SYNCING: session ready
  CONNECTING --> ERROR: auth failure
  SYNCING --> CURRENT: pull ok, hasMore=false
  SYNCING --> SYNCING: hasMore=true
  SYNCING --> RESNAPSHOT_REQUIRED: CURSOR_* + RESNAPSHOT
  CURRENT --> SYNCING: notification coalesce / periodic / sync()
  RESNAPSHOT_REQUIRED --> SNAPSHOTTING: begin snapshot
  SNAPSHOTTING --> CURRENT: snapshot+cursor committed
  SNAPSHOTTING --> RESNAPSHOT_REQUIRED: crash / incomplete
  ERROR --> CONNECTING: operator fix + retry
```

## Notifications

Notifications are **not** states and do not advance cursors.

```text
notification (primary or secondary)
    → NotificationCoordinator.noteWakeup()  // coalesce
    → if was idle: schedule pull(current_cursor)
```

Duplicate notifications from both MTDS servers only increase coalesce counts.

## Crash cases (apply)

| Case | Durable outcome |
|---|---|
| A — downloaded, apply not started | cursor unchanged; safe re-pull |
| B — crash mid SQLite txn | rollback rows + cursor |
| C — commit then crash before next request | cursor advanced; next pull continues |
| D — upload committed, ACK lost | retry deduped by `(replica_id, mutation_seq)` |
| E — duplicate notifications | ≥1 pull; no double apply via versions/op identity |
| F — lost notification | periodic/reconnect pull |
| G — `CURSOR_EXPIRED` | RESNAPSHOT_REQUIRED |
| H — generation expired | RESNAPSHOT_REQUIRED |
| I — tampered cursor | `INVALID_CURSOR`; no mutation |

## Atomic apply

```sql
BEGIN IMMEDIATE;
-- apply all operations from returned transactions
UPDATE mtds_replication_state SET cursor = ?;
COMMIT;
```
