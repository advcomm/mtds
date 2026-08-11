# Node MTDS over Unix Domain Socket (UDS)

In V2, the Node.js MTDS process listens primarily on a Unix domain socket. HAProxy is the public edge; Node does not need (and should not expose) a public TCP port in production.

## Why UDS

- Terminates HTTP/3 at HAProxy without requiring experimental Node QUIC.
- Keeps the trust boundary local to the host / compose network namespace.
- Allows ordinary `node:http` servers and middleware.

## Listen modes

| `MTDS_LISTEN_MODE` | Behavior |
|---|---|
| `uds` | UDS only (compose V2 / production default intent) |
| `tcp` | TCP only (dev/test convenience) |
| `both` | UDS + TCP (local mixing / migration) |

Socket path: `MTDS_UDS_PATH` (default `/run/mtds/node.sock`).

When `uds`, do **not** publish Node TCP to the host in Docker/K8s.

## Lifecycle

Startup:

1. Detect stale socket path.
2. Unlink if safe.
3. Bind `http.Server` to the UDS path.
4. `chmod 0660` (best-effort; skipped on platforms without POSIX mode bits).
5. Mark ready only after listening (HAProxy health check should fail until then).

Graceful shutdown:

1. Stop accepting.
2. Drain in-flight requests where possible (including closing `/events` with `server_draining` when configured).
3. Close server.
4. Unlink socket.

## Permissions

Recommended:

```text
path:  /run/mtds/node.sock
owner: mtds-node
group: haproxy
mode:  0660
```

- HAProxy worker must be a member of group `haproxy` (or the shared group).
- Directory `/run/mtds` should allow traversal for that group.
- Never world-writable (`0666`).
- Prefer `/run/...` over `/tmp`.

Compose V2 shares a volume (e.g. `mtds_uds_a`) between `mtds-node-a` and `haproxy-a` at `/run/mtds`.

## Mounted routes

Same Node process (when fully implemented) serves:

| Surface | Notes |
|---|---|
| `GET /internal/health` | HAProxy check — process + DB |
| `GET /healthz`, `GET /metrics` | Ops / compatibility |
| `/mtds/v2/*` | V2 HTTP API |
| WebSocket upgrade | V1 fallback on same listener |

## Trust boundary

- Final JWT validation stays in Node.
- Strip any inbound `X-MTDS-Internal-*` from untrusted peers; accept HAProxy-injected values for **diagnostics only**.
- Never treat UDS connection identity as `replica_id` or session id.
- Never trust client-supplied `tid`.

## Bidirectional traffic (important)

```text
Client GET /mtds/v2/events
  → HAProxy (HTTP/3)
  → Node over UDS (same HTTP transaction stays open)
  ← Node writes NDJSON frames on the response
  ← HAProxy maps bytes back to the client stream
```

There is **no** Node→HAProxy outbound reverse socket. Notification delivery is the response body of the events request.

## Related

- [haproxy-http3.md](./haproxy-http3.md)
- [v2-http3-architecture.md](./v2-http3-architecture.md)
- [deploy/haproxy/README.md](../deploy/haproxy/README.md)
