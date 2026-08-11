# Replication invariants — audit checklist

Answers to the final review questions with how this codebase prevents each failure.

## Mutation double-execution

**Risk:** Same mutation applied twice (retry, dual send to A and B, crash mid-apply).

**Prevention:**

- Primary key `(tenant_id, replica_id, mutation_seq)` on `mtds_applied_mutation`.
- `claimOrLoadMutation` inserts `processing` with `ON CONFLICT DO NOTHING`; completed rows return the stored ACK with status remapped to `duplicate` when appropriate.
- Integration test: same mutation to both servers → one committed + one duplicate, one change-log row, one applied-mutation row.

## ACK before COMMIT

**Risk:** Client marks CDC committed while server rolled back.

**Prevention:**

- `MutationProcessor.process` returns the ACK only from `withTransaction` after successful `COMMIT`.
- `MtdsConnection.handleMutation` sends `mutation_ack` only after `processor.process` resolves.
- Comment in processor: “ACK is returned only after COMMIT.”

## CDC feedback loops (inbound applying regenerates outbox)

**Risk:** Applying remote changes re-fires CDC triggers → infinite mutation storm.

**Prevention:**

- Inbound apply wraps work in `SuppressCdc`: sets `mtds_runtime_state.suppress_cdc = 1`, applies rows, clears flag in `finally`, all in one `exclusiveTransaction`.
- Triggers are gated: `WHEN (SELECT suppress_cdc …) = 0`.
- On store init, sticky `suppress_cdc` is forced back to `0` in case of prior crash mid-txn (uncommitted flag cannot stick; init is defense-in-depth).

## Cursor advanced without applying rows (or vice versa)

**Risk:** Skip changes or re-apply forever inconsistently.

**Prevention:**

- `InboundApply.applyChanges` advances `mtds_table_state.server_cursor` in the **same** suppress_cdc transaction as row application.
- Server `sync_complete.cursor` is the last delivered change-log version (or unchanged if empty).

## Stale / duplicate change application

**Risk:** Out-of-order or replayed changes corrupt local state.

**Prevention:**

- Ignore when `change.serverVersion <= local mtds_lastupdated_ts`.
- Remove-wins: do not resurrect when local deleted-at version hides an older upsert.
- Own-origin echoes still update CDC state (`replicated`) even when the row apply is skipped as duplicate.

## Physical delete of local rows before server confirmation

**Risk:** Soft-deleted data purged before ack/echo; data loss offline.

**Prevention:**

- App path uses `SoftDeleteHelper` → `mtds_pending_delete = 1` (CDC `delete` mutation).
- Triggers abort physical `DELETE` unless `suppress_cdc = 1`.
- Purge only during inbound authoritative delete apply under suppress.

## Ordered mutation stream broken by partial failures

**Risk:** Later seq arrives at server before earlier pending ones.

**Prevention:**

- Outbox drain stops on first send failure (`break` after `markFailed`).
- Drain orders by `mutation_seq ASC`.
- Compaction only drops superseded **pending** upserts and never reorders sequences.

## Tenant isolation

**Risk:** Cross-tenant reads/writes/idempotency collisions.

**Prevention:**

- JWT `tid` binds the connection; hello `tid` must match.
- Change log / app tables / applied mutations all keyed by `tenant_id`.
- Sync queries filter `tenant_id`.
- Integration test covers isolation and shared `replica_id` across tenants (PK includes `tid`).

## Schema mismatch

**Risk:** Client mutates a table the server does not allow / hash drift.

**Prevention:**

- `hello_ack.schemaHashes` is authoritative.
- Mutations/sync/snapshot optionally carry `schemaHash`; `schemaRegistry.assertCompatible` rejects mismatches (`schema_mismatch`).

## Conflict / resurrection

**Risk:** Stale upsert undoes a delete.

**Prevention:**

- Server `lww_remove_wins` rejects upserts against deleted rows.
- Client mirrors remove-wins on inbound apply.
- Integration test expects `conflict` on resurrection attempt.

## Notification loss

**Risk:** Missed `table_advanced` leaves replica forever behind.

**Prevention:**

- Notifications are hints only.
- Client runs `syncNow` on start and on notifications where `throughVersion > cursor`.
- Periodic drain/sync and explicit `syncNow()` recover from lost NOTIFY/WS delivery.

## Dual-writer / single SQLite writer

**Risk:** Two writers allocate the same `mutation_seq` or race CDC.

**Prevention:**

- Documented and enforced architecture: one Drift/SQLite writer via `MtdsSqlExecutor`.
- Seq bump happens inside CDC trigger body reading/updating `mtds_replica` in the same write transaction.
