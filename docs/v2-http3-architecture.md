# MTDS V2 HTTP/3 Architecture

V2 keeps V1 replication semantics and moves the preferred client transport to HTTP/3 terminated at HAProxy, with ordinary HTTP from HAProxy to Node over a Unix domain socket (UDS).

## Core claim

| Leg | Protocols |
|---|---|
| Dart ↔ HAProxy | HTTP/3 (QUIC / UDP), HTTP/2, HTTP/1.1 — TLS 1.3 |
| HAProxy ↔ Node | Ordinary HTTP over UDS |
| Node ↔ PostgreSQL | SQL |

**HTTP/3 exists only on the Dart↔HAProxy leg.** Node never speaks HTTP/3 or QUIC. There is **no** reverse Node→HAProxy channel: server→client notifications are bytes written on the open `GET /mtds/v2/events` response, which HAProxy maps back onto the client HTTP/3 (or HTTP/2) stream.

## Topology diagram

```mermaid
flowchart LR
    D[Dart MTDS SDK]

    H1[HAProxy Primary]
    N1[Node MTDS Primary]

    H2[HAProxy Secondary]
    N2[Node MTDS Secondary]

    P[(PostgreSQL)]

    D -->|HTTP/3 QUIC UDP 443| H1
    D -->|HTTP/3 QUIC UDP 443| H2

    H1 -->|HTTP over UDS| N1
    H2 -->|HTTP over UDS| N2

    N1 --> P
    N2 --> P
```

One MTDS “node” for clients is the pair **HAProxy + Node + local UDS**. Multiple nodes share PostgreSQL.

## Target single-node stack

```text
                         Internet
                            │
                    TCP/443 + UDP/443
                            │
                            ▼
                    ┌──────────────┐
                    │   HAProxy    │
                    │ TLS 1.3      │
                    │ HTTP/3       │
                    │ HTTP/2       │
                    │ HTTP/1.1     │
                    └──────┬───────┘
                           │
                    HTTP over UDS
                           │
                           ▼
                 /run/mtds/node.sock
                           │
                    ┌──────┴───────┐
                    │   Node.js    │
                    │ MTDS core    │
                    └──────┬───────┘
                           │
                           ▼
                      PostgreSQL
```

## Authorities (unchanged from V1)

| Concern | Authority |
|---|---|
| Tenant binding | JWT `tid` (never body/header spoof) |
| Local mutation identity | SQLite `(replica_id, mutation_seq)` |
| Durable mutation application | Postgres `(tid, replica_id, mutation_seq)` |
| Authoritative versions / change log | Postgres `mtds_change_seq` / `mtds_change_log` |
| Client replica state | SQLite |
| Notifications (`table_advanced`, …) | **Not durable** — hints / wakeup only |

HAProxy is **stateless** for replication. Do not store dedupe, cursors, or tenant progress in HAProxy.

## Dual sessions

Clients still open **primary + secondary** sessions (same tid-hash assignment as V1). Both open `/events`. Mutations/sync/snapshot normally use the active (prefer primary) session; secondary is hot standby. Failover promotes secondary immediately; reconnect of the failed side is separate.

See [v2-failover.md](./v2-failover.md).

## Transport preference

Discovery advertises ordered `transports` per server. SDK preference:

1. `mtds-http3-v2`
2. `mtds-http2-v2` (same `/mtds/v2/*` API)
3. `mtds-websocket-v1` (V1 wire protocol)

See [v2-transport-fallback.md](./v2-transport-fallback.md).

## Delivery guarantees (unchanged)

| Channel | Guarantee |
|---|---|
| Client → server mutations | At-least-once delivery; effectively-once application via PG idempotency |
| Server → client changes | At-least-once pull; idempotent apply via `server_version` |
| Notifications | Best effort — may duplicate, reorder, or disappear |

Missed NOTIFY / missed HTTP event frames are recovered by cursor-based sync, not by durable notification queues.

## Related docs

- [v2-http-api.md](./v2-http-api.md) — endpoints, media types, status codes, stream errors
- [haproxy-http3.md](./haproxy-http3.md) — edge configuration
- [uds-node.md](./uds-node.md) — Node UDS listener
- [architecture.md](./architecture.md) — V1 replication model (still authoritative for data plane)
