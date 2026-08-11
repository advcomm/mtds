# MTDS v3 — Causal Metadata & Field-Level CRDT Semantics

Normative specification for causal metadata and field-level conflict policies.

**Cursor and CRDT are separate:**

| Concept | Role |
|---|---|
| `mtds_cursor` | Opaque replication progress token |
| `mtds_LastModifiedTS` / `mtds_lastupdated_ts` | Authoritative row modification stamp |
| `op_id` | Immutable operation identity / dedup |
| `device_seq` | Per-device monotonic order |
| `commit_seq` | Authoritative server replication order |
| HLC + causal context | Happens-before / concurrency |
| conflict policy | Deterministic merge / validation rule |

Never use cursor ordering, commit arrival order, or `mtds_LastModifiedTS` alone as the definition of causal order for CRDT winners.

---

## 1. Hybrid Logical Clock (HLC)

### Encoding

```json
{
  "hlc": {
    "physicalNs": "1786474028123456789",
    "logical": 7
  }
}
```

`physicalNs` is a **decimal string** (nanoseconds since Unix epoch). JSON numbers cannot safely represent ns timestamps.

### Client behavior

```
local_hlc = tick(local_hlc, local_wall_clock)
```

On receive of remote op with `remote_hlc`:

```
local_hlc = merge(local_hlc, remote_hlc, local_wall_clock)
```

Persist `{physicalNs, logical}` with device replication metadata so restarts never move backward.

### Server behavior

```
server_hlc = merge(server_hlc, client_hlc_capped, authoritative_server_clock)
```

Do **not** copy the client HLC into the authoritative stream.

### Clock-skew bounding

Configurable `MTDS_HLC_MAX_SKEW_NS` (default 5 minutes).

If `client.physicalNs > server_wall + maxSkew`:

1. Cap physical to `server_wall + maxSkew`
2. Merge with capped value (logical progresses via merge rules)
3. Increment `hlcSkewEvents` metric

### Algorithms

**tick(local, wall):**

- if `wall > local.physical` → `{physical: wall, logical: 0}`
- else → `{physical: local.physical, logical: local.logical + 1}`

**merge(local, remote, wall):**

- `maxP = max(local.physical, remote.physical, wall)`
- if `maxP` strictly greater than both locals → `{maxP, 0}`
- else if both equal `maxP` → `{maxP, max(logicals)+1}`
- else increment the logical of the side that owns `maxP`

Shared test vectors: `protocol/fixtures/v3/crdt/hlc.json`.

---

## 2. Causal context

Optional extensible object:

```json
{
  "observed": ["device-a:12", "device-b:3"],
  "dots": {},
  "extensions": {}
}
```

Used to express explicit happens-before when HLC alone is insufficient. Designed for future dotted-version-vector extensions without breaking v3.

---

## 3. Mutation envelope

```json
{
  "opId": "replica-uuid:91281",
  "deviceId": "replica-uuid",
  "deviceSeq": 91281,
  "deviceEpoch": 1,
  "hlc": { "physicalNs": "...", "logical": 3 },
  "causalContext": {},
  "table": "customers",
  "primaryKey": { "id": "..." },
  "fieldChanges": [
    { "field": "name", "operation": "assign", "value": "Alice" }
  ]
}
```

Wire today (backward compatible): optional `hlc`, `causalContext`, `deviceEpoch`, `fieldChanges` on V1/V2 `mutation` messages. `op_id` remains `` `${replicaId}:${mutationSeq}` ``.

---

## 4. Policy registry

Authoritative policies live on the **server** schema/field registry.

Clients may send `expectedPolicy` / `expectedPolicyVersion` for validation only.

Default for ordinary scalar fields: **`lww_register`**.

`policy_version` (`POLICY_SEMANTICS_VERSION`) must match. On mismatch → `POLICY_VERSION_MISMATCH`.

### Policy change classes

| Change | Class |
|---|---|
| Same policy | compatible |
| LWW ↔ MV-register | migration_required |
| G-counter ↔ PN-counter | migration_required |
| involving `sequence_crdt` | resnapshot_required |
| involving `server_arbitrated` / state machine ≠ same | forbidden |
| other switches | resnapshot_required |

Unsupported policies (e.g. `sequence_crdt` engine) → **`UNSUPPORTED_POLICY`** — never silently degrade to LWW.

---

## 5. Policies

### 5.1 `lww_register`

Winner:

1. Causal-later (via observed / happensAfter) wins
2. Else higher HLC wins
3. Else greater `deviceId` (lexicographic) wins
4. Else greater `opId` wins

Upload order must not change the result for concurrent ops.

### 5.2 `mv_register`

Concurrent assigns retain all values. Assign observing prior op ids collapses them.

SDK: `MtdsMultiValue<T>` with `values`, `hasConflict`, op metadata.

Explicit resolve must include `resolveOpIds` / observed conflict context.

### 5.3 `g_counter`

Op-based increments keyed by `op_id` (dedup). Materialized integer = sum of accepted deltas.

### 5.4 `pn_counter`

Positive and negative monotonic components; `value = positive - negative`. Never LWW absolute integers.

### 5.5 `add_wins_or_set`

Add carries unique tag (`op_id`). Remove clears observed tags only. Concurrent add vs remove → **add wins**.

### 5.6 `remove_wins_set`

