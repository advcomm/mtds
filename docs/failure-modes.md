# Failure modes

## Primary failover

**Symptom:** Primary WebSocket errors or drops while secondary is connected.

**Behavior:**

- `DualConnectionManager` promotes the secondary to the active slot.
- Status becomes `degradedOneServer` until both (or the only) assigned endpoints are healthy.
- Mutations/sync continue on the active connection; server-side durability remains Postgres-backed.
- Background reconnect attempts restore the primary slot; active slot is not automatically demoted back in current code — reconnect restores connectivity flags; prefer staying on a healthy secondary until migrate/restart if needed.

## Lost / delayed `mutation_ack`

**Symptom:** Mutation left `sent`; network drop after server COMMIT.

**Behavior:**

- Client drain may resend `sent` rows (`includeSent: true`).
- Server returns `status: "duplicate"` with the original `serverVersion`.
- Client `markCommitted` treats `committed` and `duplicate` as success.

Never infer commit from local write alone — only from ACK (or eventual own-origin echo + diagnostics).

## Offline drain

**Symptom:** No active connected transport.

**Behavior:**

- CDC continues appending to `mtds_cdc` while the app writes locally.
- Drain no-ops until a connection is active.
- On reconnect + `hello_ack`, drain and `syncNow` resume.
- Optional compaction collapses superseded pending upserts to reduce catch-up traffic.

## Crash consistency (client)

| Crash timing | Outcome |
|---|---|
| Mid app write / CDC trigger | SQLite transaction atomicity; seq + outbox row commit together or not at all |
| After send, before ACK persisted | Row remains `sent` / pending; redelivery safe |
| Mid inbound apply | Entire apply+cursor txn rolls back; `suppress_cdc` does not stick as committed `1` |
| Process kill with suppress flag in-memory | Uncommitted; init resets flag |

## Crash consistency (server)

| Crash timing | Outcome |
|---|---|
| Mid mutation txn | ROLLBACK; no ACK / no change-log row; client retries |
| After COMMIT, before WS send | Client retries → `duplicate` ACK from stored `response_payload` |
| Stuck `processing` claim | Later claim with `FOR UPDATE` may reclaim abandoned `processing` rows |

## Discovery failures

| Case | Outcome |
|---|---|
| First start, discovery HTTP fails | `DiscoveryError` — cannot start without a document |
| Later refresh fails | Retain cached servers; continue syncing |
| Expired cache but still present | May still use until refresh succeeds (depending on call path); start required a successful or cached doc |
| Epoch bump mid-session | Connection migrate to new assignment |
| Token `tid` changes on refresh | Client stops and throws `TenantBindingError`; server closes with `tenant_binding` / mismatch |

## Notification / NOTIFY gaps

LISTEN connection drop, hub process restart, or lost WS frames → missed `table_advanced`.

Clients recover via:

- Startup `syncNow`
- Explicit sync when any hint arrives with newer `throughVersion`
- Periodic operational sync (app can call `syncNow`)

## Schema / auth hard failures

- Fatal protocol `error` (e.g. auth, tenant mismatch, protocol version) closes the socket.
- `schema_mismatch` surfaces on client status; sync/mutate for that table fail until hashes align with `hello_ack.schemaHashes`.
