-- ============================================================
-- Stage 3a: Core lookup tables
-- Run while connected to the "solar_retail_analytics" database.
-- Creates empty reference tables only. Safe to run more than once.
--
-- The "basis" columns use the same vocabulary as the assumptions
-- register: verified_public, inference, assumption.
-- Mix percentages are assumptions recorded in the register; they are
-- stored here so that data generation reads one source.
-- ============================================================

-- Currencies used in purchasing and sales
CREATE TABLE IF NOT EXISTS core.currencies (
    currency_code  TEXT PRIMARY KEY,
    currency_name  TEXT NOT NULL UNIQUE
);

-- Sales channels
CREATE TABLE IF NOT EXISTS core.channels (
    channel_code     TEXT PRIMARY KEY,
    channel_name     TEXT NOT NULL UNIQUE,
    default_mix_pct  NUMERIC(5,2) NOT NULL CHECK (default_mix_pct BETWEEN 0 AND 100),
    basis            TEXT NOT NULL CHECK (basis IN ('verified_public','inference','assumption'))
);

-- Payment methods (canonical names; messy variants belong to the raw layer)
CREATE TABLE IF NOT EXISTS core.payment_methods (
    payment_method_code  TEXT PRIMARY KEY,
    payment_method_name  TEXT NOT NULL UNIQUE,
    default_mix_pct      NUMERIC(5,2) NOT NULL CHECK (default_mix_pct BETWEEN 0 AND 100),
    shop_only            BOOLEAN NOT NULL,
    basis                TEXT NOT NULL CHECK (basis IN ('verified_public','inference','assumption'))
);

-- Customer types
CREATE TABLE IF NOT EXISTS core.customer_types (
    customer_type_code  TEXT PRIMARY KEY,
    customer_type_name  TEXT NOT NULL UNIQUE,
    default_mix_pct     NUMERIC(5,2) NOT NULL CHECK (default_mix_pct BETWEEN 0 AND 100),
    basis               TEXT NOT NULL CHECK (basis IN ('verified_public','inference','assumption'))
);

-- Reasons a stock movement can occur
CREATE TABLE IF NOT EXISTS core.stock_movement_reasons (
    reason_code  TEXT PRIMARY KEY,
    reason_name  TEXT NOT NULL UNIQUE,
    direction    TEXT NOT NULL CHECK (direction IN ('in','out','either')),
    basis        TEXT NOT NULL CHECK (basis IN ('verified_public','inference','assumption'))
);

-- Product categories
-- NULL means "not captured"; no value is assumed.
CREATE TABLE IF NOT EXISTS core.product_categories (
    category_code           TEXT PRIMARY KEY,
    category_name           TEXT NOT NULL UNIQUE,
    verified_listing_count  INTEGER CHECK (verified_listing_count >= 0),
    price_band_low_kes      NUMERIC(12,2),
    price_band_high_kes     NUMERIC(12,2),
    price_band_basis        TEXT CHECK (price_band_basis IN ('verified_public','inference','assumption')),
    margin_low_pct          NUMERIC(5,2),
    margin_high_pct         NUMERIC(5,2),
    note                    TEXT,
    CHECK (price_band_low_kes IS NULL OR price_band_high_kes >= price_band_low_kes),
    CHECK (margin_low_pct IS NULL OR margin_high_pct >= margin_low_pct)
);

-- Brands (manufacturer or series names seen in the public catalogue)
CREATE TABLE IF NOT EXISTS core.brands (
    brand_code  TEXT PRIMARY KEY,
    brand_name  TEXT NOT NULL UNIQUE
);

-- Which brands appear in which categories
CREATE TABLE IF NOT EXISTS core.brand_categories (
    brand_code              TEXT NOT NULL REFERENCES core.brands (brand_code),
    category_code           TEXT NOT NULL REFERENCES core.product_categories (category_code),
    verified_listing_count  INTEGER CHECK (verified_listing_count >= 0),
    PRIMARY KEY (brand_code, category_code)
);

-- ------------------------------------------------------------
-- Check (expected: 1 row, PASS)
-- ------------------------------------------------------------
SELECT 'lookup tables created' AS check_name,
       COUNT(*) AS result,
       CASE WHEN COUNT(*) = 8 THEN 'PASS' ELSE 'FAIL' END AS status
FROM information_schema.tables
WHERE table_schema = 'core'
  AND table_name IN ('currencies','channels','payment_methods','customer_types',
                     'stock_movement_reasons','product_categories','brands','brand_categories');
