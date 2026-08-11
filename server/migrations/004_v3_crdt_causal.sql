-- MTDS v3: causal metadata + field-level CRDT state
-- Keeps opaque mtds_cursor / commit_seq model unchanged.

-- Authoritative per-tenant Hybrid Logical Clock.
CREATE TABLE IF NOT EXISTS mtds_server_hlc (
    tenant_id              text PRIMARY KEY,
    physical_ns            numeric(30, 0) NOT NULL DEFAULT 0,
    logical                integer NOT NULL DEFAULT 0
        CHECK (logical >= 0),
    updated_at             timestamptz NOT NULL DEFAULT now()
);

-- Compact per-row CRDT metadata (JSONB) — avoids row-per-field explosion for LWW-heavy tables.
-- Hot path: one lookup keyed by (tenant, table, pk).
CREATE TABLE IF NOT EXISTS mtds_row_crdt_meta (
    tenant_id              text NOT NULL,
    table_name             text NOT NULL,
    primary_key            jsonb NOT NULL,
    -- field/path -> encoded CRDT state
    fields                 jsonb NOT NULL DEFAULT '{}'::jsonb,
    -- remove-wins lifecycle
    lifecycle              jsonb NOT NULL DEFAULT '{"policy":"remove_wins_lifecycle","deleted":false,"generation":1}'::jsonb,
    policy_version         integer NOT NULL DEFAULT 1,
    updated_hlc            jsonb,
    updated_at             timestamptz NOT NULL DEFAULT now(),
    PRIMARY KEY (tenant_id, table_name, primary_key)
);

CREATE INDEX IF NOT EXISTS mtds_row_crdt_meta_updated_idx
    ON mtds_row_crdt_meta (updated_at);

-- Optional conflict audit for MV-register / arbitration / financial fields.
CREATE TABLE IF NOT EXISTS mtds_conflict_audit (
    id                     bigserial PRIMARY KEY,
    tenant_id              text NOT NULL,
    table_name             text NOT NULL,
    primary_key            jsonb NOT NULL,
    field_path             text NOT NULL,
    policy                 text NOT NULL,
    causal_relation        text,
    ops                    jsonb NOT NULL,
    result_state           jsonb,
    resolution_source      text,
    created_at             timestamptz NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS mtds_conflict_audit_tenant_idx
    ON mtds_conflict_audit (tenant_id, created_at DESC);

-- Device epoch for incarnation safety (device_id + device_epoch + device_seq).
ALTER TABLE mtds_device
    ADD COLUMN IF NOT EXISTS device_epoch bigint NOT NULL DEFAULT 1;

ALTER TABLE mtds_device
    ADD COLUMN IF NOT EXISTS last_hlc jsonb;

COMMENT ON TABLE mtds_server_hlc IS
  'Authoritative HLC per tenant; client physical time is merged with skew bounding.';
COMMENT ON TABLE mtds_row_crdt_meta IS
  'Sidecar CRDT metadata; application tables keep materialized values only.';
