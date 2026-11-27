-- ============================================================
-- Stage 4c: Raw layer tables
-- Run while connected to the "solar_retail_analytics" database.
-- Creates 12 empty tables in the raw schema. Safe to run more than once.
--
-- Raw tables hold data as it arrives from a source system. Every business
-- column is TEXT so that bad dates, typos and mixed formats can be stored
-- and then cleaned in the staging layer. There are no business constraints
-- here by design. raw_row_id is a technical row number; loaded_at and
-- source_batch record when and how the row arrived.
-- ============================================================

CREATE TABLE IF NOT EXISTS raw.products (
    raw_row_id            BIGSERIAL PRIMARY KEY,
    product_code          TEXT,
    product_name          TEXT,
    category_label        TEXT,
    brand_label           TEXT,
    spec_text             TEXT,
    supplier_code         TEXT,
    list_price_text       TEXT,
    online_price_shown_text TEXT,
    introduced_date_text  TEXT,
    loaded_at             TIMESTAMP NOT NULL DEFAULT now(),
    source_batch          TEXT NOT NULL DEFAULT 'synthetic_v1'
);

CREATE TABLE IF NOT EXISTS raw.suppliers (
    raw_row_id                   BIGSERIAL PRIMARY KEY,
    supplier_code                TEXT,
    supplier_name                TEXT,
    origin_label                 TEXT,
    currency_label               TEXT,
    typical_lead_time_days_text  TEXT,
    loaded_at                    TIMESTAMP NOT NULL DEFAULT now(),
    source_batch                 TEXT NOT NULL DEFAULT 'synthetic_v1'
);

CREATE TABLE IF NOT EXISTS raw.customers (
    raw_row_id           BIGSERIAL PRIMARY KEY,
    customer_code        TEXT,
    customer_name        TEXT,
    customer_type_label  TEXT,
    phone_text           TEXT,
    created_date_text    TEXT,
    loaded_at            TIMESTAMP NOT NULL DEFAULT now(),
    source_batch         TEXT NOT NULL DEFAULT 'synthetic_v1'
);

CREATE TABLE IF NOT EXISTS raw.promotions (
    raw_row_id         BIGSERIAL PRIMARY KEY,
    promo_code         TEXT,
    promo_name         TEXT,
    category_label     TEXT,
    discount_pct_text  TEXT,
    start_date_text    TEXT,
    end_date_text      TEXT,
    loaded_at          TIMESTAMP NOT NULL DEFAULT now(),
    source_batch       TEXT NOT NULL DEFAULT 'synthetic_v1'
);

CREATE TABLE IF NOT EXISTS raw.opening_stock (
    raw_row_id         BIGSERIAL PRIMARY KEY,
    product_code       TEXT,
    as_of_date_text    TEXT,
    quantity_text      TEXT,
    unit_cost_kes_text TEXT,
    loaded_at          TIMESTAMP NOT NULL DEFAULT now(),
    source_batch       TEXT NOT NULL DEFAULT 'synthetic_v1'
);

CREATE TABLE IF NOT EXISTS raw.purchase_orders (
    raw_row_id          BIGSERIAL PRIMARY KEY,
    po_number           TEXT,
    supplier_code       TEXT,
    order_date_text     TEXT,
    received_date_text  TEXT,
    currency_label      TEXT,
    fx_rate_text        TEXT,
    loaded_at           TIMESTAMP NOT NULL DEFAULT now(),
    source_batch        TEXT NOT NULL DEFAULT 'synthetic_v1'
);

CREATE TABLE IF NOT EXISTS raw.purchase_order_lines (
    raw_row_id           BIGSERIAL PRIMARY KEY,
    po_number            TEXT,
    line_no_text         TEXT,
    product_code         TEXT,
    quantity_text        TEXT,
    unit_cost_text       TEXT,
    freight_text         TEXT,
    duty_clearing_text   TEXT,
    loaded_at            TIMESTAMP NOT NULL DEFAULT now(),
    source_batch         TEXT NOT NULL DEFAULT 'synthetic_v1'
);

