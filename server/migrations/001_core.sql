-- MTDS core schema: replication sequence, idempotency, change log, schema registry

CREATE SEQUENCE IF NOT EXISTS mtds_change_seq;

CREATE TABLE IF NOT EXISTS mtds_applied_mutation (
    tenant_id TEXT NOT NULL,
    replica_id UUID NOT NULL,
    mutation_seq BIGINT NOT NULL,
    status TEXT NOT NULL
        CHECK (status IN ('processing', 'completed', 'rejected')),
    server_version BIGINT NULL,
    response_payload JSONB NULL,
    created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    committed_at TIMESTAMPTZ NULL,
    PRIMARY KEY (tenant_id, replica_id, mutation_seq)
);

CREATE INDEX IF NOT EXISTS mtds_applied_mutation_tenant_idx
    ON mtds_applied_mutation (tenant_id);

CREATE TABLE IF NOT EXISTS mtds_change_log (
    server_version BIGINT PRIMARY KEY,
    tenant_id TEXT NOT NULL,
    table_name TEXT NOT NULL,
    row_key JSONB NOT NULL,
    operation TEXT NOT NULL
        CHECK (operation IN ('upsert', 'delete')),
    origin_replica_id UUID NULL,
    origin_mutation_seq BIGINT NULL,
    transaction_id UUID NULL,
    payload JSONB NULL,
    schema_hash TEXT NOT NULL,
    created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS mtds_change_log_pull_idx
    ON mtds_change_log (tenant_id, table_name, server_version);

CREATE INDEX IF NOT EXISTS mtds_change_log_tenant_version_idx
    ON mtds_change_log (tenant_id, server_version);

CREATE TABLE IF NOT EXISTS mtds_table_schema (
    tenant_id TEXT NOT NULL,
    table_name TEXT NOT NULL,
    schema_hash TEXT NOT NULL,
    schema_def JSONB NOT NULL,
    conflict_policy TEXT NOT NULL DEFAULT 'lww_remove_wins',
    created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    PRIMARY KEY (tenant_id, table_name)
);

CREATE TABLE IF NOT EXISTS mtds_schema_migrations (
    id TEXT PRIMARY KEY,
    applied_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

-- Wake connected MTDS nodes after durable change_log inserts.
CREATE OR REPLACE FUNCTION mtds_notify_change()
RETURNS TRIGGER AS $$
BEGIN
    PERFORM pg_notify(
        'mtds_change',
        json_build_object(
            'tenant_id', NEW.tenant_id,
            'table_name', NEW.table_name,
            'server_version', NEW.server_version
        )::text
    );
    RETURN NEW;
END;
$$ LANGUAGE plpgsql;

DROP TRIGGER IF EXISTS mtds_change_log_notify ON mtds_change_log;
CREATE TRIGGER mtds_change_log_notify
    AFTER INSERT ON mtds_change_log
    FOR EACH ROW
    EXECUTE FUNCTION mtds_notify_change();
