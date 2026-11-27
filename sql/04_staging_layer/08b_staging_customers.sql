-- ============================================================
-- Stage 8b: Staging of customers
-- Run while connected to the "solar_retail_analytics" database,
-- after Stage 8a. Safe to run more than once.
--
-- Cleaning rules (all read the raw layer only):
--   CUS-01  standardise names: trim, collapse repeated spaces, title case
--   CUS-02  read creation dates written in any of four formats, day first
--   CUS-03  map the customer type label to its code
--   CUS-04  merge records with the same standardised name and phone number
--           into the record with the lowest customer code
--   CUS-05  reject records that cannot be read or have an unknown type
-- The answer key is not read here; it is used later to score the result.
-- ============================================================

-- ------------------------------------------------------------
-- 1. Rules
-- ------------------------------------------------------------
INSERT INTO staging.cleaning_rules (rule_id, raw_table, rule_type, description) VALUES
('CUS-01', 'customers', 'clean',   'Standardise names: trim, collapse repeated spaces, title case'),
('CUS-02', 'customers', 'convert', 'Read creation dates written in any of four formats, day first, into dates'),
('CUS-03', 'customers', 'convert', 'Map the customer type label to the customer type code'),
('CUS-04', 'customers', 'merge',   'Merge records with the same standardised name and phone number into the record with the lowest customer code'),
('CUS-05', 'customers', 'reject',  'Reject records with an empty name or phone, an unreadable date, or an unknown customer type')
ON CONFLICT (rule_id) DO NOTHING;

-- ------------------------------------------------------------
-- 2. Tables
-- ------------------------------------------------------------
CREATE TABLE IF NOT EXISTS staging.stg_customers (
    customer_code       TEXT PRIMARY KEY,
    customer_name       TEXT NOT NULL,
    customer_type_code  TEXT NOT NULL REFERENCES core.customer_types (customer_type_code),
    phone_text          TEXT NOT NULL,
    created_date        DATE NOT NULL,
    raw_row_id          BIGINT NOT NULL
);

-- Every accepted raw code, with the code of the record it was merged into
CREATE TABLE IF NOT EXISTS staging.customer_map (
    raw_customer_code     TEXT PRIMARY KEY,
    master_customer_code  TEXT NOT NULL,
    raw_row_id            BIGINT NOT NULL
);

-- ------------------------------------------------------------
-- 3. Rejects (rule CUS-05)
-- ------------------------------------------------------------
INSERT INTO staging.rejects (raw_table, raw_row_id, rule_id, reason, raw_value)
SELECT 'customers', r.raw_row_id, 'CUS-05', 'Failed customer validation', r.customer_code
FROM raw.customers r
LEFT JOIN core.customer_types ct ON ct.customer_type_name = BTRIM(r.customer_type_label)
WHERE (BTRIM(COALESCE(r.customer_name, '')) = ''
       OR BTRIM(COALESCE(r.phone_text, '')) = ''
       OR staging.parse_date(r.created_date_text) IS NULL
       OR ct.customer_type_code IS NULL)
  AND NOT EXISTS (SELECT 1 FROM staging.rejects x
                  WHERE x.raw_table = 'customers' AND x.raw_row_id = r.raw_row_id AND x.rule_id = 'CUS-05');

-- ------------------------------------------------------------
-- 4. Clean, match and load
-- ------------------------------------------------------------
-- The cleaning rules CUS-01 to CUS-03, written once as a view. The view reads
-- only the raw layer and the rejects table, and is reused by both inserts below.
CREATE OR REPLACE VIEW staging.v_customers_clean AS
SELECT r.raw_row_id,
       r.customer_code,
       INITCAP(LOWER(REGEXP_REPLACE(BTRIM(r.customer_name), '[[:space:]]+', ' ', 'g'))) AS std_name,
       ct.customer_type_code,
       BTRIM(r.phone_text) AS phone_text,
       staging.parse_date(r.created_date_text) AS created_date
FROM raw.customers r
JOIN core.customer_types ct ON ct.customer_type_name = BTRIM(r.customer_type_label)
WHERE BTRIM(COALESCE(r.customer_name, '')) <> ''
  AND BTRIM(COALESCE(r.phone_text, '')) <> ''
  AND staging.parse_date(r.created_date_text) IS NOT NULL
  AND NOT EXISTS (SELECT 1 FROM staging.rejects x
                  WHERE x.raw_table = 'customers' AND x.raw_row_id = r.raw_row_id AND x.rule_id = 'CUS-05');

INSERT INTO staging.customer_map (raw_customer_code, master_customer_code, raw_row_id)
SELECT c.customer_code,
       MIN(c.customer_code) OVER (PARTITION BY c.std_name, c.phone_text),
       c.raw_row_id
FROM staging.v_customers_clean c
ON CONFLICT (raw_customer_code) DO NOTHING;

INSERT INTO staging.stg_customers
    (customer_code, customer_name, customer_type_code, phone_text, created_date, raw_row_id)
SELECT c.customer_code, c.std_name, c.customer_type_code, c.phone_text, c.created_date, c.raw_row_id
FROM staging.v_customers_clean c
JOIN staging.customer_map m
  ON m.raw_customer_code = c.customer_code
 AND m.master_customer_code = c.customer_code
