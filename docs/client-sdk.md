# Client SDK (Dart)

Melos workspace packages under `packages/` and `integration/dart`.

## Packages

| Package | Role |
|---|---|
| `mtds_core` | Protocol models, identifiers, discovery selection, transport interface, config, status/diagnostics |
| `mtds_sqlite` | SQLite provisioner, CDC triggers/outbox, inbound apply, soft delete, discovery cache |
| `mtds_transport_websocket` | `WebSocketMtdsTransport`, `DualConnectionManager` |
| `mtds_drift` | Public `MtdsClient` over a Drift `GeneratedDatabase` |

App dependency is typically `mtds_drift` (re-exports core types and `SoftDeleteHelper`).

## Single writer rule

MTDS **must never open a second writable SQLite connection**.

- Pass the app’s Drift database into `MtdsClient`.
- `DriftMtdsSqlExecutor` wraps that same connection.
- All CDC, outbox, and inbound apply use `MtdsSqlExecutor.exclusiveTransaction`.

Violating this risks split `mutation_seq` allocation and corrupt CDC state.

## `MtdsClient` API

Constructor:

```dart
MtdsClient({
  required GeneratedDatabase database,
  required Uri discoveryUrl,
  required Future<String> Function() tokenProvider,
  MtdsConfig config = const MtdsConfig(),
  MtdsTransportFactory? transportFactory,
  http.Client? httpClient,
  MtdsSqlExecutor? executor,
});
```

| Member | Purpose |
|---|---|
| `start()` | Bind JWT `tid`, init store, refresh discovery, dual-connect, wait for `hello_ack`, start drain + sync timers |
| `stop()` / `dispose()` | Tear down sockets and timers |
| `status` | `Stream<MtdsStatus>` (`stopped`, `connecting`, `connected`, `syncing`, `degradedOneServer`, `offline`, `error`, …) |
| `syncNow()` | Pull each known table from its `server_cursor` |
| `retryFailedMutations()` | Requeue failed/conflict CDC rows and drain |
| `softDelete(table, key)` | Preferred delete path (sets `mtds_pending_delete`) |
| `notifyTokenRefresh()` | Call after `tokenProvider` would return a new JWT; rejects `tid` change |
| `diagnostics()` | Replica id, CDC queue depth, per-table cursors, connection flags |

Lifecycle notes:

- `tokenProvider` is invoked for discovery-backed connect and auth refresh. Claimed `tid` is sticky for the process lifetime of the client.
- Discovery refreshes periodically (default config `discoveryRefresh` = 24h; timer hourly checks expiration / epoch migration).
- Mutation drain runs every ~2s on the **active** transport.

### Config (`MtdsConfig`)

Notable knobs: `autoDiscoverTables`, `tables`, exclusion prefixes (`mtds_`, `sqlite_`), `mutationBatchSize`, `syncBatchLimit`, `enableCdcCompaction`, `clientSdkVersion`.

## Soft delete

Prefer `MtdsClient.softDelete` / `SoftDeleteHelper` over `DELETE` SQL.

1. Sets `mtds_pending_delete = 1` on the row.
2. AFTER UPDATE CDC trigger enqueues a `delete` mutation.
3. Physical purge happens only when an authoritative server delete is applied inbound under `suppress_cdc`.

Hard `DELETE` without `suppress_cdc = 1` is aborted by triggers.

## Transport and dual connections

- Default auth: `MtdsAuthMode.queryParam` → `?token=<JWT>`.
- After connect, transport always sends `hello` (with `replicaId`, `tid`, `discoveryEpoch`, `clientSdkVersion`).
- `DualConnectionManager` opens primary (+ secondary when N≥2), fails over primary errors to a live secondary, reconnects with exponential backoff, and migrates endpoints when discovery `epoch` changes.
- Messages from both sockets are multiplexed; mutations/sync send only on the **active** slot.

## Discovery usage

1. HTTP GET `discoveryUrl` (expected body matches `/.well-known/mtds_server.json`).
2. Parse `MtdsDiscoveryDocument` (array order of `servers` is significant).
3. `selectServers(tid:, servers:)` → primary/secondary via SHA-256 formulas (see [discovery.md](./discovery.md)).
4. Cache in SQLite; on fetch failure retain last known good doc.

## Local store surface (`mtds_sqlite`)

Apps rarely need this directly when using `MtdsClient`, but integration tests and custom hosts use:

- `MtdsSqliteStore` — provision, replica id, outbox, cursors, `inboundApply()`, `softDelete`
- `CdcOutbox.drainBatch` / `markSent` / `markCommitted` / `markFailed`
- `SuppressCdc` — always cleared in `finally` inside one exclusive transaction

## Identity cheat-sheet (client)

- `tid` ← JWT only
- `replica_id` ← 16-byte SQLite blob; wire UUID
- Local mutation key ← `(replica_id, mutation_seq)`
- Cursor ← `mtds_table_state.server_cursor` compared to `change.serverVersion`
