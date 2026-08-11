# MTDS V2 Transport Fallback

Preferred transport is HTTP/3, but replication must not hard-depend on QUIC. Fallback changes **how bytes move**, not **what** replication means.

## Preference order

Per discovery `transports` array (and SDK capability):

```text
mtds-http3-v2
    ↓
mtds-http2-v2
    ↓
mtds-websocket-v1
```

HTTP/2 uses the **same** `/mtds/v2/*` endpoints and NDJSON/JSON media types as HTTP/3. Only the client↔HAProxy wire protocol changes (QUIC vs TCP TLS).

WebSocket V1 uses the legacy frame protocol ([protocol.md](./protocol.md)), still terminated by HAProxy when Upgrade is presented.

## Discovery advertisement

Example document (`version: 2`):

```json
{
  "version": 2,
  "epoch": 84,
  "refreshAfterSeconds": 86400,
  "servers": [
    {
      "id": "mtds-a",
      "url": "https://mtds-a.example.com",
      "transports": [
        "mtds-http3-v2",
        "mtds-http2-v2",
        "mtds-websocket-v1"
      ]
    }
  ]
}
```

- Same origin URL for HTTP/3 and HTTP/2 (UDP/443 vs TCP/443).
- Do not invent separate replication protocols per HTTP version.
- Array order on `servers` remains affinity-significant (V1 rules).
- Transport list order is preference, not affinity.

## Downgrade policy

- Prefer HTTP/3 when discovery lists it and the session can negotiate `h3`.
- On transient HTTP/3 failure, fall back to HTTP/2 for that origin without rewriting replication logic.
- Do **not** permanently downgrade after a single blip — keep capability/health with backoff and retry HTTP/3.
- Fall back to WebSocket V1 only when V2 HTTP transports are unavailable or explicitly disabled for migration.

Alt-Svc from HAProxy (`h3=":443"`) helps browsers/clients rediscover HTTP/3; MTDS should still honor discovery as source of truth for supported transports.

## Session reuse

Maintain a reusable origin-scoped HTTP session per assigned server:

```text
HTTP/3 (or HTTP/2) connection
  ├── GET  /mtds/v2/events
  ├── POST /mtds/v2/mutations
  ├── GET  /mtds/v2/sync/...
  └── GET  /mtds/v2/snapshot/...
```

Do not open a new QUIC/TLS connection per request when multiplexing is available.

## What stays constant across fallbacks

| Constant | Notes |
|---|---|
| Idempotency `(tid, replica_id, mutation_seq)` | Postgres |
| Cursor / `server_version` apply rules | SQLite + change log |
| Dual primary/secondary sessions | Failover policy unchanged |
| Notifications non-durable | Always pull to catch up |
| Auth | Bearer JWT; `tid` from claims |

HAProxy may report different `X-MTDS-Internal-Transport` values (`h3` vs `h2`); Node must not branch correctness on that header.

## Explicit non-goals (V2)

- Raw custom QUIC in Dart or Node
- Experimental Node HTTP/3 listener
- Separate HTTP/2-only replication schema
- WebTransport (optional later; not required)

## Related

- [v2-http-api.md](./v2-http-api.md)
- [v2-failover.md](./v2-failover.md)
- [haproxy-http3.md](./haproxy-http3.md)
- [discovery.md](./discovery.md)
