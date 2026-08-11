-- MTDS v3: authoritative replication stream (generation + commit_seq + opaque cursors)
-- Keeps v2 mtds_change_log intact for backward-compatible per-table sync.

-- Cluster-wide epoch for routing/history identity (not the same as tenant generation).
CREATE TABLE IF NOT EXISTS mtds_cluster_meta (
    singleton              smallint PRIMARY KEY CHECK (singleton = 1),
    cluster_epoch          bigint NOT NULL DEFAULT 1,
    cursor_codec_version   smallint NOT NULL DEFAULT 1,
    updated_at             timestamptz NOT NULL DEFAULT now()
);

INSERT INTO mtds_cluster_meta (singleton, cluster_epoch, cursor_codec_version)
VALUES (1, 1, 1)
ON CONFLICT (singleton) DO NOTHING;

-- Per-tenant continuous replication history.
CREATE TABLE IF NOT EXISTS mtds_tenant_replication (
    tenant_id              text PRIMARY KEY,
    generation             bigint NOT NULL DEFAULT 1,
    next_commit_seq        bigint NOT NULL DEFAULT 1,
    -- Earliest commit_seq still retained for this generation (for CURSOR_EXPIRED).
    retained_commit_seq    bigint NOT NULL DEFAULT 1,
    created_at             timestamptz NOT NULL DEFAULT now(),
    updated_at             timestamptz NOT NULL DEFAULT now()
);

-- One row per authoritative MTDS commit (PostgreSQL transaction boundary).
CREATE TABLE IF NOT EXISTS mtds_commit_log (
    tenant_id              text NOT NULL,
    generation             bigint NOT NULL,
    commit_seq             bigint NOT NULL,
    postgres_txid          xid8 NULL,
    commit_ts_ns           numeric(20, 0) NOT NULL,
    operation_count        integer NOT NULL,
    payload_hash           bytea NOT NULL,
    created_at             timestamptz NOT NULL DEFAULT now(),
    PRIMARY KEY (tenant_id, generation, commit_seq)
);

CREATE INDEX IF NOT EXISTS mtds_commit_log_retention_idx
    ON mtds_commit_log (tenant_id, generation, commit_ts_ns);

CREATE INDEX IF NOT EXISTS mtds_commit_log_created_idx
    ON mtds_commit_log (created_at);

-- Operations belonging to a commit. Cross-table by design.
CREATE TABLE IF NOT EXISTS mtds_stream_change (
    tenant_id              text NOT NULL,
    generation             bigint NOT NULL,
    commit_seq             bigint NOT NULL,
    operation_seq          integer NOT NULL,
    table_name             text NOT NULL,
    operation              text NOT NULL
        CHECK (operation IN ('upsert', 'delete')),
    primary_key            jsonb NOT NULL,
    row_data               jsonb,
    -- Authoritative row modification stamp (LWW / audit). NOT a replication cursor.
    mtds_lastupdated_ts    bigint NOT NULL,
    -- Wall-clock-ish commit association for debugging (nanoseconds since epoch).
    commit_ts_ns           numeric(20, 0) NOT NULL,
    origin_replica_id      uuid NULL,
    origin_mutation_seq    bigint NULL,
    schema_hash            text NOT NULL,
    -- Optional reserved causal metadata (HLC / device counter / conflict info).
    causal_meta            jsonb NULL,
    PRIMARY KEY (tenant_id, generation, commit_seq, operation_seq),
    FOREIGN KEY (tenant_id, generation, commit_seq)
        REFERENCES mtds_commit_log (tenant_id, generation, commit_seq)
        ON DELETE CASCADE
);

CREATE INDEX IF NOT EXISTS mtds_stream_change_pull_idx
    ON mtds_stream_change (tenant_id, generation, commit_seq, operation_seq);

CREATE INDEX IF NOT EXISTS mtds_stream_change_origin_idx
    ON mtds_stream_change (tenant_id, origin_replica_id, origin_mutation_seq)
    WHERE origin_replica_id IS NOT NULL;

-- Device / replica lifecycle for retention hints (not sole cursor authority).
CREATE TABLE IF NOT EXISTS mtds_device (
    tenant_id              text NOT NULL,
    replica_id             uuid NOT NULL,
    protocol_version       integer NOT NULL DEFAULT 2,
    schema_version         integer NULL,
    last_seen_at           timestamptz NOT NULL DEFAULT now(),
    last_subscription_id   text NOT NULL DEFAULT 'default',
    -- Opaque cursor token last observed (diagnostics / retention hint only).
    last_cursor_hint       text NULL,
    last_commit_seq_hint   bigint NULL,
    generation_hint        bigint NULL,
    revoked                boolean NOT NULL DEFAULT false,
    created_at             timestamptz NOT NULL DEFAULT now(),
    PRIMARY KEY (tenant_id, replica_id)
);

CREATE INDEX IF NOT EXISTS mtds_device_last_seen_idx
    ON mtds_device (tenant_id, last_seen_at);

-- Notify subscribers of stream advancement (wakeup only — not durable state).
CREATE OR REPLACE FUNCTION mtds_notify_commit()
RETURNS TRIGGER AS $$
BEGIN
    PERFORM pg_notify(
        'mtds_change',
        json_build_object(
            'tenant_id', NEW.tenant_id,
            'generation', NEW.generation,
            'commit_seq', NEW.commit_seq,
            'kind', 'commit'
        )::text
    );
    RETURN NEW;
END;
$$ LANGUAGE plpgsql;

DROP TRIGGER IF EXISTS mtds_commit_log_notify ON mtds_commit_log;
CREATE TRIGGER mtds_commit_log_notify
    AFTER INSERT ON mtds_commit_log
    FOR EACH ROW
    EXECUTE FUNCTION mtds_notify_commit();
