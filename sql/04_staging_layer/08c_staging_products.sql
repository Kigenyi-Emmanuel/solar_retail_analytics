-- ============================================================
-- Stage 8c: Staging of products
-- Run while connected to the "solar_retail_analytics" database,
-- after Stage 8b. Safe to run more than once.
--
-- Reads only the raw layer (never answer_key). Cleaning rules:
--   PRD-01  standardise product names: trim, collapse spaces, and for a
--           name written fully upper or fully lower case, recapitalise it
--           using the known brand names and unit abbreviations
--   PRD-02  read the introduction date in any of four formats, day first
--   PRD-03  split the specification into a number and a unit, and convert
--           kW<->W and Ah<->kAh to the category's standard unit
--   PRD-04  map the category and brand labels to their codes
--   PRD-05  merge near-duplicate records: same category, brand, normalised
--           specification and descriptive wording, keeping the lowest
--           product code as master
--   PRD-06  reject rows with an unreadable date, an unknown category or
--           brand, or a list price that cannot be read
-- category_label and brand_label are not touched by the generator's error
-- rules, so PRD-04 is a plain, exact lookup.
-- ============================================================

-- ------------------------------------------------------------
-- 1. Rules
-- ------------------------------------------------------------
INSERT INTO staging.cleaning_rules (rule_id, raw_table, rule_type, description) VALUES
('PRD-01', 'products', 'clean',   'Standardise product names: trim, collapse spaces, recapitalise all-upper or all-lower names using known brand and unit text'),
('PRD-02', 'products', 'convert', 'Read the introduction date in any of four formats, day first, into a date'),
('PRD-03', 'products', 'convert', 'Split the specification into a number and a unit, converting kW to W, W to kW, and Ah to kAh to the category standard unit'),
('PRD-04', 'products', 'convert', 'Map the category and brand labels to their codes'),
('PRD-05', 'products', 'merge',   'Merge near-duplicate records sharing category, brand, normalised specification and descriptive wording, keeping the lowest product code as master'),
('PRD-06', 'products', 'reject',  'Reject rows with an unreadable date, an unknown category or brand, or an unreadable list price')
ON CONFLICT (rule_id) DO NOTHING;

-- ------------------------------------------------------------
-- 2. Name standardiser
--    Only acts on a name that is fully upper case or fully lower case,
--    which is how the name-variant errors were planted (the double-space
--    variant is already fixed by the trim-and-collapse step, so it never
--    reaches this branch). Brand names and unit abbreviations are taken
--    from core.brands and a fixed list, so this works for any brand or
--    unit this database knows about, not just the ones with planted
--    errors.
-- ------------------------------------------------------------
CREATE OR REPLACE FUNCTION staging.standardize_product_name(p_name TEXT)
RETURNS TEXT
LANGUAGE plpgsql
STABLE
AS $$
DECLARE
    collapsed TEXT;
    working   TEXT;
    b         RECORD;
    u         RECORD;
BEGIN
    IF p_name IS NULL THEN
        RETURN NULL;
    END IF;
    collapsed := BTRIM(REGEXP_REPLACE(p_name, '[[:space:]]+', ' ', 'g'));
    IF collapsed <> '' AND (collapsed = UPPER(collapsed) OR collapsed = LOWER(collapsed)) THEN
        working := INITCAP(LOWER(collapsed));
        FOR b IN SELECT brand_name FROM core.brands ORDER BY LENGTH(brand_name) DESC LOOP
            working := REGEXP_REPLACE(working, '\m' || b.brand_name || '\M', b.brand_name, 'gi');
        END LOOP;
        FOR u IN SELECT * FROM (VALUES
            ('kah', 'kAh'), ('ah', 'Ah'), ('kw', 'kW'), ('mm2', 'mm2'),
            ('ka', 'kA'), ('w', 'W'), ('a', 'A'), ('l', 'L')
        ) AS t(raw_u, fixed_u) LOOP
            working := REGEXP_REPLACE(working, '\m' || u.raw_u || '\M', u.fixed_u, 'gi');
        END LOOP;
        RETURN working;
    END IF;
    RETURN collapsed;
END;
$$;

