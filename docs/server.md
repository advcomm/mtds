# MTDS Server (Node)

Package `@mtds/server` under `server/`. Requires **Node ≥ 24**. Entry: `src/index.ts`.

## Modules

| Path | Responsibility |
|---|---|
| `src/config/env.ts` | Zod-validated `MTDS_*` environment |
| `src/auth/jwt.ts` | HS256 verify / test signing (`tid` required) |
| `src/websocket/server.ts` | HTTP `/healthz`, `/metrics` + WebSocket upgrade; token from `?token=` or `?access_token=` |
| `src/websocket/connection.ts` | Per-socket state machine, hello, mutations, sync, snapshot, ping |
| `src/mutation/processor.ts` | Apply upsert/delete, allocate version, write change log; ACK after COMMIT |
| `src/mutation/idempotency.ts` | Claim/complete `(tenant_id, replica_id, mutation_seq)` |
| `src/conflict/lww.ts` | `lww_remove_wins` policy |
| `src/replication/change_log.ts` | Insert into `mtds_change_log` |
| `src/replication/pull.ts` | Delta pull `server_version > cursor` |
| `src/replication/snapshot.ts` | Consistent snapshot + cursor in a READ ONLY txn |
| `src/notification/hub.ts` | In-process `table_advanced` fan-out to sockets for a tenant |
| `src/notification/listen.ts` | Dedicated PG connection: `LISTEN mtds_change` |
| `src/schema/registry.ts` | Allowlisted tables + SHA-256 schema hashes |
| `src/postgres/pool.ts` | `pg` pool + `withTransaction` |
| `src/postgres/migrate.ts` | Ordered SQL migrations from `migrations/` |
| `src/discovery/document.ts` | Build discovery JSON from env |
| `src/discovery-standalone.ts` | HTTP discovery-only process |

## Environment variables

| Variable | Default | Description |
|---|---|---|
| `MTDS_SERVER_ID` | `mtds-local` | Opaque server id returned in `hello_ack` |
| `MTDS_PORT` | `8081` | WebSocket/HTTP listen port |
| `MTDS_DATABASE_URL` | `postgres://mtds:mtds@127.0.0.1:5432/mtds` | Postgres connection string |
| `MTDS_JWT_SECRET` | **required** (min 8) | HS256 shared secret |
| `MTDS_JWT_ISSUER` | `mtds-test` | Expected JWT `iss` |
| `MTDS_JWT_AUDIENCE` | `mtds` | Expected JWT `aud` |
| `MTDS_PUBLIC_WS_URL` | optional | Advertised URL for discovery fallback |
| `MTDS_ALLOW_INSECURE_WS` | `false` | Document/ops flag for non-TLS local/dev |
| `MTDS_MAX_MESSAGE_BYTES` | `1048576` | Max inbound/outbound JSON size |
| `MTDS_SYNC_BATCH_SIZE` | `100` | Rows per change batch |
| `MTDS_SNAPSHOT_BATCH_SIZE` | `100` | Rows per snapshot batch |
| `MTDS_DISCOVERY_PORT` | `8090` | Standalone discovery listen port |
| `MTDS_DISCOVERY_EPOCH` | `1` | Discovery document epoch |
| `MTDS_SERVERS` | optional | JSON array `[{"id","url"},…]` for discovery |
| `MTDS_LOG_LEVEL` | `info` | `debug` \| `info` \| `warn` \| `error` |

Copy [`.env.example`](../.env.example) as a starting point. Do not commit real secrets.

## Migrations

Directory: `server/migrations/`. Applied by `pnpm --filter @mtds/server migrate` (or on server boot).

| File | Contents |
|---|---|
| `001_core.sql` | `mtds_change_seq`, `mtds_applied_mutation`, `mtds_change_log`, `mtds_table_schema`, migration bookkeeping, `NOTIFY` trigger on change log |
| `002_app_tables.sql` | Demo/integration tables: `customers`, `orders`, `order_items` with `mtds_lastupdated_ts` / `mtds_deleted_at` |

V1 allowlist matches those three app tables (`schema/registry.ts`).

## Dual instances sharing Postgres

Docker Compose runs `mtds-server-a` and `mtds-server-b` against one Postgres. Correctness properties:

- All durable state is in Postgres — either instance can accept mutations / serve sync for any tenant.
- Idempotency PK `(tenant_id, replica_id, mutation_seq)` prevents double-apply when the same mutation hits both nodes.
- `mtds_change_seq` is shared; versions are globally unique for a database.
- Each process has its **own** `NotificationHub` and `LISTEN` connection. NOTIFY wakes every listening server; each fans out only to **its** connected sockets.

Clients still prefer hashed primary/secondary for load preference and failover, but both nodes remain fully functional writers.

## LISTEN / NOTIFY is wakeup only

Trigger `mtds_change_log_notify` emits:

```json
{ "tenant_id", "table_name", "server_version" }
```

on channel `mtds_change`. The listener calls `hub.notifyTableAdvanced(...)`, which sends `table_advanced` over WebSockets.

**Never** treat these payloads as a durable replication log. Clients must call `sync_request` (or snapshot) to read `mtds_change_log`. Missed notifications are recovered by periodic/client-initiated sync and cursor advancement.

## HTTP endpoints

- `GET /healthz` → `{ ok, serverId }`
- `GET /metrics` → in-process counters snapshot

Discovery standalone:

- `GET /.well-known/mtds_server.json`
- `GET /healthz`

## Scripts

```bash
pnpm --filter @mtds/server typecheck
pnpm --filter @mtds/server test:unit
pnpm --filter @mtds/server migrate
pnpm --filter @mtds/server dev
pnpm --filter @mtds/server discovery
```
