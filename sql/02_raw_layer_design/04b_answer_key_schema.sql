-- ============================================================
-- Stage 4b: Answer-key schema and error catalogue
-- Run while connected to the "solar_retail_analytics" database,
-- after Stage 4a.
--
-- The answer key records every error planted in the raw layer, with the
-- correct value. Cleaning code must never read this schema. It is used
-- only to measure how well the cleaning worked.
-- Safe to run more than once.
-- ============================================================

CREATE SCHEMA IF NOT EXISTS answer_key;

-- One row per kind of planted error, with its target rate
CREATE TABLE IF NOT EXISTS answer_key.error_type_catalog (
    error_type           TEXT PRIMARY KEY,
    applies_to_table     TEXT NOT NULL,
    target_rate_pct      NUMERIC(5,2) NOT NULL CHECK (target_rate_pct > 0),
    register_assumption  TEXT NOT NULL UNIQUE,
    description          TEXT NOT NULL
);

-- One row per planted error instance (filled during data generation)
CREATE TABLE IF NOT EXISTS answer_key.planted_errors (
    error_id       BIGSERIAL PRIMARY KEY,
    raw_table      TEXT NOT NULL,
    raw_row_id     BIGINT NOT NULL,
    column_name    TEXT NOT NULL,
    error_type     TEXT NOT NULL REFERENCES answer_key.error_type_catalog (error_type),
    raw_value      TEXT,
    correct_value  TEXT
);

CREATE INDEX IF NOT EXISTS ix_planted_errors_row
    ON answer_key.planted_errors (raw_table, raw_row_id);

-- Target rates come from the assumptions register rows named below
INSERT INTO answer_key.error_type_catalog
    (error_type, applies_to_table, target_rate_pct, register_assumption, description)
VALUES
('name_variant',           'products',             8,
 'Product name variants (spelling, spacing, case)',
 'Product name spelled, spaced or cased differently from the standard name'),
('near_duplicate_product', 'products',             4,
 'Near-duplicate product records',
 'Second product record describing the same item under a slightly different name'),
('duplicate_customer',     'customers',            3,
 'Duplicate customer records',
 'Same customer recorded twice under different codes'),
('missing_cost',           'purchase_order_lines', 2,
 'Missing purchase cost values',
 'Unit cost left empty'),
('text_date_format',       'all date columns',     5,
 'Dates stored as text in mixed formats',
 'Date written in a non-standard text format'),
('mixed_units',            'products',            10,
 'Mixed units in product specifications (W and kW, Ah and kAh)',
 'Specification written in a different unit from the standard'),
('payment_label_variant',  'sales_orders',        30,
 'Share of sales orders with a non-standard payment label',
 'Payment method written as a spelling variant'),
('orphan_product',         'sales_order_lines',    0.5,
 'Sales lines referencing a missing product',
 'Product code that does not exist in the products table'),
('bad_quantity',           'sales_order_lines',    0.3,
 'Negative or zero quantities in sales lines',
 'Quantity of zero or below'),
('price_typo',             'sales_order_lines',    0.2,
 'Price typos (an extra or missing zero)',
 'Unit price with an extra or missing zero')
ON CONFLICT (error_type) DO NOTHING;

-- ------------------------------------------------------------
-- Stage 4b checks (expected: 4 rows, all PASS)
-- ------------------------------------------------------------
SELECT 'answer_key schema exists' AS check_name, COUNT(*) AS result,
       CASE WHEN COUNT(*) = 1 THEN 'PASS' ELSE 'FAIL' END AS status
FROM information_schema.schemata WHERE schema_name = 'answer_key'
UNION ALL
SELECT 'answer_key tables', COUNT(*),
       CASE WHEN COUNT(*) = 2 THEN 'PASS' ELSE 'FAIL' END
FROM information_schema.tables
WHERE table_schema = 'answer_key'
  AND table_name IN ('error_type_catalog', 'planted_errors')
UNION ALL
SELECT 'error types in catalogue', COUNT(*),
       CASE WHEN COUNT(*) = 10 THEN 'PASS' ELSE 'FAIL' END
FROM answer_key.error_type_catalog
UNION ALL
SELECT 'catalogue rates match the assumptions register', COUNT(*),
       CASE WHEN COUNT(*) = 10 THEN 'PASS' ELSE 'FAIL' END
FROM answer_key.error_type_catalog c
JOIN core.assumptions_register ar
  ON ar.area = 'quality'
 AND ar.assumption = c.register_assumption
-- The CASE guard converts only values that start with a number. Some
-- register rows in the quality area start with words, and an unguarded
-- cast on those rows would raise an error.
WHERE CASE
        WHEN ar.proposed_value ~ '^[0-9]+(\.[0-9]+)? '
        THEN split_part(ar.proposed_value, ' ', 1)::NUMERIC
      END = c.target_rate_pct;
