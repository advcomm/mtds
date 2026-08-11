# Multi-Tenant Data Synchronization (MTDS)

MTDS synchronizes per-tenant SQLite replicas with a shared PostgreSQL backend over dual WebSocket connections. Clients discover primary/secondary servers by hashing the JWT `tid`, push local mutations at-least-once through a CDC outbox, and pull authoritative changes via versioned change-log cursors.

## Architecture

```mermaid
flowchart TB
  subgraph Devices
    C1["Dart client<br/>Drift + SQLite + CDC outbox"]
    C2["Dart client"]
  end

  D["Discovery<br/>/.well-known/mtds_server.json"]

  subgraph Edge
    A["MTDS server A"]
    B["MTDS server B"]
  end

  PG[("PostgreSQL<br/>applied_mutation · change_seq · change_log · app tables")]

  C1 -->|HTTP| D
  C2 -->|HTTP| D
  D -.->|primary/secondary URLs| C1
  C1 <-->|WS mutations + sync| A
  C1 <-->|WS secondary| B
  C2 <-->|WS| A
  A --> PG
  B --> PG
  PG -->|LISTEN/NOTIFY wakeup| A
  PG -->|LISTEN/NOTIFY wakeup| B
```

More detail: [docs/architecture.md](docs/architecture.md).

## Monorepo layout

| Path | Description |
|---|---|
| `packages/mtds_core` | Protocol models, discovery selection, transport interface |
| `packages/mtds_sqlite` | CDC, outbox, inbound apply, soft delete |
| `packages/mtds_transport_websocket` | WebSocket transport + dual connections |
| `packages/mtds_drift` | `MtdsClient` for Drift apps |
| `server/` | Node 24+ `@mtds/server` (WS API, mutations, replication) |
| `protocol/` | JSON Schema + fixtures |
| `integration/node` | Dual-server Postgres integration tests |
| `integration/dart` | Local client scenario tests |
| `docs/` | Developer documentation |

## Identity cheat-sheet

| Name | Scope | Definition |
|---|---|---|
| `tid` | Tenant | JWT claim; binds the connection and all rows |
| `replica_id` | Device/DB | 16-byte value in SQLite; UUID on the wire |
| `(replica_id, mutation_seq)` | Local mutation | CDC outbox identity |
| `(tid, replica_id, mutation_seq)` | Server | Idempotency PK in `mtds_applied_mutation` |
| `server_version` | Global per DB | `nextval(mtds_change_seq)` → `mtds_lastupdated_ts` / change log |
| `cursor` | Per table | Client pull watermark (`server_version > cursor`) |

## Quick start

### Prerequisites

- Node.js ≥ 24, pnpm 9+
- Dart SDK ≥ 3.5
- Docker (for Postgres / full stack)

### Install

```bash
pnpm install
dart pub get
dart run melos bootstrap
cp .env.example .env   # set MTDS_JWT_SECRET at minimum
```

### Run local stack

```bash
docker compose up -d postgres
pnpm --filter @mtds/server migrate
pnpm --filter @mtds/server dev          # WS on :8081 by default
pnpm --filter @mtds/server discovery    # optional :8090 well-known doc
# or full compose:
pnpm docker:up
```

JWT must include claim `tid`. Connect with `ws://127.0.0.1:8081/?token=<jwt>`, send `hello`, then mutations / `sync_request`.

### Dart client (sketch)

```dart
final client = MtdsClient(
  database: myDriftDatabase,
  discoveryUrl: Uri.parse('http://127.0.0.1:8090/.well-known/mtds_server.json'),
  tokenProvider: () async => myJwt,
);
await client.start();
await client.softDelete('customers', {'id': customerId});
await client.syncNow();
```

Use a **single** Drift/SQLite writer for the database MTDS shares.

## Tests

```bash
# Server unit tests (no DB)
pnpm test:unit

# Dart analyze + tests
dart run melos run analyze
dart run melos run test

# Integration (Postgres required)
docker compose up -d postgres
pnpm --filter @mtds/server migrate
pnpm test:integration
```

See [docs/testing.md](docs/testing.md).

## Documentation index

- [Architecture](docs/architecture.md)
- [Protocol](docs/protocol.md)
- [Client SDK](docs/client-sdk.md)
- [Server](docs/server.md)
- [Discovery](docs/discovery.md)
- [Replication invariants](docs/replication-invariants.md)
- [Failure modes](docs/failure-modes.md)
- [Testing](docs/testing.md)
- [Threat model](docs/threat-model.md)

## License / status

Internal V1 implementation — packages are `publish_to: none`.
