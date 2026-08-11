# MTDS V3 HTTP API (cursor replication)

Base path: `/mtds/v3`. Requires:

- `Authorization: Bearer <JWT>` (tid authoritative)
- `X-MTDS-Protocol: 3`
- `X-MTDS-Replica-ID: <uuid>`
- `Content-Type: application/vnd.mtds.v3+json` (or `application/json`)

V2 endpoints under `/mtds/v2` remain unchanged.

## POST `/mtds/v3/replicate/pull`

See [v3-replication-cursor.md](./v3-replication-cursor.md).

## POST `/mtds/v3/replicate/snapshot`

Returns consistent multi-table rows + opaque continuation `cursor`.

## Error body

```json
{
  "error": {
    "code": "CURSOR_EXPIRED",
    "message": "Incremental history required by this cursor is no longer retained.",
    "retryable": false,
    "recovery": "RESNAPSHOT"
  }
}
```
