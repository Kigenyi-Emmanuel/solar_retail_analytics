-- ============================================================
-- Stage 6d: Raw products with planted errors
-- Run while connected to the "solar_retail_analytics" database,
-- after Stage 6c. Safe to run more than once.
--
-- 1. Copies the 190 clean products into raw.products.
-- 2. Plants errors (counts are the register rate times the number of rows,
--    rounded):
--      near-duplicate records   4 percent of 190 products       = 8
--      product name variants    8 percent of 190 products       = 15
--      mixed units             10 percent of 186 spec values    = 19
--      date-format errors       5 percent of 198 raw rows       = 10
--    Every error is logged in answer_key.planted_errors.
-- ============================================================

-- ------------------------------------------------------------
-- 1. Clean raw copy
-- ------------------------------------------------------------
INSERT INTO raw.products
    (product_code, product_name, category_label, brand_label, spec_text,
     supplier_code, list_price_text, online_price_shown_text, introduced_date_text)
SELECT t.product_code,
       t.product_name,
       pc.category_name,
       b.brand_name,
       CASE WHEN t.spec_value IS NULL THEN NULL
            ELSE t.spec_value::TEXT || ' ' || t.spec_unit END,
       t.supplier_code,
       t.list_price_kes::TEXT,
       CASE WHEN t.price_shown_online THEN 'Yes' ELSE 'No' END,
       t.introduced_date::TEXT
FROM answer_key.products_truth t
JOIN core.product_categories pc ON pc.category_code = t.category_code
LEFT JOIN core.brands b ON b.brand_code = t.brand_code
WHERE NOT EXISTS (SELECT 1 FROM raw.products)
ORDER BY t.product_code;

