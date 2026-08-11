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

Packages include `mtds_core`, `mtds_sqlite`, `mtds_drift`, `mtds_transport_websocket`, and `integration/dart` local harness tests.

## Docker Compose

```bash
pnpm docker:up
# postgres :5432, servers :8081/:8082, discovery :8090
pnpm --filter @mtds/server migrate
pnpm docker:down
```

Compose wires two MTDS servers + discovery against one Postgres (`docker-compose.yml`). JWT and DB credentials match `.env.example`.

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

The harness (`integration/node/src/harness.ts`) spawns two server processes (`MTDS_TEST_PORT_A` / `B`, defaults 18081/18082), migrates, and runs acceptance scenarios.

### Acceptance scenarios covered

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