Concurrent add vs remove → **remove wins**, unless add observes that remove (causal re-grant).

### 5.7 `remove_wins_lifecycle`

Delete concurrent with update → delete wins. Explicit `restore` bumps `generation`. Delayed ops for older generations are rejected (`staleRejected`).

### 5.8 `map_crdt`

Per JSON path LWW; independent paths merge. Path form: `/a/b`.

### 5.9 `sequence_crdt`

**Gated / deferred.** Plumbing + capability error only in this pass — no home-grown sequence engine.

### 5.10 `server_arbitrated`

Unique values: first authoritative claim wins; loser gets `UNIQUE_CONFLICT` + current state via normal echo/replication.

### 5.11 `server_state_machine`

Transitions validated against configured machine (e.g. payment). Invalid → `STATE_TRANSITION_INVALID`. Not CRDT-merged.

---

## 6. Storage model

| Layer | Choice |
|---|---|
| PostgreSQL | `mtds_row_crdt_meta` sidecar jsonb (per-row field map + lifecycle) |
| Server HLC | `mtds_server_hlc` per tenant |
| Audit | `mtds_conflict_audit` (configurable retention) |
| Application tables | Materialized ordinary values only |
| Replication | `causal_meta` on `mtds_stream_change` carries server HLC + field CRDT snapshot |

Tradeoff: one jsonb row beats row-per-field for LWW-heavy schemas; complex policies store only required state inside `fields[path]`.

---

## 7. Replication model (hybrid)

```
client → server : semantic field operation + client HLC
server → clients : materialized value + compact CRDT metadata (causal_meta)
```

Originating clients must apply authoritative echo, not assume local pending won unchanged.

Cursor advances only after application values + CRDT metadata + cursor are durably applied in one replication transaction.

---

## 8. Capability negotiation

Clients may advertise:

```json
{ "crdtCapabilities": ["lww_register", "mv_register", "g_counter", ...] }
```

If a subscription requires an unsupported policy → fail clearly (`UNSUPPORTED_POLICY`).

---

## 9. Device incarnation

Prefer `(device_id, device_epoch, device_seq)`. Local DB loss → new epoch (or new device id). Do not restart `device_seq` at 0 for the same `(device_id, epoch)`.

---

## 10. GC / expiry (safety assumptions)

CRDT metadata may be pruned only past the retention / device-expiry horizon used for cursors. Ancient ops after device lease expiry → `CAUSAL_CONTEXT_EXPIRED` / resnapshot+rebase — never merge blindly against pruned state.

---

## 11. Worked examples (summary)

See Mermaid diagrams below and vectors under `protocol/fixtures/v3/crdt/`.

### Concurrent LWW

```mermaid
sequenceDiagram
  participant A as Device A
  participant B as Device B
  participant S as Server
  A-->>A: assign red (HLC 100)
  B-->>B: assign blue (HLC 200)
  A->>S: upload red
  B->>S: upload blue
  Note over S: concurrent → HLC 200 wins blue
  S-->>A: echo blue
  S-->>B: echo blue
```

Upload order A→B or B→A yields the same winner.

### MV-register conflict + resolve

```mermaid
flowchart LR
  A[A: red] --> M{{MV register}}
  B[B: blue] --> M
  M --> C["values = {red, blue}"]
  C --> R[Resolve observed both → green]
  R --> D["values = {green}"]
```

### OR-set concurrent add/remove

```mermaid
flowchart TD
  Add[Add vip tag A:1] --> S[OR-Set]
  Rem[Remove observedTags empty] --> S
  S --> Out[vip remains — add wins]
```

### Remove-wins revocation

```mermaid
flowchart TD
  Add[Add user-x] --> S[Remove-wins set]
  Rem[Remove user-x] --> S
  S --> Out[empty — remove wins]
```

### Counters

```mermaid
flowchart LR
  A[+1] --> G[G/PN counter]
  B[+2] --> G
  Dup[retry +1 same op_id] --> G
  G --> V[value = 3 / correct]
```

### Pending rebase

```mermaid
sequenceDiagram
  participant C as Client
  participant S as Server
  C-->>C: pending increment +1
  S-->>C: authoritative + remote incr
  C-->>C: rebase pending over new base
  C->>S: upload pending
  S-->>C: authoritative echo
```

### Delete vs update

```mermaid
flowchart TD
  U[Update gen 1] --> L[Lifecycle]
  D[Delete gen 1] --> L
  L --> X[deleted = true]
  R[Restore] --> G2[generation 2]
  Old[Stale update gen 1] --> Rej[rejected]
```

### Unique arbitration

```mermaid
sequenceDiagram
  participant A as Device A
  participant B as Device B
  participant S as Server
  A->>S: username=alice
  B->>S: username=alice
  S-->>A: accepted
  S-->>B: UNIQUE_CONFLICT + echo
```

---

## 12. Test vectors

Language-neutral fixtures in `protocol/fixtures/v3/crdt/`:

- `hlc.json`
- `lww_register.json`
- `mv_register.json`
- `g_counter.json`
- `pn_counter.json`
- `or_set.json`
- `remove_wins_set.json`
- `lifecycle.json`
- `map_crdt.json`

Consumed by:

- `server/test/unit/crdt/vectors.test.ts`
- `packages/mtds_core/test/crdt/vectors_test.dart`
