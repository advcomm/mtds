# MTDS Wire Protocol

All frames are UTF-8 JSON text over WebSocket. Binary frames are rejected. Schemas live in `protocol/schemas/`. Protocol version is `1`.

## Connection and auth

1. Client opens `ws(s)://host:port/?token=<JWT>` (also accepts `access_token`).
2. Server verifies HS256 JWT (`tid` required; issuer/audience from env).
3. Client sends `hello`.
4. Server replies `hello_ack` with `schemaHashes` and `capabilities`.
5. Token refresh: client sends `auth_refresh` with a new JWT. Changing `tid` is a fatal `tenant_binding` / client `TenantBindingError`.

Auth can alternatively start with `auth_refresh` before `hello` when no query token is present (`MtdsAuthMode.helloMessage` on the Dart side).

### Field naming

- Replication cursor field is always **`cursor`** (not `afterVersion`).
- Dart models may accept legacy `afterVersion` on decode for compatibility; wire encode uses `cursor`.

## Delivery models

| Channel | Semantics | Notes |
|---|---|---|
| Mutations | **At-least-once** | Client may resend `sent` outbox rows. Server idempotency key `(tid, replica_id, mutation_seq)` makes redelivery safe. |
| Notifications (`table_advanced`) | **Hints only** | May be dropped, duplicated, or delayed. Clients must pull via `sync_request`; never treat notify as authoritative data. |
| Replication pull / snapshot | **At-least-once** | Clients re-pull from `cursor`. Apply is idempotent via `server_version` checks (`incoming <= local` → ignore). |

`mutation_ack` is sent **only after** the mutation transaction commits (or loads a completed duplicate ACK).

## Client → server messages

### `hello`

| Field | Type | Required |
|---|---|---|
| `type` | `"hello"` | yes |
| `protocolVersion` | integer ≥ 1 | yes |
| `replicaId` | UUID string | yes |
| `tid` | string | optional (must match JWT if present) |
| `discoveryEpoch` | integer ≥ 0 | optional |
| `clientSdkVersion` | string | optional |

### `auth_refresh`

| Field | Type | Required |
|---|---|---|
| `type` | `"auth_refresh"` | yes |
| `token` | string | yes |

### `mutation`

| Field | Type | Required |
|---|---|---|
| `type` | `"mutation"` | yes |
| `replicaId` | UUID | yes (must match hello) |
| `mutationSeq` | integer ≥ 1 | yes |
| `table` | string | yes |
| `operation` | `"upsert"` \| `"delete"` | yes |
| `key` | object (non-empty) | yes |
| `baseVersion` | integer ≥ 0 | yes |
| `payload` | object \| null | optional (`upsert` requires object) |
| `schemaHash` | string | optional (server allowlist check) |

### `sync_request`

| Field | Type | Required |
|---|---|---|
| `type` | `"sync_request"` | yes |
| `table` | string | yes |
| `cursor` | integer ≥ 0 | yes — pull `server_version > cursor` |
| `schemaHash` | string | optional |

Server batch size comes from `MTDS_SYNC_BATCH_SIZE` (hello_ack capability), not from a client `limit` field in the JSON schema. The Dart client may send an optional `limit`; the server validator strips unknown keys.

### `snapshot_request`

| Field | Type | Required |
|---|---|---|
| `type` | `"snapshot_request"` | yes |
| `table` | string | yes |
| `schemaHash` | string | optional |

### `ping`

| Field | Type | Required |
|---|---|---|
| `type` | `"ping"` | yes |
| `nonce` | string | optional |

## Server → client messages

### `hello_ack`

| Field | Type | Required |
|---|---|---|
| `type` | `"hello_ack"` | yes |
| `protocolVersion` | integer | yes |
| `serverId` | string | yes |
| `tid` | string | yes |
| `schemaHashes` | `{ [table]: hash }` | yes — authoritative allowlist |
| `capabilities` | object | yes |

`capabilities`:

- `syncBatchSize`
- `snapshotBatchSize`
- `maxMessageBytes`

### `mutation_ack`

| Field | Type | Required |
|---|---|---|
| `type` | `"mutation_ack"` | yes |
| `replicaId` | UUID | yes |
| `mutationSeq` | integer | yes |
| `status` | `"committed"` \| `"duplicate"` \| `"rejected"` \| `"conflict"` | yes |
| `serverVersion` | integer ≥ 1 | optional |
| `row` | object \| null | optional |
| `code` | string | optional |
| `message` | string | optional |

### `table_advanced`

| Field | Type | Required |
|---|---|---|
| `type` | `"table_advanced"` | yes |
| `table` | string | yes |
| `throughVersion` | integer ≥ 1 | yes |

Hint that change log for `table` advanced; client should sync if `throughVersion > local cursor`.

### `change`

| Field | Type | Required |
|---|---|---|
| `type` | `"change"` | yes |
| `table` | string | yes |
| `operation` | `"upsert"` \| `"delete"` | yes |
| `key` | object | yes |
| `serverVersion` | integer ≥ 1 | yes |
| `originReplicaId` | UUID \| null | optional |
| `originMutationSeq` | integer \| null | optional |
| `row` | object \| null | optional |
| `schemaHash` | string | optional |

### `change_batch`

| Field | Type | Required |
|---|---|---|
| `type` | `"change_batch"` | yes |
| `table` | string | yes |
| `changes` | `change[]` | yes |

### `sync_complete`

| Field | Type | Required |
|---|---|---|
| `type` | `"sync_complete"` | yes |
| `table` | string | yes |
| `cursor` | integer ≥ 0 | yes — new client cursor after this pull |

### Snapshot stream

1. `snapshot_begin` — `{ table, cursor }`
2. zero or more `snapshot_batch` — `{ table, rows }`
3. `snapshot_end` — `{ table, cursor }`

`cursor` is the max change-log version captured with the snapshot.

### `error`

| Field | Type | Required |
|---|---|---|
| `type` | `"error"` | yes |
| `code` | string | yes |
| `message` | string | yes |
| `fatal` | boolean | optional |

Common codes: `auth_failed`, `unauthorized`, `tenant_mismatch`, `tenant_binding`, `protocol_version`, `schema_mismatch`, `invalid_message`, `replica_mismatch`.

### `pong`

Mirrors optional `nonce` from `ping`.

## Fixtures

Example payloads: `protocol/fixtures/` (`hello.json`, `mutation_upsert.json`, `mutation_ack.json`, `change.json`, `discovery.json`).
