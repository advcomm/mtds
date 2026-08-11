-- Application tables for MTDS V1 demos and integration tests

CREATE TABLE IF NOT EXISTS customers (
    tenant_id TEXT NOT NULL,
    id UUID NOT NULL,
    name TEXT NOT NULL,
    email TEXT NULL,
    mtds_lastupdated_ts BIGINT NOT NULL DEFAULT 0,
    mtds_deleted_at BIGINT NULL,
    PRIMARY KEY (tenant_id, id)
);

CREATE UNIQUE INDEX IF NOT EXISTS customers_email_live_uidx
    ON customers (tenant_id, email)
    WHERE mtds_deleted_at IS NULL AND email IS NOT NULL;

CREATE INDEX IF NOT EXISTS customers_version_idx
    ON customers (tenant_id, mtds_lastupdated_ts);

CREATE TABLE IF NOT EXISTS orders (
    tenant_id TEXT NOT NULL,
    id UUID NOT NULL,
    customer_id UUID NOT NULL,
    status TEXT NOT NULL DEFAULT 'open',
    total_cents BIGINT NOT NULL DEFAULT 0,
    mtds_lastupdated_ts BIGINT NOT NULL DEFAULT 0,
    mtds_deleted_at BIGINT NULL,
    PRIMARY KEY (tenant_id, id)
);

CREATE INDEX IF NOT EXISTS orders_customer_live_idx
    ON orders (tenant_id, customer_id)
    WHERE mtds_deleted_at IS NULL;

CREATE INDEX IF NOT EXISTS orders_version_idx
    ON orders (tenant_id, mtds_lastupdated_ts);

CREATE TABLE IF NOT EXISTS order_items (
    tenant_id TEXT NOT NULL,
    id UUID NOT NULL,
    order_id UUID NOT NULL,
    sku TEXT NOT NULL,
    quantity INTEGER NOT NULL DEFAULT 1,
    unit_price_cents BIGINT NOT NULL DEFAULT 0,
    mtds_lastupdated_ts BIGINT NOT NULL DEFAULT 0,
    mtds_deleted_at BIGINT NULL,
    PRIMARY KEY (tenant_id, id)
);

CREATE UNIQUE INDEX IF NOT EXISTS order_items_order_sku_live_uidx
    ON order_items (tenant_id, order_id, sku)
    WHERE mtds_deleted_at IS NULL;

CREATE INDEX IF NOT EXISTS order_items_version_idx
    ON order_items (tenant_id, mtds_lastupdated_ts);
