# MTDS v3 — Authoritative Replication Cursor

## Terminology mapping (repo → prompt)

| Prompt term | MTDS repository term |
|---|---|
| `mtds_LastModifiedTS` | `mtds_lastupdated_ts` (row LWW / audit stamp) |
| `mtds_cursor` | opaque `mtds3.<base64url>` token |
| `device_id` | `replica_id` |
| `device_seq` | `mutation_seq` |
| `op_id` | `${replica_id}:${mutation_seq}` (immutable upload identity) |
| `commit_seq` | `mtds_commit_log.commit_seq` within `(tenant_id, generation)` |
| `generation` | `mtds_tenant_replication.generation` |
| `cluster_epoch` | `mtds_cluster_meta.cluster_epoch` (also discovery `epoch`) |
| `subscription_id` | client key; default `default` |

V2 per-table integer `server_cursor` / HTTP `?after=` remains available for v2 clients.
V3 clients use **one opaque cursor per subscription**, never `MAX(mtds_lastupdated_ts)`.

---

## Why timestamps are not replication cursors

`mtds_lastupdated_ts` is an authoritative **row modification stamp**. In this codebase it is allocated from `mtds_change_seq` and used for LWW / remove-wins. That does **not** make it a safe continuation token.

Problems with using timestamps (or even per-row versions) as the pull watermark:

1. **Equal stamps** — concurrent writes may observe identical or near-identical times; a `WHERE ts > ?` cursor can skip or reorder work if ordering is not independently monotonic.
2. **Transaction boundaries** — a PostgreSQL transaction can mutate parent, child, inventory, and audit rows. Advancing a watermark to the max stamp of *some* of those rows can expose half a transaction on the client.
3. **Gaps after GC** — pruning history by age without a generation/retention boundary causes silent skips.

v3 therefore separates:

| Concept | Role |
|---|---|
| `mtds_lastupdated_ts` | Authoritative time/version associated with a **row** |
| `commit_seq` | Internal monotonic order of **authoritative commits** |
| `mtds_cursor` | Opaque durable continuation through that commit stream |
| `generation` | Identity of one continuous history (invalid ⇒ RESNAPSHOT) |
| Notification | Advisory wakeup only |

---

## Cursor opacity and integrity

- Public definition: **`mtds_cursor` is an opaque token issued by the MTDS server.**
- Encoding (server-private): `mtds3.` + base64url(`payload || HMAC-SHA256-trunc16`)
- Payload includes version, cluster epoch, subscription hash, generation, commit_seq, tenant hash.
- Clients may only: receive, persist, send back, compare for exact equality.
- Tampering ⇒ `INVALID_CURSOR`. Wrong tenant/subscription/generation ⇒ typed errors with `recovery: RESNAPSHOT` when appropriate.

---

## Authoritative stream model

```text
tenant
  generation
    commit_seq 1  → operations… (any tables)
    commit_seq 2  → operations…
```

PostgreSQL tables:

- `mtds_commit_log` — one row per authoritative commit
- `mtds_stream_change` — operations within a commit
- `mtds_tenant_replication` — generation + next/retained commit_seq
- `mtds_device` — lifecycle / retention hints (not cursor authority)

`commit_seq` is allocated under `SELECT … FOR UPDATE` on `mtds_tenant_replication`, so concurrent writers for the same tenant cannot produce ambiguous order.

**Current dual-write:** HTTP mutation batches (`POST /mtds/v2/mutations`) apply in
**one PostgreSQL transaction** and emit **one** v3 commit containing all newly
committed ops (`processBatch` → `appendCommit(ops[])`). Single WS mutations still
call `process()` which wraps a one-op batch. Soft limits never split a commit.

---

## Pull protocol

```http
POST /mtds/v3/replicate/pull
X-MTDS-Protocol: 3
Authorization: Bearer <JWT>
X-MTDS-Replica-ID: <uuid>
```

Request:

```json
{
  "subscriptionId": "default",
  "cursor": null,
  "maxBytes": 8388608,
  "maxTransactions": 1000
}
```

- JWT `tid` is authoritative; body `tenantId` if present must match.
- Soft limits never split a commit; oversized single commits may be returned whole (`MTDS_V3_OVERSIZED_TX_POLICY=allow`) or rejected.
- `commitSeq` in the response is diagnostic only.

Typed cursor errors include `INVALID_CURSOR`, `CURSOR_EXPIRED`, `CURSOR_GENERATION_EXPIRED`, `CURSOR_SUBSCRIPTION_MISMATCH`, `CURSOR_TENANT_MISMATCH`.

---

## Snapshot / resnapshot

`POST /mtds/v3/replicate/snapshot` exports all registered tables under one `REPEATABLE READ READ ONLY` transaction and issues a cursor at the commit boundary of that snapshot. Incremental pull after that cursor does not gap relative to exported rows.

Client state machine: see [v3-state-machine.md](./v3-state-machine.md).

Pending local CDC mutations are **preserved** across resnapshot; they must be revalidated/replayed after the authoritative state is restored (never silently deleted).

---

## Notifications

Dual persistent connections still only deliver wakeups. On notify, the SDK coalesces and runs `pull(current_cursor)`. Lost/duplicate/reordered notifications cannot corrupt cursor state.

---

## Retention

`MTDS_REPLICATION_RETENTION_DAYS` (dev default **30**, not hard-coded in logic beyond the env default). GC advances `retained_commit_seq`; continuations below that return `CURSOR_EXPIRED`.

---

## Compatibility

| Client | Endpoints |
|---|---|
| v2 | `/mtds/v2/*` integer `after` cursors |
| v3 | `/mtds/v3/replicate/*` opaque cursors |

Do not silently give v2 clients v3 cursor guarantees. Migrating from integer / timestamp-only local state requires snapshot when an unambiguous mapping cannot be proven.

---

## Failover criteria

After PostgreSQL promotion:

- Continue generation if commit history continuity is guaranteed.
- Bump generation (`bumpGeneration`) if continuity cannot be proven.

Never fabricate continuation across divergent histories.

Discovery `clusterEpoch` / `epoch` is **not** the same as tenant `generation`.