-- ------------------------------------------------------------
-- 2. Plant errors (runs once, all or nothing)
-- ------------------------------------------------------------
DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM answer_key.planted_errors
                   WHERE raw_table = 'products'
                     AND error_type IN ('near_duplicate_product', 'name_variant', 'mixed_units')) THEN

        -- A. Near-duplicate records: second record, new code, brand moved to the end
        WITH chosen AS (
            SELECT r.product_code AS canon, r.product_name, r.category_label, r.brand_label,
                   r.spec_text, r.supplier_code, r.list_price_text,
                   r.online_price_shown_text, r.introduced_date_text,
                   split_part(r.product_code, '-', 1) AS prefix,
                   ROW_NUMBER() OVER (ORDER BY answer_key.pr('NEARDUP-' || r.product_code),
                                      r.product_code) AS rn
            FROM raw.products r
        ),
        picked AS (
            SELECT c.*,
                   ROW_NUMBER() OVER (PARTITION BY c.prefix ORDER BY c.rn) AS rn_in_prefix
            FROM chosen c
            WHERE c.rn <= (SELECT ROUND(0.04 * COUNT(*))::INT FROM raw.products)
        ),
        coded AS (
            SELECT p.*,
                   p.prefix || '-' || LPAD(
                       ((SELECT MAX(split_part(r2.product_code, '-', 2)::INT)
                         FROM raw.products r2
                         WHERE split_part(r2.product_code, '-', 1) = p.prefix)
                        + p.rn_in_prefix)::TEXT, 3, '0') AS new_code
            FROM picked p
        ),
        ins AS (
            INSERT INTO raw.products
                (product_code, product_name, category_label, brand_label, spec_text,
                 supplier_code, list_price_text, online_price_shown_text, introduced_date_text)
            SELECT k.new_code,
                   CASE WHEN k.brand_label IS NOT NULL
                        THEN SUBSTR(k.product_name, LENGTH(k.brand_label) + 2) || ' ' || k.brand_label
                        ELSE k.product_name || ' set' END,
                   k.category_label, k.brand_label, k.spec_text, k.supplier_code,
                   k.list_price_text, k.online_price_shown_text, k.introduced_date_text
            FROM coded k
            RETURNING raw_row_id, product_code
        )
        INSERT INTO answer_key.planted_errors
            (raw_table, raw_row_id, column_name, error_type, raw_value, correct_value)
        SELECT 'products', ins.raw_row_id, 'product_code', 'near_duplicate_product',
               ins.product_code, k.canon
        FROM ins
        JOIN coded k ON k.new_code = ins.product_code;

        -- B. Product name variants: upper case, lower case or double space
        WITH ranked AS (
            SELECT r.raw_row_id, r.product_name AS correct_text,
                   ROW_NUMBER() OVER (ORDER BY answer_key.pr('NAMEVAR-' || r.product_code),
                                      r.product_code) AS rn
            FROM raw.products r
            WHERE r.product_code IN (SELECT product_code FROM answer_key.products_truth)
              AND r.product_code NOT IN (SELECT correct_value FROM answer_key.planted_errors
                                         WHERE raw_table = 'products'
                                           AND error_type = 'near_duplicate_product')
        ),
        chosen AS (
            SELECT * FROM ranked
            WHERE rn <= (SELECT ROUND(0.08 * COUNT(*))::INT FROM answer_key.products_truth)
        ),
        upd AS (
            UPDATE raw.products r
            SET product_name = CASE (c.rn % 3)
                    WHEN 0 THEN UPPER(c.correct_text)
                    WHEN 1 THEN LOWER(c.correct_text)
                    ELSE        REGEXP_REPLACE(c.correct_text, ' ', '  ')
                END
            FROM chosen c
            WHERE r.raw_row_id = c.raw_row_id
            RETURNING r.raw_row_id, c.correct_text, r.product_name AS bad_text
        )
        INSERT INTO answer_key.planted_errors
            (raw_table, raw_row_id, column_name, error_type, raw_value, correct_value)
        SELECT 'products', raw_row_id, 'product_name', 'name_variant', bad_text, correct_text
        FROM upd;

        -- C. Mixed units: W to kW, kW to W, Ah to kAh
        WITH ranked AS (
            SELECT r.raw_row_id, r.spec_text AS correct_text,
                   t.spec_value, t.spec_unit,
                   ROW_NUMBER() OVER (ORDER BY answer_key.pr('UNITS-' || r.product_code),
                                      r.product_code) AS rn
            FROM raw.products r
            JOIN answer_key.products_truth t ON t.product_code = r.product_code
            WHERE t.spec_unit IN ('W', 'kW', 'Ah')
        ),
        chosen AS (
            SELECT * FROM ranked
            WHERE rn <= (SELECT ROUND(0.10 * COUNT(spec_value))::INT FROM answer_key.products_truth)
        ),
        upd AS (
            UPDATE raw.products r
            SET spec_text = CASE c.spec_unit
                    WHEN 'W'  THEN RTRIM(RTRIM((c.spec_value / 1000)::TEXT, '0'), '.') || ' kW'
                    WHEN 'kW' THEN (c.spec_value * 1000)::BIGINT::TEXT || ' W'
                    WHEN 'Ah' THEN RTRIM(RTRIM((c.spec_value / 1000)::TEXT, '0'), '.') || ' kAh'
                END
            FROM chosen c
            WHERE r.raw_row_id = c.raw_row_id
            RETURNING r.raw_row_id, c.correct_text, r.spec_text AS bad_text
        )
        INSERT INTO answer_key.planted_errors
            (raw_table, raw_row_id, column_name, error_type, raw_value, correct_value)
        SELECT 'products', raw_row_id, 'spec_text', 'mixed_units', bad_text, correct_text
        FROM upd;

        -- D. Date-format errors: 5 percent of all raw rows
        WITH ranked AS (
            SELECT raw_row_id, introduced_date_text AS correct_text,
                   ROW_NUMBER() OVER (ORDER BY answer_key.pr('DATEERR-products-' || raw_row_id),
                                      raw_row_id) AS rn
            FROM raw.products
        ),
        chosen AS (
            SELECT * FROM ranked
            WHERE rn <= (SELECT ROUND(0.05 * COUNT(*))::INT FROM raw.products)
        ),
        upd AS (
            UPDATE raw.products r
            SET introduced_date_text = answer_key.date_error_text(
                    c.correct_text::DATE, 'DATEFMT-products-' || r.raw_row_id)
            FROM chosen c
            WHERE r.raw_row_id = c.raw_row_id
            RETURNING r.raw_row_id, c.correct_text, r.introduced_date_text AS bad_text
        )
        INSERT INTO answer_key.planted_errors
            (raw_table, raw_row_id, column_name, error_type, raw_value, correct_value)
        SELECT 'products', raw_row_id, 'introduced_date_text', 'text_date_format',
               bad_text, correct_text
        FROM upd;
    END IF;
