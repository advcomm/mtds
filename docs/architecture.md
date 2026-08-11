# MTDS Architecture

Multi-Tenant Data Synchronization (MTDS) keeps per-tenant SQLite replicas consistent with a shared PostgreSQL source of truth over dual WebSocket connections.

## Identities and invariants

| Identity | Where | Meaning |
|---|---|---|
| `tid` | JWT claim `tid` | Tenant binding for the connection and all replicated data. Bound once at client start; token refresh must not change `tid`. |
| `replica_id` | 16-byte blob in SQLite `mtds_replica`; UUID on the wire | Stable device/DB replica identity. Generated once at store init. |
| `(replica_id, mutation_seq)` | Local CDC outbox `mtds_cdc` | Local mutation identity. `mutation_seq` is monotonic per replica (`mtds_replica.next_mutation_seq`). |
| `(tid, replica_id, mutation_seq)` | Postgres `mtds_applied_mutation` PK | Server idempotency key. Replays return a stored ACK (`duplicate` / prior rejection) without re-applying the write. |
| `server_version` | Postgres sequence `mtds_change_seq` | Server-authoritative version. Written into app rows as `mtds_lastupdated_ts` and as `mtds_change_log.server_version`. Client cursors advance on this value (field name: `cursor`, not `afterVersion`). |

Additional local bookkeeping:

- `last_committed_mutation_seq` — highest mutation ACKed as committed/duplicate.
- `last_echoed_mutation_seq` — highest own-origin change applied under `suppress_cdc`.
- Per-table `server_cursor` in `mtds_table_state` — highest applied change-log version for delta pull.

## Dual connections, outbox, and change log

```mermaid
flowchart LR
  subgraph Client["Client (SQLite)"]
    App["App writes via Drift / SQLite"]
    CDC["CDC triggers → mtds_cdc outbox"]
    Drain["Outbox drain (ordered mutation_seq)"]
    Inbound["Inbound apply + suppress_cdc"]
    Dual["DualConnectionManager"]
    App --> CDC --> Drain
    Dual --> Inbound
    Inbound -.->|no CDC| CDC
  end

  subgraph Transport["Transport layer"]
    P["Primary WS"]
    S["Secondary WS"]
  end

  subgraph ServerA["Server A"]
    MutA["MutationProcessor"]
    HubA["NotificationHub"]
  end

  subgraph ServerB["Server B"]
    MutB["MutationProcessor"]
    HubB["NotificationHub"]
  end

  subgraph PG["Shared PostgreSQL"]
    Applied["mtds_applied_mutation"]
    Seq["mtds_change_seq"]
    Log["mtds_change_log"]
    Rows["Tenant app tables"]
    Listen["LISTEN mtds_change"]
  end

  Drain --> Dual
  Dual --> P
  Dual --> S
  P --> MutA
  S --> MutB
  MutA --> Applied
  MutB --> Applied
  MutA --> Seq
  MutB --> Seq
  Seq --> Rows
  Seq --> Log
  Log -->|NOTIFY| Listen
  Listen --> HubA
  Listen --> HubB
  HubA -->|table_advanced hint| P
  HubB -->|table_advanced hint| S
  Dual -->|sync_request / change_batch| Inbound
```

## Transport abstraction vs replication

**Transport** (`MtdsTransport`, `WebSocketMtdsTransport`, `DualConnectionManager`) is responsible only for:

- Connecting with JWT (`?token=` query param by default)
- Sending/receiving JSON protocol messages
- Maintaining primary + secondary sockets
- Failover, reconnect backoff, discovery migration, `auth_refresh`

**Replication** lives above transport:

- Local CDC outbox drain → `mutation` messages
- `sync_request` / `snapshot_request` → apply `change` / `change_batch` / snapshot rows
- Cursor advancement, LWW/remove-wins apply, own-origin echo handling
- Soft-delete → pending tombstone → purge after authoritative delete echo

Replication must not depend on WebSocket specifics. Any `MtdsTransport` implementation is valid if it preserves message framing and delivery semantics.

## Data flow summary

1. App mutates SQLite on the **single writer** connection.
2. CDC triggers (when `suppress_cdc = 0`) append to `mtds_cdc` and bump `next_mutation_seq`.
3. Client drains pending/sent rows as ordered `mutation` messages on the **active** connection.
4. Server claims `(tid, replica_id, mutation_seq)`, allocates `nextval('mtds_change_seq')`, writes the row + change log, stores the ACK, then **COMMITs**, then sends `mutation_ack`.
5. `mtds_change_log` INSERT fires `NOTIFY mtds_change` — used only as a wakeup to emit `table_advanced` hints.
6. Clients pull with `sync_request` using `cursor` and apply under `suppress_cdc` so inbound writes do not re-enter the outbox.

## Conflict policy (V1 row gate + V3 field CRDTs)

Server default row gate remains `lww_remove_wins` for legacy full-row upserts:

- Deletes apply (remove-wins); upserts cannot silently resurrect soft-deleted rows.
- Explicit `restore` bumps lifecycle generation.

V3 adds field-level policies (HLC causal metadata + CRDT/server-validated merges).
See the normative spec: [protocol/v3/crdt-semantics.md](./protocol/v3/crdt-semantics.md).

Shared vectors live in `protocol/fixtures/v3/crdt/` and are run from both
Node (`server/test/unit/crdt`) and Dart (`packages/mtds_core/test/crdt`).

`mtds_cursor` remains opaque replication progress and is **never** used as a
CRDT conflict winner.

## MTDS v3 cursors (incremental)

V2 keeps per-table integer `server_cursor` / `?after=` watermarks for compatibility.
V3 introduces an opaque subscription cursor (`mtds3.…`) backed by `mtds_commit_log` /
`mtds_stream_change`. See [v3-replication-cursor.md](./v3-replication-cursor.md).
`mtds_lastupdated_ts` remains the row modification stamp and is **not** the v3 continuation token.