-- ------------------------------------------------------------
-- 3. Tables
-- ------------------------------------------------------------
CREATE TABLE IF NOT EXISTS staging.stg_products (
    product_code        TEXT PRIMARY KEY,
    product_name         TEXT NOT NULL,
    category_code         TEXT NOT NULL REFERENCES core.product_categories (category_code),
    brand_code            TEXT REFERENCES core.brands (brand_code),
    spec_value             NUMERIC,
    spec_unit               TEXT,
    supplier_code             TEXT NOT NULL,
    list_price_kes             NUMERIC(12,2) NOT NULL CHECK (list_price_kes > 0),
    price_shown_online          BOOLEAN NOT NULL,
    introduced_date               DATE NOT NULL,
    raw_row_id                      BIGINT NOT NULL
);

CREATE TABLE IF NOT EXISTS staging.product_map (
    raw_product_code     TEXT PRIMARY KEY,
    master_product_code  TEXT NOT NULL,
    raw_row_id            BIGINT NOT NULL
);

-- ------------------------------------------------------------
-- 4. Rejects (rule PRD-06)
-- ------------------------------------------------------------
INSERT INTO staging.rejects (raw_table, raw_row_id, rule_id, reason, raw_value)
SELECT 'products', r.raw_row_id, 'PRD-06', 'Failed product validation', r.product_code
FROM raw.products r
LEFT JOIN core.product_categories pc ON pc.category_name = BTRIM(r.category_label)
LEFT JOIN core.brands b ON b.brand_name = BTRIM(r.brand_label)
WHERE (pc.category_code IS NULL
       OR (r.brand_label IS NOT NULL AND b.brand_code IS NULL)
       OR staging.parse_date(r.introduced_date_text) IS NULL
       OR r.list_price_text !~ '^[0-9]+(\.[0-9]+)?$')
  AND NOT EXISTS (SELECT 1 FROM staging.rejects x
                  WHERE x.raw_table = 'products' AND x.raw_row_id = r.raw_row_id AND x.rule_id = 'PRD-06');

-- ------------------------------------------------------------
-- 5. Cleaned view: one row per raw record, with spec normalised
-- ------------------------------------------------------------
CREATE OR REPLACE VIEW staging.v_products_clean AS
WITH valid AS (
    SELECT r.*, pc.category_code, b.brand_code
    FROM raw.products r
    JOIN core.product_categories pc ON pc.category_name = BTRIM(r.category_label)
    LEFT JOIN core.brands b ON b.brand_name = BTRIM(r.brand_label)
    WHERE NOT EXISTS (SELECT 1 FROM staging.rejects x
                      WHERE x.raw_table = 'products' AND x.raw_row_id = r.raw_row_id AND x.rule_id = 'PRD-06')
),
parsed AS (
    SELECT v.*,
           CASE WHEN v.spec_text IS NULL THEN NULL
                ELSE (regexp_match(v.spec_text, '^([0-9]+(?:\.[0-9]+)?)[[:space:]]+(\S+)$'))[1]::NUMERIC
           END AS raw_val,
           CASE WHEN v.spec_text IS NULL THEN NULL
                ELSE (regexp_match(v.spec_text, '^([0-9]+(?:\.[0-9]+)?)[[:space:]]+(\S+)$'))[2]
           END AS raw_unit
    FROM valid v
)
SELECT p.raw_row_id,
       p.product_code,
       staging.standardize_product_name(p.product_name) AS std_name,
       p.category_code,
       p.brand_code,
       CASE WHEN p.raw_val IS NULL THEN NULL
            WHEN p.category_code IN ('PANEL', 'LIGHT') AND p.raw_unit ILIKE 'kw' THEN p.raw_val * 1000
            WHEN p.category_code = 'BATTERY' AND p.raw_unit ILIKE 'kah' THEN p.raw_val * 1000
            WHEN p.category_code = 'INVERTER' AND p.raw_unit ILIKE 'w' THEN p.raw_val / 1000
            ELSE p.raw_val
       END AS spec_value,
       CASE WHEN p.raw_val IS NULL THEN NULL
            WHEN p.category_code IN ('PANEL', 'LIGHT') THEN 'W'
            WHEN p.category_code = 'BATTERY' THEN 'Ah'
            WHEN p.category_code = 'INVERTER' THEN 'kW'
            ELSE p.raw_unit
       END AS spec_unit,
       p.supplier_code,
       p.list_price_text::NUMERIC AS list_price_kes,
       (BTRIM(p.online_price_shown_text) = 'Yes') AS price_shown_online,
       staging.parse_date(p.introduced_date_text) AS introduced_date
FROM parsed p;