END $$;

-- ------------------------------------------------------------
-- 3. Stage 6d checks (expected: 12 rows, all PASS)
-- ------------------------------------------------------------
SELECT 'raw products (190 plus 8 duplicates)' AS check_name, COUNT(*) AS result,
       CASE WHEN COUNT(*) = 198 THEN 'PASS' ELSE 'FAIL' END AS status
FROM raw.products
UNION ALL
SELECT 'near-duplicate errors logged', COUNT(*),
       CASE WHEN COUNT(*) = 8 THEN 'PASS' ELSE 'FAIL' END
FROM answer_key.planted_errors
WHERE raw_table = 'products' AND error_type = 'near_duplicate_product'
UNION ALL
SELECT 'name variant errors logged', COUNT(*),
       CASE WHEN COUNT(*) = 15 THEN 'PASS' ELSE 'FAIL' END
FROM answer_key.planted_errors
WHERE raw_table = 'products' AND error_type = 'name_variant'
UNION ALL
SELECT 'mixed unit errors logged', COUNT(*),
       CASE WHEN COUNT(*) = 19 THEN 'PASS' ELSE 'FAIL' END
FROM answer_key.planted_errors
WHERE raw_table = 'products' AND error_type = 'mixed_units'
UNION ALL
SELECT 'product date errors logged', COUNT(*),
       CASE WHEN COUNT(*) = 10 THEN 'PASS' ELSE 'FAIL' END
FROM answer_key.planted_errors
WHERE raw_table = 'products' AND error_type = 'text_date_format'
UNION ALL
SELECT 'raw rows matching a truth product code', COUNT(*),
       CASE WHEN COUNT(*) = 190 THEN 'PASS' ELSE 'FAIL' END
FROM raw.products r
WHERE r.product_code IN (SELECT product_code FROM answer_key.products_truth)
UNION ALL
SELECT 'duplicate canonical codes missing from truth', COUNT(*),
       CASE WHEN COUNT(*) = 0 THEN 'PASS' ELSE 'FAIL' END
FROM answer_key.planted_errors e
WHERE e.raw_table = 'products' AND e.error_type = 'near_duplicate_product'
  AND e.correct_value NOT IN (SELECT product_code FROM answer_key.products_truth)
UNION ALL
SELECT 'duplicate codes that clash with a truth code', COUNT(*),
       CASE WHEN COUNT(*) = 0 THEN 'PASS' ELSE 'FAIL' END
FROM answer_key.planted_errors e
WHERE e.raw_table = 'products' AND e.error_type = 'near_duplicate_product'
  AND e.raw_value IN (SELECT product_code FROM answer_key.products_truth)
UNION ALL
SELECT 'logged errors equal to the correct value', COUNT(*),
       CASE WHEN COUNT(*) = 0 THEN 'PASS' ELSE 'FAIL' END
FROM answer_key.planted_errors
WHERE raw_table = 'products'
  AND error_type IN ('name_variant', 'mixed_units', 'text_date_format')
  AND raw_value = correct_value
UNION ALL
SELECT 'truth products with an altered name but no logged error', COUNT(*),
       CASE WHEN COUNT(*) = 0 THEN 'PASS' ELSE 'FAIL' END
FROM raw.products r
JOIN answer_key.products_truth t ON t.product_code = r.product_code
WHERE r.product_name <> t.product_name
  AND NOT EXISTS (SELECT 1 FROM answer_key.planted_errors e
                  WHERE e.raw_table = 'products' AND e.raw_row_id = r.raw_row_id
                    AND e.error_type = 'name_variant')
UNION ALL
SELECT 'original products without a spec', COUNT(*),
       CASE WHEN COUNT(*) = 4 THEN 'PASS' ELSE 'FAIL' END
FROM raw.products
WHERE spec_text IS NULL
  AND product_code IN (SELECT product_code FROM answer_key.products_truth)
UNION ALL
SELECT 'raw rows without a supplier', COUNT(*),
       CASE WHEN COUNT(*) = 0 THEN 'PASS' ELSE 'FAIL' END
FROM raw.products WHERE supplier_code IS NULL;
