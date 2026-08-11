# MTDS v3 Sequence Diagrams

## 1. Normal pull

```mermaid
sequenceDiagram
  participant SDK as Dart SDK
  participant HAP as HAProxy
  participant Node as MTDS Node
  participant PG as PostgreSQL

  SDK->>HAP: POST /mtds/v3/replicate/pull (cursor C)
  HAP->>Node: HTTP over UDS
  Node->>PG: commits WHERE commit_seq > C
  PG-->>Node: complete transactions
  Node-->>SDK: transactions + nextCursor C'
  SDK->>SDK: BEGIN; apply; store C'; COMMIT
```

## 2. Duplicate notification

```mermaid
sequenceDiagram
  participant A as MTDS A
  participant B as MTDS B
  participant SDK as Dart SDK
  participant Node as MTDS Node

  A-->>SDK: table/commit advanced (wakeup)
  B-->>SDK: same wakeup
  SDK->>SDK: coalesce wakeups
  SDK->>Node: pull(current cursor) once (or safely again)
  Node-->>SDK: same or empty batch
  Note over SDK: No duplicate committed local mutations
```

## 3. Local mutation upload and authoritative echo

```mermaid
sequenceDiagram
  participant App as App / SQLite
  participant SDK as Dart SDK
  participant Node as MTDS Node
  participant PG as PostgreSQL

  App->>SDK: local DML → CDC op_id
  SDK->>Node: POST /mtds/v2/mutations (idempotent)
  Node->>PG: TX: row + change_log + commit_log
  PG-->>Node: COMMIT
  Node-->>SDK: ACK (may be lost)
  Note over SDK: If ACK lost, retry; server dedups
  SDK->>Node: pull(cursor)
  Node-->>SDK: origin op in stream
  SDK->>SDK: reconcile CDC → replicated
```

## 4. Server failover (notification path)

```mermaid
sequenceDiagram
  participant SDK as Dart SDK
  participant A as MTDS A
  participant B as MTDS B
  participant PG as PostgreSQL

  SDK--xA: notification path fails
  SDK->>B: use secondary session
  B->>PG: same authoritative stream
  SDK->>B: pull(same persisted cursor)
  Note over SDK,PG: Cursor not tied to Node/HAProxy identity
```

## 5. Cursor expiration

```mermaid
sequenceDiagram
  participant SDK as Dart SDK
  participant Node as MTDS Node

  SDK->>Node: pull(stale cursor)
  Node-->>SDK: CURSOR_EXPIRED recovery=RESNAPSHOT
  SDK->>SDK: RESNAPSHOT_REQUIRED
  SDK->>Node: POST /mtds/v3/replicate/snapshot
  Node-->>SDK: tables + cursor C0
  SDK->>SDK: apply snapshot + store C0 atomically
  SDK->>Node: pull(C0)
```

## 6. Snapshot followed by incremental replication

```mermaid
sequenceDiagram
  participant SDK as Dart SDK
  participant Node as MTDS Node
  participant PG as PostgreSQL

  Node->>PG: BEGIN REPEATABLE READ READ ONLY
  PG-->>Node: consistent rows + commit boundary
  Node-->>SDK: snapshot + cursor C
  SDK->>SDK: import + persist C
  SDK->>Node: pull(C)
  Node-->>SDK: commits with seq > C only
```

## 7. Process crash during local apply

```mermaid
sequenceDiagram
  participant SDK as Dart SDK
  participant SQLite as SQLite

  SDK->>SQLite: BEGIN IMMEDIATE
  SDK->>SQLite: apply ops…
  Note over SDK: Crash before COMMIT
  SQLite-->>SQLite: ROLLBACK rows + cursor
  SDK->>SDK: restart → pull(old cursor) again
```