-- ------------------------------------------------------------
-- 6. Fingerprint and match groups (rule PRD-05)
--    The fingerprint keeps only the descriptive words of the name: it
--    drops the brand's own words, the word "set", and any token that is a
--    number or a number joined to letters (the embedded specification,
--    whose value is already compared separately). Two records in the same
--    category, with the same brand, the same normalised spec and the same
--    descriptive words, are treated as the same product.
-- ------------------------------------------------------------
CREATE OR REPLACE VIEW staging.v_products_fingerprint AS
SELECT c.raw_row_id, c.product_code, c.category_code, c.brand_code, c.spec_value, c.spec_unit,
       (SELECT STRING_AGG(w, ' ' ORDER BY w)
        FROM unnest(regexp_split_to_array(LOWER(c.std_name), ' ')) AS w
        WHERE w <> 'set'
          AND w !~ '^[0-9]+(\.[0-9]+)?[a-z]*$'
          AND (c.brand_code IS NULL
               OR w <> ALL (regexp_split_to_array(LOWER((SELECT br.brand_name FROM core.brands br
                                                          WHERE br.brand_code = c.brand_code)), ' ')))
       ) AS fingerprint
FROM staging.v_products_clean c;

INSERT INTO staging.product_map (raw_product_code, master_product_code, raw_row_id)
SELECT f.product_code,
       MIN(f.product_code) OVER (PARTITION BY f.category_code, f.brand_code, f.spec_value,
                                             f.spec_unit, f.fingerprint),
       f.raw_row_id
FROM staging.v_products_fingerprint f
ON CONFLICT (raw_product_code) DO NOTHING;

-- ------------------------------------------------------------
-- 7. Staged products: one row per matched group, from its master record
-- ------------------------------------------------------------
INSERT INTO staging.stg_products
    (product_code, product_name, category_code, brand_code, spec_value, spec_unit,
     supplier_code, list_price_kes, price_shown_online, introduced_date, raw_row_id)
SELECT c.product_code, c.std_name, c.category_code, c.brand_code, c.spec_value, c.spec_unit,
       c.supplier_code, c.list_price_kes, c.price_shown_online, c.introduced_date, c.raw_row_id
FROM staging.v_products_clean c
JOIN staging.product_map m
  ON m.raw_product_code = c.product_code
 AND m.master_product_code = c.product_code
ON CONFLICT (product_code) DO NOTHING;

