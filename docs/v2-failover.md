# MTDS V2 Failover

Failover preserves V1 dual-session semantics under HTTP/3 (and HTTP/2) transports. Durable correctness never depends on which HAProxy/Node pair accepted a request — PostgreSQL idempotency and change-log cursors do.

## Dual sessions

For each tenant assignment:

| Role | Typical work |
|---|---|
| Primary | `/events` + mutations + sync + snapshot (active) |
| Secondary | `/events` + hot standby |

Both sessions authenticate and keep notification streams open. Assignment uses the same tid-hash primary/secondary algorithm as V1 ([discovery.md](./discovery.md)).

## What clients treat as “path failure”

From the SDK’s perspective these are equivalent failover triggers:

- HAProxy unreachable / TLS / QUIC failure
- HTTP stream reset / timeout
- UDS backend unhealthy (HAProxy 503 / connection errors)
- Node process crash
- Missing `/events` heartbeats beyond policy
- Terminal stream `error` frame with transport-level retry

Do **not** treat these as CDC data loss. Local SQLite outbox remains the durable queue for unsent mutations.

## Primary failure

When the active (primary) session fails while secondary is healthy:

1. Promote secondary to **active** immediately.
2. Continue mutations / sync on secondary.
3. Reconnect / rebuild the failed primary session in the background.
4. Status → degraded (one server) until both healthy again.

Do not wait to establish a brand-new connection before continuing work if secondary is already up.

## HAProxy down, Node up (same host)

If HAProxy A dies but Node A still holds its UDS:

- Clients cannot reach Node A publicly (by design).
- Treat as ordinary primary path failure → promote secondary.
- Restarting HAProxy A restores the primary path without requiring Node data recovery.

## Node / UDS down, HAProxy up

If Node A crashes or `/run/mtds/node.sock` disappears:

- HAProxy health checks fail → backend marked down.
- In-flight streams/errors fail to the client.
- SDK promotes secondary.
- Restoring Node recreates the socket; HAProxy recovers via checks.

## Lost response after commit

```text
POST /mutations → Node commits → HTTP response never reaches Dart
```

Client retries (often on secondary). Secondary returns stored ACK (`duplicate` / same `serverVersion`). Exactly one PG application effect. Idempotency key: `(tid, replica_id, mutation_seq)`.

## Notifications

Primary and secondary may both emit `table_advanced` for the same version. Client:

- tracks highest notified version
- runs **one** logical catch-up sync
- never advances cursors from notifications alone

Missed events (NOTIFY gap, stream drop) → recover via `/sync` / `/snapshot`.

## Server draining

On `server_draining`:

1. Ensure secondary healthy.
2. Route new mutation/sync work to secondary.
3. Open replacement sessions if discovery requires.
4. Close draining stream gracefully.

Do not immediately fail local application writes; CDC continues locally.

## Discovery migration

When epoch / server set changes (e.g. primary A→C, secondary stays B):

1. Connect + authenticate C.
2. Open `/events` on C.
3. Reconcile cursors.
4. Mark C ready; switch active role.
5. Close A when safe.

Temporary three-session overlap is safe because notifications and replication are idempotent.

## What failover must not change

- Local `mutation_seq` allocation and outbox ordering
- Server idempotency keys
- `server_version` / cursor semantics
- Soft-delete / remove-wins policy
- Authority split: PG + SQLite durable; notifications not durable

See [v2-http3-architecture.md](./v2-http3-architecture.md) and [failure-modes.md](./failure-modes.md) (V1 baseline).
