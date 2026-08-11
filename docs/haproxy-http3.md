# HAProxy HTTP/3 for MTDS V2

HAProxy is the only process that terminates HTTP/3 / QUIC for MTDS. Node speaks ordinary HTTP on a Unix domain socket.

## Responsibilities

| HAProxy | Not HAProxy |
|---|---|
| TLS 1.3 | Mutation dedupe |
| HTTP/3 + HTTP/2 + HTTP/1.1 | Replica cursors |
| Routing to UDS | Tenant authorization |
| Health checks | Durable notifications |
| Timeouts / limits / connection reuse | Change-log authority |

PostgreSQL and SQLite remain the durable authorities. Notifications remain non-durable hints.

## Bind model

Production template (`deploy/haproxy/haproxy.cfg`):

```text
TCP :443   ssl alpn h2,http/1.1
UDP :443   quic4@:443 ssl alpn h3
```

Dev compose (`haproxy.dev.cfg` / `haproxy.dev-b.cfg`): `8443` / `9443`.

Advertisement:

```http
Alt-Svc: h3=":443"; ma=86400
```

## Build requirement

HAProxy **must** be built with QUIC support and a QUIC-capable TLS library (OpenSSL QUIC / quictls / vendor equivalent).

Validate before deploy:

```bash
deploy/haproxy/scripts/validate-haproxy.sh deploy/haproxy/haproxy.cfg
```

```powershell
deploy/haproxy/scripts/validate-haproxy.ps1 deploy/haproxy/haproxy.cfg
```

If the config contains `quic` / `alpn h3` and `haproxy -vv` does not advertise QUIC/HTTP/3 capability, validation **fails** (`MTDS_REQUIRE_HTTP3=1`, default).

## Backend

```text
unix@/run/mtds/node.sock
```

Health check: `GET /internal/health` over UDS. Do not mark the server up until the socket exists and the check succeeds.

Connection reuse over UDS is allowed. Do **not** equate one HTTP/3 client connection with one UDS connection. Replica identity is always explicit `(tid, replica_id)` from authenticated protocol data — never the UDS fd or QUIC connection id (Node never sees QUIC ids).

## Internal headers

1. Delete client-supplied `X-MTDS-Internal-*`.
2. Set:
   - `X-MTDS-Internal-Transport` ← negotiated ALPN
   - `X-MTDS-Internal-Frontend` ← frontend name

Node strips untrusted copies as defense in depth. These headers must not authorize anything.

## Timeout classes

| ACL path | Timeout class |
|---|---|
| `/mtds/v2/mutations` | Ordinary API (~60s) |
| `/mtds/v2/sync` | Long stream (~10m) |
| `/mtds/v2/snapshot` | Very long stream (~30m) |
| `/mtds/v2/events` | Near-infinite (~24h wall); heartbeats distinguish idle vs dead |
| WebSocket Upgrade | `timeout tunnel` |

Generic 30s server timeouts must not kill healthy event streams.

## Streaming / buffering

Prefer streaming responses to clients. Avoid options that buffer an entire `/sync` or `/snapshot` body before sending. `option http-buffer-request` is for **request** headers/body when needed for ACLs — not for holding complete responses. Keep `tune.bufsize` modest. Be careful with HTTP compression on long streams (can introduce buffering/latency).

Node writes response chunks with backpressure; HAProxy forwards them on the same frontend stream (including long-lived `/events`).

## WebSocket V1 fallback

Upgrade requests (`Upgrade: websocket` + `Sec-WebSocket-Key`) are proxied to the same Node backend so discovery can advertise `mtds-websocket-v1` on the same HTTPS origin.

## Local Docker

1. `deploy/haproxy/certs/generate-dev-certs.sh`
2. `docker compose -f docker-compose.v2.yml up --build`

Ports: HAProxy A `8443` TCP+UDP, HAProxy B `9443` TCP+UDP. Shared volumes pair each HAProxy with its Node socket directory. Node does not publish public TCP.

More detail: [deploy/haproxy/README.md](../deploy/haproxy/README.md), [uds-node.md](./uds-node.md).