ON CONFLICT (customer_code) DO NOTHING;

-- ------------------------------------------------------------
-- 5. Cleaning log (written once)
-- ------------------------------------------------------------
INSERT INTO staging.cleaning_log (script, rule_id, rows_in, rows_affected, rows_rejected)
SELECT '08b', v.rule_id, v.rows_in, v.rows_affected, v.rows_rejected
FROM (
    SELECT 'CUS-01' AS rule_id,
           (SELECT COUNT(*) FROM raw.customers)::INT AS rows_in,
           (SELECT COUNT(*) FROM raw.customers r
            WHERE r.customer_name IS DISTINCT FROM
                  INITCAP(LOWER(REGEXP_REPLACE(BTRIM(r.customer_name), '[[:space:]]+', ' ', 'g'))))::INT AS rows_affected,
           0 AS rows_rejected
    UNION ALL
    SELECT 'CUS-02', (SELECT COUNT(*) FROM raw.customers)::INT,
           (SELECT COUNT(*) FROM raw.customers
            WHERE created_date_text !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$')::INT, 0
    UNION ALL
    SELECT 'CUS-03', (SELECT COUNT(*) FROM raw.customers)::INT,
           (SELECT COUNT(*) FROM staging.customer_map)::INT, 0
    UNION ALL
    SELECT 'CUS-04', (SELECT COUNT(*) FROM staging.customer_map)::INT,
           ((SELECT COUNT(*) FROM staging.customer_map)
            - (SELECT COUNT(*) FROM staging.stg_customers))::INT, 0
    UNION ALL
    SELECT 'CUS-05', (SELECT COUNT(*) FROM raw.customers)::INT, 0,
           (SELECT COUNT(*) FROM staging.rejects WHERE rule_id = 'CUS-05')::INT
) v
WHERE NOT EXISTS (SELECT 1 FROM staging.cleaning_log WHERE script = '08b');

-- ------------------------------------------------------------
-- 6. Stage 8b checks (expected: 10 rows, all PASS)
-- ------------------------------------------------------------
SELECT 'staged customers (3090 raw less 90 merged)' AS check_name, COUNT(*)::NUMERIC AS result,
       CASE WHEN COUNT(*) = 3000 THEN 'PASS' ELSE 'FAIL' END AS status
FROM staging.stg_customers
UNION ALL
SELECT 'customer map rows (one per raw record)', COUNT(*),
       CASE WHEN COUNT(*) = 3090 THEN 'PASS' ELSE 'FAIL' END
FROM staging.customer_map
UNION ALL
SELECT 'raw customer codes with no mapping', COUNT(*),
       CASE WHEN COUNT(*) = 0 THEN 'PASS' ELSE 'FAIL' END
FROM raw.customers r
WHERE NOT EXISTS (SELECT 1 FROM staging.customer_map m WHERE m.raw_customer_code = r.customer_code)
UNION ALL
SELECT 'mapped records whose master code is missing from staged customers', COUNT(*),
       CASE WHEN COUNT(*) = 0 THEN 'PASS' ELSE 'FAIL' END
FROM staging.customer_map m
WHERE NOT EXISTS (SELECT 1 FROM staging.stg_customers s WHERE s.customer_code = m.master_customer_code)
UNION ALL
SELECT 'duplicate records merged (log)', COALESCE(MAX(rows_affected), 0),
       CASE WHEN COALESCE(MAX(rows_affected), 0) = 90 THEN 'PASS' ELSE 'FAIL' END
FROM staging.cleaning_log WHERE script = '08b' AND rule_id = 'CUS-04'
UNION ALL
SELECT 'dates converted from non-standard formats (log)', COALESCE(MAX(rows_affected), 0),
       CASE WHEN COALESCE(MAX(rows_affected), 0) = 155 THEN 'PASS' ELSE 'FAIL' END
FROM staging.cleaning_log WHERE script = '08b' AND rule_id = 'CUS-02'
UNION ALL
SELECT 'staged names that are not standard', COUNT(*),
       CASE WHEN COUNT(*) = 0 THEN 'PASS' ELSE 'FAIL' END
FROM staging.stg_customers
WHERE customer_name ~ '^[[:space:]]|[[:space:]]$|[[:space:]]{2}'
   OR customer_name = UPPER(customer_name)
UNION ALL
SELECT 'staged dates outside 2022-01-01 to 2026-10-31', COUNT(*),
       CASE WHEN COUNT(*) = 0 THEN 'PASS' ELSE 'FAIL' END
FROM staging.stg_customers
WHERE created_date < DATE '2022-01-01' OR created_date > DATE '2026-10-31'
UNION ALL
SELECT 'distinct staged names (no look-alike duplicates left)', COUNT(DISTINCT customer_name),
       CASE WHEN COUNT(DISTINCT customer_name) = 3000 THEN 'PASS' ELSE 'FAIL' END
FROM staging.stg_customers
UNION ALL
SELECT 'customers rejected', COUNT(*),
       CASE WHEN COUNT(*) = 0 THEN 'PASS' ELSE 'FAIL' END
FROM staging.rejects WHERE raw_table = 'customers';
