# MTDS HAProxy (HTTP/3 edge)

HAProxy terminates the client-facing TLS session (HTTP/3 over QUIC on UDP, HTTP/2 and HTTP/1.1 on TCP) and proxies ordinary HTTP to the Node MTDS process over a Unix domain socket (UDS).

```text
Dart  -- HTTP/3 / HTTP/2 / HTTP/1.1 -->  HAProxy  -- HTTP/UDS -->  Node
```

Node does **not** speak HTTP/3. Notifications flow as bytes on the open `GET /mtds/v2/events` response — there is no reverse Node→HAProxy channel.

## Files

| Path | Purpose |
|---|---|
| `haproxy.cfg` | Production-oriented template (`:443` / `quic4@:443`) |
| `haproxy.dev.cfg` | Docker / local node A (`:8443` / `quic4@:8443`) |
| `haproxy.dev-b.cfg` | Docker / local node B (`:9443` / `quic4@:9443`) |
| `scripts/validate-haproxy.sh` | Linux/macOS syntax + QUIC build check |
| `scripts/validate-haproxy.ps1` | Windows equivalent |
| `certs/` | Dev TLS material (gitignored PEM; see generator) |

## QUIC / OpenSSL build requirement

HTTP/3 requires an HAProxy binary compiled with QUIC support and linked to a QUIC-capable TLS library (OpenSSL QUIC / quictls / vendor equivalent).

Before deploy:

```bash
# Linux/macOS
./scripts/validate-haproxy.sh ./haproxy.cfg
./scripts/validate-haproxy.sh ./haproxy.dev.cfg
./scripts/validate-haproxy.sh ./haproxy.dev-b.cfg

# Optional: skip HTTP/3 capability gate (experiments only)
MTDS_REQUIRE_HTTP3=0 ./scripts/validate-haproxy.sh ./haproxy.cfg
```

```powershell
.\scripts\validate-haproxy.ps1 .\haproxy.cfg
.\scripts\validate-haproxy.ps1 .\haproxy.dev.cfg
.\scripts\validate-haproxy.ps1 .\haproxy.dev-b.cfg
```

The validator runs `haproxy -c -f …` and inspects `haproxy -vv`. It **fails** when the config expects `quic` / `alpn h3` but the binary does not advertise QUIC / OpenSSL QUIC / HTTP/3.

Docs: [haproxy-http3.md](../../docs/haproxy-http3.md).

## UDS permissions

Recommended production layout:

```text
path:  /run/mtds/node.sock
owner: mtds-node
group: haproxy
mode:  0660
```

- Node binds the socket after startup (and removes stale paths on boot / unlink on shutdown).
- HAProxy must run as a user in group `haproxy` (or share the group with the socket).
- Do **not** use mode `0666` / world-writable sockets.
- Prefer `/run/mtds/...` over `/tmp`.

Directory containing the socket should be traversable by HAProxy (typically `0750` root:haproxy or equivalent with the Node user owning the dir).

See [uds-node.md](../../docs/uds-node.md).

## Trusted internal headers

Frontend strips all client-supplied `X-MTDS-Internal-*` headers, then injects:

| Header | Meaning |
|---|---|
| `X-MTDS-Internal-Transport` | Negotiated ALPN (`h3`, `h2`, `http/1.1`, …) |
| `X-MTDS-Internal-Frontend` | Frontend name |

Node may log these for diagnostics. They are **never** authorization — JWT `tid` remains the sole tenant authority. Node must also strip untrusted copies if it accepts non-HAProxy traffic in `tcp`/`both` listen modes.

## Timeout classes

| Path | Class |
|---|---|
| `/mtds/v2/mutations` | Ordinary (~60s) |
| `/mtds/v2/sync` | Long streaming (~10m) |
| `/mtds/v2/snapshot` | Very long streaming (~30m) |
| `/mtds/v2/events` | Near-infinite; rely on heartbeats |
| WebSocket Upgrade (V1) | `timeout tunnel` |

Do not buffer entire `/sync` / `/snapshot` / `/events` responses. Config prefers streaming (`tune.bufsize`, cautious `option http-buffer-request` for requests only).

## Dev certificates

```bash
./certs/generate-dev-certs.sh
```

Produces `certs/mtds.pem` (certificate + private key concatenated) for local Docker. Do not use these PEMs in production.

## Docker Compose V2

```bash
# Generate certs first
./certs/generate-dev-certs.sh

docker compose -f docker-compose.v2.yml up --build
```

See root `docker-compose.v2.yml`. Existing `docker-compose.yml` remains the V1 WebSocket stack.
