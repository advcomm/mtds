# MTDS V2 Acceptance Checklist

Automated where noted. Full topology uses `docker-compose.v2.yml`.

## Automated (CI / `pnpm test:integration`)

- [x] HTTP V2 JWT missing → 401
- [x] Spoofed `X-MTDS-Internal-*` ignored for authorization
- [x] Mutation batch commit + status endpoint
- [x] Duplicate mutation across Node A/B → one PG apply
- [x] NDJSON sync streaming
- [x] Snapshot begin/batch/end with `snapshot_id` / cursor
- [x] `/events` heartbeat
- [x] Oversized mutation → 413
- [x] Unknown/injection table rejected
- [x] `/internal/health`
- [x] Schema endpoint
- [x] WS V1 regression (existing acceptance suite)
- [x] Dart discovery V2 + transport preference unit tests
- [x] UDS lifecycle unit tests
- [x] HAProxy config + QUIC validation scripts present

## Manual / compose V2 (requires Docker + QUIC HAProxy image)

```bash
bash deploy/haproxy/certs/generate-dev-certs.sh
docker compose -f docker-compose.v2.yml up --build
bash deploy/haproxy/scripts/validate-haproxy.sh deploy/haproxy/haproxy.dev.cfg
```

- [ ] Dart connects with genuine HTTP/3 (UDP/443 negotiation diagnostics)
- [ ] HAProxy terminates HTTP/3 and forwards over `/run/mtds/node.sock`
- [ ] Node streams `/events` bytes back over the same UDS HTTP transaction
- [ ] Kill HAProxy A → secondary becomes active; CDC preserved
- [ ] Kill Node A (UDS gone) while HAProxy A alive → failover
- [ ] Lost response after commit → secondary returns same serverVersion
- [ ] Disable UDP/HTTP3 → HTTP/2 V2 fallback (same endpoints)
- [ ] Disable V2 transports in discovery → WebSocket V1 fallback
- [ ] Large sync arrives incrementally (not fully buffered)

## Correctness audit answers

| Question | Answer |
|---|---|
| Can Dart connect using HTTP/3? | Yes — `mtds_transport_http3` via `quic_lib`, preferred before HTTP/2 |
| HAProxy → UDS? | Yes — `deploy/haproxy/*.cfg` backends `unix@/run/mtds/node.sock` |
| Node stream on same UDS response? | Yes — NDJSON `res.write` with drain backpressure |
| Long-lived `/events`? | Yes — heartbeats; HAProxy timeout class for events |
| Duplicate notifications safe? | Yes — highest_notified_version + single sync |
| Duplicate mutation execute twice? | No — PG `(tid, replica_id, mutation_seq)` |
| Lost HTTP response duplicate effects? | No — secondary returns stored ACK |
| Cursor without SQLite commit? | Forbidden — unchanged from V1 |
| Own-origin CDC loop? | No — echo apply with suppress_cdc |
| Public Node TCP in V2 compose? | No — `MTDS_LISTEN_MODE=uds`, ports unpublished |
| Spoof internal headers? | Stripped; auth is JWT tid only |
| HTTP/3 needed for correctness? | No — HTTP/2 / WS fallbacks |