-- ------------------------------------------------------------
-- 8. Cleaning log (written once)
-- ------------------------------------------------------------
INSERT INTO staging.cleaning_log (script, rule_id, rows_in, rows_affected, rows_rejected)
SELECT '08c', v.rule_id, v.rows_in, v.rows_affected, v.rows_rejected
FROM (
    SELECT 'PRD-01' AS rule_id,
           (SELECT COUNT(*) FROM raw.products)::INT AS rows_in,
           (SELECT COUNT(*) FROM raw.products r
            WHERE r.product_name IS DISTINCT FROM staging.standardize_product_name(r.product_name))::INT AS rows_affected,
           0 AS rows_rejected
    UNION ALL
    SELECT 'PRD-02', (SELECT COUNT(*) FROM raw.products)::INT,
           (SELECT COUNT(*) FROM raw.products
            WHERE introduced_date_text !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$')::INT, 0
    UNION ALL
    SELECT 'PRD-03', (SELECT COUNT(*) FROM raw.products WHERE spec_text IS NOT NULL)::INT,
           (SELECT COUNT(*) FROM staging.v_products_clean c
            JOIN raw.products r ON r.raw_row_id = c.raw_row_id
            WHERE r.spec_text IS NOT NULL AND r.spec_text IS DISTINCT FROM
                  (CASE WHEN c.spec_value = TRUNC(c.spec_value)
                        THEN TRUNC(c.spec_value)::TEXT ELSE c.spec_value::TEXT END
                   || ' ' || c.spec_unit))::INT, 0
    UNION ALL
    SELECT 'PRD-04', (SELECT COUNT(*) FROM raw.products)::INT,
           (SELECT COUNT(*) FROM raw.products)::INT, 0
    UNION ALL
    SELECT 'PRD-05', (SELECT COUNT(*) FROM staging.product_map)::INT,
           ((SELECT COUNT(*) FROM staging.product_map)
            - (SELECT COUNT(*) FROM staging.stg_products))::INT, 0
    UNION ALL
    SELECT 'PRD-06', (SELECT COUNT(*) FROM raw.products)::INT, 0,
           (SELECT COUNT(*) FROM staging.rejects WHERE rule_id = 'PRD-06')::INT
) v
WHERE NOT EXISTS (SELECT 1 FROM staging.cleaning_log WHERE script = '08c');

-- ------------------------------------------------------------
-- 9. Stage 8c checks (expected: 14 rows, all PASS)
-- ------------------------------------------------------------
SELECT 'staged products (198 raw less 8 merged)' AS check_name, COUNT(*)::NUMERIC AS result,
       CASE WHEN COUNT(*) = 190 THEN 'PASS' ELSE 'FAIL' END AS status
FROM staging.stg_products
UNION ALL
SELECT 'product map rows (one per raw record)', COUNT(*),
       CASE WHEN COUNT(*) = 198 THEN 'PASS' ELSE 'FAIL' END
FROM staging.product_map
UNION ALL
SELECT 'raw product codes with no mapping', COUNT(*),
       CASE WHEN COUNT(*) = 0 THEN 'PASS' ELSE 'FAIL' END
FROM raw.products r
WHERE NOT EXISTS (SELECT 1 FROM staging.product_map m WHERE m.raw_product_code = r.product_code)
UNION ALL
SELECT 'mapped records whose master code is missing from staged products', COUNT(*),
       CASE WHEN COUNT(*) = 0 THEN 'PASS' ELSE 'FAIL' END
FROM staging.product_map m
WHERE NOT EXISTS (SELECT 1 FROM staging.stg_products s WHERE s.product_code = m.master_product_code)
UNION ALL
SELECT 'near-duplicate records merged (log)', COALESCE(MAX(rows_affected), 0),
       CASE WHEN COALESCE(MAX(rows_affected), 0) = 8 THEN 'PASS' ELSE 'FAIL' END
FROM staging.cleaning_log WHERE script = '08c' AND rule_id = 'PRD-05'
UNION ALL
SELECT 'name variants recapitalised (log)', COALESCE(MAX(rows_affected), 0),
       CASE WHEN COALESCE(MAX(rows_affected), 0) = 15 THEN 'PASS' ELSE 'FAIL' END
FROM staging.cleaning_log WHERE script = '08c' AND rule_id = 'PRD-01'
UNION ALL
SELECT 'specifications converted to the standard unit (log)', COALESCE(MAX(rows_affected), 0),
       CASE WHEN COALESCE(MAX(rows_affected), 0) = 19 THEN 'PASS' ELSE 'FAIL' END
FROM staging.cleaning_log WHERE script = '08c' AND rule_id = 'PRD-03'
UNION ALL
SELECT 'dates converted from non-standard formats (log)', COALESCE(MAX(rows_affected), 0),
       CASE WHEN COALESCE(MAX(rows_affected), 0) = 10 THEN 'PASS' ELSE 'FAIL' END
FROM staging.cleaning_log WHERE script = '08c' AND rule_id = 'PRD-02'
UNION ALL
SELECT 'staged names that are not standard', COUNT(*),
       CASE WHEN COUNT(*) = 0 THEN 'PASS' ELSE 'FAIL' END
FROM staging.stg_products
WHERE product_name ~ '[[:space:]]{2}'
   OR (product_name = UPPER(product_name) AND product_name ~ '[A-Za-z]{3,}')
UNION ALL
SELECT 'staged specs outside the category price-band categories that should have one', COUNT(*),
       CASE WHEN COUNT(*) = 4 THEN 'PASS' ELSE 'FAIL' END
FROM staging.stg_products WHERE spec_value IS NULL
UNION ALL
SELECT 'inverter specs stored in watts instead of kilowatts', COUNT(*),
       CASE WHEN COUNT(*) = 0 THEN 'PASS' ELSE 'FAIL' END
FROM staging.stg_products WHERE category_code = 'INVERTER' AND spec_unit <> 'kW'
UNION ALL
SELECT 'panel or light specs not stored in watts', COUNT(*),
       CASE WHEN COUNT(*) = 0 THEN 'PASS' ELSE 'FAIL' END
FROM staging.stg_products WHERE category_code IN ('PANEL', 'LIGHT') AND spec_unit <> 'W'
UNION ALL
SELECT 'products rejected', COUNT(*),
       CASE WHEN COUNT(*) = 0 THEN 'PASS' ELSE 'FAIL' END
FROM staging.rejects WHERE raw_table = 'products';
