# MTDS V2 HTTP API

Session-oriented HTTP API used by `mtds-http3-v2` and `mtds-http2-v2`. Semantics preserve V1 replication (idempotency, cursors, LWW/remove-wins). Framing differs: HTTP requests/responses replace WebSocket JSON frames.

Base path: `/mtds/v2`.

## Common headers

| Header | Required | Notes |
|---|---|---|
| `Authorization: Bearer <JWT>` | yes | JWT validated by Node; `tid` from claims only |
| `X-MTDS-Protocol: 2` | yes | Protocol major |
| `X-MTDS-Replica-ID` | yes (session APIs) | Must match authenticated replica |
| `Accept` | recommended | Prefer V2 media types below |
| `Content-Type` | body APIs | `application/vnd.mtds.v2+json` |

HAProxy may inject (after stripping client copies):

- `X-MTDS-Internal-Transport` — ALPN (`h3` / `h2` / …)
- `X-MTDS-Internal-Frontend` — frontend name

Internal headers are **diagnostics only**, never authorization.

## Media types

| Type | Use |
|---|---|
| `application/vnd.mtds.v2+json` | Single JSON request/response bodies |
| `application/vnd.mtds.v2+ndjson` | Streaming responses (one JSON object per line) |

Streaming endpoints (`/events`, `/sync`, `/snapshot`) use NDJSON. A future binary frame format may replace NDJSON without changing path semantics.

## Endpoints

### `GET /mtds/v2/events`

Long-lived NDJSON notification stream. Remains open; Node writes frames; HAProxy forwards on the same HTTP transaction (no reverse channel).

**Example frames:**

```ndjson
{"type":"table_advanced","table":"customers","throughVersion":1001}
{"type":"database_advanced","throughVersion":1003}
{"type":"heartbeat","serverVersion":1003}
{"type":"token_expiring","expiresAt":"2026-08-11T12:00:00.000Z"}
{"type":"server_draining","deadline":"2026-08-11T12:05:00.000Z"}
{"type":"discovery_stale","epoch":84}
{"type":"error","code":"AUTH_EXPIRED","retryable":true,"message":"..."}
```

| Event | Meaning |
|---|---|
| `table_advanced` | Hint that change log for `table` advanced through `throughVersion` |
| `database_advanced` | Optional cross-table high-water hint |
| `heartbeat` | Liveness + optional authoritative high-water; does **not** advance table cursors |
| `token_expiring` | Client should open a replacement authenticated `/events` stream |
| `server_draining` | Prefer secondary; finish gracefully |
| `discovery_stale` | Refresh discovery / migrate |
| `error` | Terminal stream error frame (see below) |

Notifications are **not durable**. Clients must pull via `/sync` or `/snapshot`.

Default heartbeat interval: `MTDS_EVENT_HEARTBEAT_SECONDS` (30).

---

### `POST /mtds/v2/mutations`

Batch apply consecutive pending mutations for one replica. Ordered; server processes in `mutationSeq` order.

**Request** (`application/vnd.mtds.v2+json`):

```json
{
  "replicaId": "...",
  "fromMutationSeq": 100,
  "mutations": [
    {
      "mutationSeq": 100,
      "table": "customers",
      "operation": "upsert",
      "baseVersion": 500,
      "key": { "id": "abc" },
      "payload": { "id": "abc", "name": "Alice" },
      "schemaHash": "..."
    }
  ]
}
```

**Response:**

```json
{
  "results": [
    {
      "mutationSeq": 100,
      "status": "committed",
      "serverVersion": 601
    }
  ]
}
```

`status` values match V1 ACKs: `committed` | `duplicate` | `rejected` | `conflict`.

Idempotency key remains `(tid, replica_id, mutation_seq)` in PostgreSQL. Retried POSTs (including after lost HTTP responses) return the stored authoritative result — never double-apply.

---

### `GET /mtds/v2/mutations/:replicaId/:mutationSeq`

Authoritative mutation status for the JWT tenant.

```json
{
  "status": "committed",
  "serverVersion": 12345
}
```

Used for reconciliation when ACKs are lost or disagree.

---

### `GET /mtds/v2/sync/:table?after=<cursor>&limit=<N>`

Stream NDJSON change frames then `sync_complete`. `after` is exclusive (`server_version > cursor`).

```ndjson
{"type":"change","table":"customers","operation":"upsert","key":{"id":"abc"},"serverVersion":1001,"originReplicaId":"...","originMutationSeq":10,"row":{...}}
{"type":"change","table":"customers","operation":"delete","key":{"id":"def"},"serverVersion":1002}
{"type":"sync_complete","table":"customers","cursor":1010}
```

Do not treat notifications as data. Restart interrupted syncs from the last **committed local** cursor.

---

### `GET /mtds/v2/snapshot/:table`

Streaming bootstrap sequence:

```ndjson
{"type":"snapshot_begin","table":"customers","snapshot_id":"...","snapshot_cursor":5000}
{"type":"snapshot_batch","table":"customers","snapshot_id":"...","chunk_index":0,"rows":[...]}
{"type":"snapshot_end","table":"customers","snapshot_id":"...","snapshot_cursor":5000}
```

After snapshot, client pulls changes with `after=snapshot_cursor` so commits during transfer are not missed. `snapshot_id` / `chunk_index` are groundwork for future resume (V2 may restart from scratch on failure).

---

### `GET /mtds/v2/schema`

Allowlisted tables and authoritative schema hashes (V1 `hello_ack.schemaHashes` equivalent).

---

### `GET /mtds/v2/status`

Process / readiness-oriented status for the node (draining flag, server id, optional high-water diagnostics). Not a substitute for `/internal/health` (HAProxy check).

---

### `POST /mtds/v2/replica/heartbeat`

Optional liveness / last-seen groundwork for the authenticated replica.

### `POST /mtds/v2/replica/retire`

Mark replica retired (cleanup / operational groundwork).

---

### Internal (HAProxy / ops only)

| Path | Purpose |
|---|---|
| `GET /internal/health` | Backend health check over UDS (process + DB) |
| `GET /healthz` | Compatibility health |
| `GET /metrics` | In-process counters |

## HTTP status codes

Used when the response has **not** started streaming:

| Status | Meaning |
|---|---|
| `200` | Success |
| `400` | Invalid protocol input |
| `401` | Missing / invalid / expired JWT |
| `403` | Unauthorized table / action |
| `404` | Unknown resource / table |
| `409` | Conflict / schema incompatibility |
| `413` | Payload too large |
| `429` | Throttled |
| `503` | Temporary backend / server failure |

Structured error body:

```json
{
  "error": {
    "code": "SCHEMA_MISMATCH",
    "message": "...",
    "retryable": false
  }
}
```

## Stream error frames

Once an NDJSON body has started (`/events`, `/sync`, `/snapshot`), HTTP status can no longer be replaced. Terminal errors are emitted as frames:

```json
{
  "type": "error",
  "code": "AUTH_EXPIRED",
  "retryable": true,
  "message": "..."
}
```

Then the stream is closed. Clients treat stream `error` like a transport/session failure for that request path and retry according to `retryable` + failover policy.

| Occurrence | Form |
|---|---|
| Before first body byte | HTTP status + JSON `error` object |
| After streaming started | NDJSON `{"type":"error",...}` then close |

## WebSocket V1

When discovery falls back to `mtds-websocket-v1`, clients use the V1 WebSocket protocol on the same origin HAProxy terminates (Upgrade). See [protocol.md](./protocol.md). V1 message types are unchanged; do not add V2-only semantics exclusively to WebSocket.
