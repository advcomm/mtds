# Threat model (brief)

## Assets

- Tenant application data in Postgres and on-device SQLite
- Mutation idempotency and change-log integrity
- JWTs and `tid` binding
- Discovery document (server affinity metadata)

## Trust boundaries

1. **Client device** — local SQLite is attacker-readable if the device is; treat as untrusted relative to the server.
2. **WebSocket edge** — TLS expected in production (`MTDS_ALLOW_INSECURE_WS` only for local/dev).
3. **JWT issuer** — HS256 shared secret; compromise allows impersonation of any `tid`.
4. **Postgres** — shared by all MTDS nodes; compromised DB is full break.
5. **Discovery HTTP** — unauthenticated document; integrity affects affinity/failover, not authorization.

## Controls

| Threat | Mitigation |
|---|---|
| Cross-tenant read/write | JWT `tid` binds connection; all SQL scoped by `tenant_id`; hello tid must match JWT |
| Mutation replay / dual-submit | Idempotency key `(tid, replica_id, mutation_seq)` |
| ACK spoofing / early ACK | ACK only after COMMIT; clients require ACK (or duplicate) before outbox commit |
| Schema confusion | Allowlisted tables + `schemaHashes` from `hello_ack` |
| Unauthorized socket | Query/refresh token verification before ready; fatal close on auth failure |
| Notifications as attack surface | Hints only; authoritative data from pull/snapshot |
| Soft-delete bypass / local purge | Physical DELETE blocked without `suppress_cdc` |
| Discovery spoofing | Prefer HTTPS discovery in production; epoch migration; affinity ≠ ACL |

## Non-goals (V1)

- End-to-end encryption of row payloads
- Per-row ACLs beyond tenant scope
- Proof of discovery document authenticity (signing)
- Protection against a fully compromised client forging local CDC contents (server still validates schema/ops/conflict)

## Operational notes

- Rotate `MTDS_JWT_SECRET` carefully (all clients must refresh tokens).
- Front servers with TLS termination; keep `MTDS_ALLOW_INSECURE_WS=false` in production.
- Discovery should be served over HTTPS; treat HTTP discovery as lab-only.
