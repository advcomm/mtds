# Testing

## Prerequisites

- Node.js **≥ 24** and **pnpm** (see root `packageManager`)
- Dart SDK **≥ 3.5** and `dart pub global activate melos` (or use `dart run melos`)
- Docker (optional locally; required for compose / CI Postgres)

## Install

```bash
# Node workspace
pnpm install

# Dart workspace
dart pub get
dart run melos bootstrap
# or: melos bootstrap
```

## Unit tests

### Server (Node)

```bash
pnpm --filter @mtds/server typecheck
pnpm --filter @mtds/server test:unit
# equivalent root script:
pnpm test:unit
```

Covers JWT, validation, conflict policy, mutation idempotency helpers, server selection, etc. No Postgres required.

### Dart packages

```bash
dart run melos run analyze
dart run melos run test
```

Packages include `mtds_core`, `mtds_sqlite`, `mtds_drift`, `mtds_transport_websocket`, `mtds_transport_http3`, and `integration/dart` local harness tests.

## Docker Compose

### V1 (WebSocket public TCP)

```bash
pnpm docker:up
# postgres :5432, servers :8081/:8082, discovery :8090
pnpm --filter @mtds/server migrate
pnpm docker:down
```

### V2 (HTTP/3 via HAProxy, Node on UDS only)

```bash
bash deploy/haproxy/certs/generate-dev-certs.sh
pnpm docker:v2:up
# HAProxy A :8443 (TCP+UDP), HAProxy B :9443, discovery :8090
# Node A/B do not publish TCP — clients must use HAProxy
pnpm docker:v2:down
```

Validate QUIC-capable HAProxy:

```bash
bash deploy/haproxy/scripts/validate-haproxy.sh deploy/haproxy/haproxy.dev.cfg
```

Compose wires two MTDS servers + discovery against one Postgres. JWT and DB credentials match `.env.example`.

## Node integration tests

Require a reachable Postgres at `MTDS_DATABASE_URL` (default `postgres://mtds:mtds@127.0.0.1:5432/mtds`).

```bash
# Start DB only if needed:
docker compose up -d postgres

pnpm --filter @mtds/server migrate
pnpm --filter @mtds/integration test
# or:
pnpm test:integration
```

The harness (`integration/node/src/harness.ts`) spawns server processes on TCP (`MTDS_LISTEN_MODE=tcp`) and runs:

| Suite | What it asserts |
|---|---|
| WS V1 acceptance | Commit+ACK, dual-server idempotency, tenant isolation, snapshot+delta, remove-wins |
| HTTP V2 (`v2_http.test.ts`) | JWT 401, spoofed internal headers ignored, mutation batch+status, cross-node idempotency, NDJSON sync/snapshot/events, 413 oversized, table injection rejected, `/internal/health`, schema |
| Performance baselines | Soft ceiling + logged `small_mutation_ms` |

Full HAProxy HTTP/3 ↔ UDS failover scenarios are exercised via `docker-compose.v2.yml` (see [docs/v2-failover.md](v2-failover.md) and acceptance checklist in [docs/v2-http3-architecture.md](v2-http3-architecture.md)).

### Acceptance scenarios covered (WS V1)

| Scenario | What it asserts |
|---|---|
| Commit + ACK after durable write | Customer row + change log exist; ACK `committed` with `serverVersion` |
| Dual-server idempotency | Same mutation to A and B → committed+duplicate, single apply |
| Tenant isolation | Sync/writes scoped by `tid`; shared replica ids do not collide across tenants |
| Handshake tid mismatch | `error.code = tenant_mismatch` |
| Snapshot then delta | `snapshot_begin` → batches → `snapshot_end`, then empty delta from that cursor |
| Remove-wins | Delete commits; stale upsert returns `conflict` |

## Dart local scenarios

```bash
cd integration/dart && dart test
# or via melos run test
```

In-memory/local harness without network: CDC ordering, soft-delete + echo purge, discovery cache + selection.

## Root convenience scripts

```bash
pnpm ci          # lint + typecheck + server unit tests
pnpm lint
pnpm typecheck
pnpm test:unit
pnpm test:integration
```

## CI

See `.github/workflows/ci.yml`: installs pnpm + Dart, runs Node typecheck/unit tests, Melos analyze/test, then Postgres service + migrate + integration tests.
