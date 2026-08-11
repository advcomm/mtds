# Discovery

## Document format

Served at `GET /.well-known/mtds_server.json` (standalone discovery process) or built from env via `buildDiscoveryDocument`.

```json
{
  "version": 1,
  "epoch": 1,
  "refreshAfterSeconds": 86400,
  "servers": [
    { "id": "mtds-a", "url": "ws://localhost:8081" },
    { "id": "mtds-b", "url": "ws://localhost:8082" }
  ]
}
```

| Field | Rules |
|---|---|
| `version` | Must be `1` |
| `epoch` | Non-negative integer; bump when the server set / meaning changes |
| `refreshAfterSeconds` | Positive; client treats doc as expired after `fetchedAt + refreshAfter` |
| `servers` | Non-empty; unique `id`s; `url` with `ws`/`wss`/`http`/`https` |

**Array order is protocol-significant.** Do not locally sort before hashing. Indices used in assignment are positions in this array.

Standalone defaults: `refreshAfterSeconds = 86400`, `epoch = MTDS_DISCOVERY_EPOCH`, `servers` from `MTDS_SERVERS` or a single fallback entry (`MTDS_SERVER_ID` + `MTDS_PUBLIC_WS_URL` / local port).

## Primary / secondary assignment

Implemented in `packages/mtds_core/lib/src/discovery/server_selection.dart` (server selection unit tests mirror the same formula).

Let `N = servers.length` and

```text
H = SHA256(UTF-8 bytes of tid) interpreted as an unsigned big-endian integer
```

### Primary

```text
primaryIndex = H mod N
```

### Secondary (only when N ≥ 2)

Unbiased exclusion mapping so secondary ≠ primary with uniform distribution over the other N−1 servers:

```text
secondaryCandidate = H mod (N - 1)
secondaryIndex = secondaryCandidate >= primaryIndex
               ? secondaryCandidate + 1
               : secondaryCandidate
```

When `N == 1`, secondary is omitted.

Clients open **both** sockets when a secondary exists. Mutations and sync use the **active** slot (prefer primary; failover to secondary on primary transport error).

## Client caching and refresh

1. Persist document in SQLite discovery cache with `fetchedAt`.
2. On HTTP failure, keep last known good configuration if present; fail hard only when no cache exists at first start.
3. If `epoch` changes while already connected, call `DualConnectionManager.migrate` with the new assignment (open new endpoints, switch, close old).

## Migration procedure (operators)

When adding/removing/replacing servers:

1. Deploy new nodes sharing the same Postgres (migrations applied).
2. Publish a new discovery document with:
   - Updated `servers` array (order deliberate for hash affinity),
   - **Incremented `epoch`**.
3. Clients refresh within `refreshAfterSeconds` (and at least hourly checks in `MtdsClient`), then migrate connections.
4. Drain / decommission old nodes only after traffic and discovery caches have moved past the old epoch.

Rolling URL changes for the same `id` should still bump `epoch` so clients reconnect cleanly.

## Affinity notes

- Assignment is a function of `tid` only (not `replica_id`).
- All replicas of a tenant prefer the same primary/secondary pair for a given document.
- Because both servers share Postgres, incorrect affinity is a performance concern, not a correctness partition.