CREATE TABLE IF NOT EXISTS raw.sales_orders (
    raw_row_id            BIGSERIAL PRIMARY KEY,
    order_number          TEXT,
    order_datetime_text   TEXT,
    channel_label         TEXT,
    customer_code         TEXT,
    payment_method_label  TEXT,
    loaded_at             TIMESTAMP NOT NULL DEFAULT now(),
    source_batch          TEXT NOT NULL DEFAULT 'synthetic_v1'
);

CREATE TABLE IF NOT EXISTS raw.sales_order_lines (
    raw_row_id            BIGSERIAL PRIMARY KEY,
    order_number          TEXT,
    line_no_text          TEXT,
    product_code          TEXT,
    quantity_text         TEXT,
    list_price_text       TEXT,
    discount_pct_text     TEXT,
    net_unit_price_text   TEXT,
    promo_code            TEXT,
    loaded_at             TIMESTAMP NOT NULL DEFAULT now(),
    source_batch          TEXT NOT NULL DEFAULT 'synthetic_v1'
);

CREATE TABLE IF NOT EXISTS raw.returns (
    raw_row_id           BIGSERIAL PRIMARY KEY,
    return_number        TEXT,
    order_number         TEXT,
    line_no_text         TEXT,
    return_date_text     TEXT,
    quantity_text        TEXT,
    claim_type_label     TEXT,
    refund_amount_text   TEXT,
    loaded_at            TIMESTAMP NOT NULL DEFAULT now(),
    source_batch         TEXT NOT NULL DEFAULT 'synthetic_v1'
);

CREATE TABLE IF NOT EXISTS raw.stock_movements (
    raw_row_id          BIGSERIAL PRIMARY KEY,
    movement_number     TEXT,
    movement_date_text  TEXT,
    product_code        TEXT,
    reason_label        TEXT,
    quantity_text       TEXT,
    reference_text      TEXT,
    loaded_at           TIMESTAMP NOT NULL DEFAULT now(),
    source_batch        TEXT NOT NULL DEFAULT 'synthetic_v1'
);

CREATE TABLE IF NOT EXISTS raw.fx_rates (
    raw_row_id         BIGSERIAL PRIMARY KEY,
    rate_date_text     TEXT,
    currency_pair_text TEXT,
    rate_text          TEXT,
    source_text        TEXT,
    loaded_at          TIMESTAMP NOT NULL DEFAULT now(),
    source_batch       TEXT NOT NULL DEFAULT 'synthetic_v1'
);

-- ------------------------------------------------------------
-- Stage 4c checks (expected: 3 rows, all PASS)
-- ------------------------------------------------------------
SELECT 'raw tables created' AS check_name, COUNT(*) AS result,
       CASE WHEN COUNT(*) = 12 THEN 'PASS' ELSE 'FAIL' END AS status
FROM information_schema.tables
WHERE table_schema = 'raw'
  AND table_name IN ('products','suppliers','customers','promotions','opening_stock',
                     'purchase_orders','purchase_order_lines','sales_orders',
                     'sales_order_lines','returns','stock_movements','fx_rates')
UNION ALL
SELECT 'tables with raw_row_id', COUNT(*),
       CASE WHEN COUNT(*) = 12 THEN 'PASS' ELSE 'FAIL' END
FROM information_schema.columns
WHERE table_schema = 'raw' AND column_name = 'raw_row_id'
UNION ALL
SELECT 'non-text business columns', COUNT(*),
       CASE WHEN COUNT(*) = 0 THEN 'PASS' ELSE 'FAIL' END
FROM information_schema.columns
WHERE table_schema = 'raw'
  AND column_name NOT IN ('raw_row_id', 'loaded_at')
  AND data_type <> 'text';
