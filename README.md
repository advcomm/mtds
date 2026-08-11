# Multi-Tenant Data Synchronization (MTDS)

MTDS synchronizes per-tenant SQLite replicas with a shared PostgreSQL backend. **V1** uses dual WebSocket connections. **V2** prefers HTTP/3 (via HAProxy) with HTTP/2 and WebSocket fallbacks, while preserving the same replication identities and idempotency model.

## Architecture (V2 preferred)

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

HTTP/3 exists only on the Dart↔HAProxy leg. Node speaks ordinary HTTP over a Unix domain socket. Details: [docs/v2-http3-architecture.md](docs/v2-http3-architecture.md).

## Monorepo layout

| Path | Description |
|---|---|
| `packages/mtds_core` | Protocol models, discovery, transport + session abstractions |
| `packages/mtds_sqlite` | CDC, outbox, inbound apply, soft delete |
| `packages/mtds_transport_websocket` | WebSocket V1 transport + dual connections + session adapter |
| `packages/mtds_transport_http3` | HTTP/3 (preferred) + HTTP/2 session transport + fallback chain |
| `packages/mtds_drift` | `MtdsClient` for Drift apps |
| `server/` | Node 24+ `@mtds/server` (HTTP V2 over UDS + WS V1) |
| `deploy/haproxy/` | HAProxy HTTP/3 + UDS backend configs and validators |
| `protocol/` | JSON Schema + fixtures |
| `integration/node` | Dual-server Postgres integration tests (WS + HTTP V2) |
| `integration/dart` | Local client scenario tests |
| `docs/` | Developer documentation |

## Identity cheat-sheet

| Name | Scope | Definition |
|---|---|---|
| `tid` | Tenant | JWT claim; binds the connection and all rows |
| `replica_id` | Device/DB | 16-byte value in SQLite; UUID on the wire (`device_id`) |
| `(replica_id, mutation_seq)` | Local mutation | CDC outbox identity (`op_id`) |
| `(tid, replica_id, mutation_seq)` | Server | Idempotency PK in `mtds_applied_mutation` |
| `mtds_lastupdated_ts` | Row | Authoritative modification stamp / LWW — **not** a v3 cursor |
| `server_version` | Global per DB | `nextval(mtds_change_seq)` used by v2 change log |
| `cursor` (v2) | Per table | Integer watermark (`server_version > cursor`) |
| `mtds_cursor` (v3) | Per subscription | Opaque `mtds3.…` token through authoritative commit stream |
| `commit_seq` / `generation` | Server stream | Internal ordering + continuous history identity |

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

### Run local stack (V1 WebSocket)

```bash
docker compose up -d postgres
pnpm --filter @mtds/server migrate
pnpm --filter @mtds/server dev          # WS + HTTP V2 on :8081 by default
pnpm --filter @mtds/server discovery    # optional :8090 well-known doc
# or full V1 compose:
pnpm docker:up
```

### Run local stack (V2 HTTP/3 + UDS)

```bash
# Generate self-signed certs once
bash deploy/haproxy/certs/generate-dev-certs.sh

docker compose -f docker-compose.v2.yml up --build
# HAProxy A :8443 TCP+UDP, HAProxy B :9443, discovery :8090
# Node listens only on UDS — no public TCP
```

Validate HAProxy QUIC build / config: `bash deploy/haproxy/scripts/validate-haproxy.sh deploy/haproxy/haproxy.dev.cfg`

JWT must include claim `tid`. V2 clients use `Authorization: Bearer` + `X-MTDS-Protocol: 2` against `/mtds/v2/*`.

### Dart client (sketch)

```dart
// Default remains WebSocket V1:
final client = MtdsClient(
  database: myDriftDatabase,
  discoveryUrl: Uri.parse('http://127.0.0.1:8090/.well-known/mtds_server.json'),
  tokenProvider: () async => myJwt,
);

// Prefer HTTP/3→HTTP/2→WS via session transport:
final httpClient = MtdsClient(
  database: myDriftDatabase,
  discoveryUrl: Uri.parse('http://127.0.0.1:8090/.well-known/mtds_server.json'),
  tokenProvider: () async => myJwt,
  useHttpTransport: true,
);
```

Use a **single** Drift/SQLite writer for the database MTDS shares.

## Tests

```bash
# Server unit tests (no DB)
pnpm test:unit

# Dart analyze + tests
dart run melos run analyze
dart run melos run test

# Integration (Postgres required) — includes WS V1 + HTTP V2
docker compose up -d postgres
pnpm --filter @mtds/server migrate
pnpm test:integration
```

See [docs/testing.md](docs/testing.md).

## Documentation index

- [Architecture (V1)](docs/architecture.md)
- [V2 HTTP/3 architecture](docs/v2-http3-architecture.md)
- [V2 HTTP API](docs/v2-http-api.md)
- [V3 replication cursor](docs/v3-replication-cursor.md)
- [V3 state machine](docs/v3-state-machine.md)
- [V3 sequence diagrams](docs/v3-sequences.md)
- [HAProxy HTTP/3](docs/haproxy-http3.md)
- [UDS Node listener](docs/uds-node.md)
- [V2 failover](docs/v2-failover.md)
- [V2 transport fallback](docs/v2-transport-fallback.md)
- [Protocol](docs/protocol.md)
- [Client SDK](docs/client-sdk.md)
- [Server](docs/server.md)
- [Discovery](docs/discovery.md)
- [Replication invariants](docs/replication-invariants.md)
- [Failure modes](docs/failure-modes.md)
- [Testing](docs/testing.md)
- [V2 acceptance checklist](docs/v2-acceptance.md)
- [Threat model](docs/threat-model.md)

## License / status

Internal V1 + V2 + V3 cursor replication implementation — packages are `publish_to: none`.
