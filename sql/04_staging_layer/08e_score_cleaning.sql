-- ============================================================
-- Stage 8e: Score the cleaning against the answer key
-- Run while connected to the "solar_retail_analytics" database,
-- after Stage 8d. Safe to run more than once. Creates views only; it
-- changes no data.
--
-- This is the only stage that reads answer_key.planted_errors. The
-- staging layer never read it. Each planted error is compared with what
-- the staging layer produced for the same raw row:
--   text_date_format        staged date equals the correct date
--   name_variant            staged name equals the correct name
--   mixed_units             staged value and unit equal the correct ones
--   near_duplicate_product  the duplicate code maps to the original code
--   duplicate_customer      the duplicate code maps to the original code
-- A planted error whose raw row was rejected or lost counts as missed.
--
-- Second part: "unplanted changes" counts staging changes that were NOT
-- caused by a planted error (a name, unit, date or merge that staging
-- altered although the raw value was already right). A cleaning process
-- that fixes everything by also damaging good data is not good, so both
-- numbers are reported.
--
-- Limits, stated plainly: the errors and the cleaning rules were written
-- by the same author, so a full score shows the rules work on these
-- error patterns. It does not show they would catch error patterns not
-- in this catalogue. Five of the ten catalogued error types were not
-- planted (the transaction tables were generated clean) and are reported
-- with a count of zero, not as passed.
-- ============================================================
CREATE SCHEMA IF NOT EXISTS analysis;

-- ------------------------------------------------------------
-- 1. One row per planted error, with whether staging got it right
-- ------------------------------------------------------------
CREATE OR REPLACE VIEW analysis.v_planted_error_results AS
SELECT e.error_id, e.raw_table, e.raw_row_id, e.error_type, e.raw_value, e.correct_value,
       COALESCE(
         CASE
           WHEN e.error_type = 'text_date_format' AND e.raw_table = 'customers' THEN
                (SELECT c.created_date = e.correct_value::DATE
                 FROM staging.v_customers_clean c WHERE c.raw_row_id = e.raw_row_id)
           WHEN e.error_type = 'text_date_format' AND e.raw_table = 'products' THEN
                (SELECT p.introduced_date = e.correct_value::DATE
                 FROM staging.v_products_clean p WHERE p.raw_row_id = e.raw_row_id)
           WHEN e.error_type = 'text_date_format' AND e.raw_table = 'promotions' THEN
                (SELECT s.start_date = e.correct_value::DATE
                 FROM staging.stg_promotions s WHERE s.raw_row_id = e.raw_row_id)
           WHEN e.error_type = 'name_variant' THEN
                (SELECT p.std_name = e.correct_value
                 FROM staging.v_products_clean p WHERE p.raw_row_id = e.raw_row_id)
           WHEN e.error_type = 'mixed_units' THEN
                (SELECT p.spec_value = (regexp_match(e.correct_value, '^([0-9]+(?:\.[0-9]+)?) (\S+)$'))[1]::NUMERIC
                    AND p.spec_unit  = (regexp_match(e.correct_value, '^([0-9]+(?:\.[0-9]+)?) (\S+)$'))[2]
                 FROM staging.v_products_clean p WHERE p.raw_row_id = e.raw_row_id)
           WHEN e.error_type = 'near_duplicate_product' THEN
                (SELECT m.master_product_code = e.correct_value
                 FROM staging.product_map m WHERE m.raw_product_code = e.raw_value)
           WHEN e.error_type = 'duplicate_customer' THEN
                (SELECT m.master_customer_code = e.correct_value
                 FROM staging.customer_map m WHERE m.raw_customer_code = e.raw_value)
         END, FALSE) AS fixed_correctly
FROM answer_key.planted_errors e;

-- ------------------------------------------------------------
-- 2. Scorecard: one row per catalogued error type
-- ------------------------------------------------------------
CREATE OR REPLACE VIEW analysis.v_cleaning_scorecard AS
SELECT c.error_type,
       c.applies_to_table,
       COUNT(r.error_id)::INT AS planted,
       COUNT(r.error_id) FILTER (WHERE r.fixed_correctly)::INT AS fixed_correctly,
       COUNT(r.error_id) FILTER (WHERE NOT r.fixed_correctly)::INT AS missed,
       CASE WHEN COUNT(r.error_id) = 0 THEN NULL
            ELSE ROUND(100.0 * COUNT(r.error_id) FILTER (WHERE r.fixed_correctly) / COUNT(r.error_id), 1)
       END AS fix_rate_pct,
       CASE WHEN COUNT(r.error_id) = 0 THEN 'not planted' ELSE 'scored' END AS status
FROM answer_key.error_type_catalog c
LEFT JOIN analysis.v_planted_error_results r ON r.error_type = c.error_type
GROUP BY c.error_type, c.applies_to_table;

-- ------------------------------------------------------------
-- 3. Unplanted changes: staging altered something that was already right
-- ------------------------------------------------------------
CREATE OR REPLACE VIEW analysis.v_unplanted_changes AS
SELECT 'product names changed without a planted name error' AS measure, COUNT(*)::INT AS cases
FROM raw.products r
JOIN staging.v_products_clean c ON c.raw_row_id = r.raw_row_id
WHERE c.std_name IS DISTINCT FROM r.product_name
  AND NOT EXISTS (SELECT 1 FROM answer_key.planted_errors e
                  WHERE e.raw_table = 'products' AND e.raw_row_id = r.raw_row_id
                    AND e.error_type = 'name_variant')
UNION ALL
SELECT 'product specifications changed without a planted unit error', COUNT(*)::INT
FROM raw.products r
JOIN staging.v_products_clean c ON c.raw_row_id = r.raw_row_id
CROSS JOIN LATERAL (SELECT regexp_match(r.spec_text, '^([0-9]+(?:\.[0-9]+)?) (\S+)$') AS m) x
WHERE r.spec_text IS NOT NULL
  AND (c.spec_value IS DISTINCT FROM (x.m)[1]::NUMERIC OR c.spec_unit IS DISTINCT FROM (x.m)[2])
  AND NOT EXISTS (SELECT 1 FROM answer_key.planted_errors e
                  WHERE e.raw_table = 'products' AND e.raw_row_id = r.raw_row_id
                    AND e.error_type = 'mixed_units')
UNION ALL
SELECT 'product dates changed without a planted date error', COUNT(*)::INT
FROM raw.products r
JOIN staging.v_products_clean c ON c.raw_row_id = r.raw_row_id
WHERE r.introduced_date_text ~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$'
  AND c.introduced_date IS DISTINCT FROM staging.parse_date(r.introduced_date_text)
UNION ALL
SELECT 'customer dates changed without a planted date error', COUNT(*)::INT
FROM raw.customers r
JOIN staging.v_customers_clean c ON c.raw_row_id = r.raw_row_id
WHERE r.created_date_text ~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$'
  AND c.created_date IS DISTINCT FROM staging.parse_date(r.created_date_text)
UNION ALL
SELECT 'products merged that were not planted duplicates', COUNT(*)::INT
FROM staging.product_map m
WHERE m.raw_product_code <> m.master_product_code
  AND NOT EXISTS (SELECT 1 FROM answer_key.planted_errors e
                  WHERE e.raw_table = 'products' AND e.error_type = 'near_duplicate_product'
                    AND e.raw_value = m.raw_product_code)
UNION ALL
SELECT 'customers merged that were not planted duplicates', COUNT(*)::INT
FROM staging.customer_map m
WHERE m.raw_customer_code <> m.master_customer_code
  AND NOT EXISTS (SELECT 1 FROM answer_key.planted_errors e
                  WHERE e.raw_table = 'customers' AND e.error_type = 'duplicate_customer'
                    AND e.raw_value = m.raw_customer_code);

-- ------------------------------------------------------------
-- 4. Stage 8e checks (expected: 9 rows; 8 PASS and 1 INFO)
--    To see the scorecard itself, run these two lines on their own:
--      SELECT * FROM analysis.v_cleaning_scorecard ORDER BY error_type;
--      SELECT * FROM analysis.v_unplanted_changes;
-- ------------------------------------------------------------
SELECT 'error types in the scorecard' AS check_name, COUNT(*)::NUMERIC AS result,
       CASE WHEN COUNT(*) = 10 THEN 'PASS' ELSE 'FAIL' END AS status
FROM analysis.v_cleaning_scorecard
UNION ALL
SELECT 'planted errors scored (90 + 155 + 8 + 15 + 19 + 10 + 1)', COALESCE(SUM(planted), 0),
       CASE WHEN COALESCE(SUM(planted), 0) = 298 THEN 'PASS' ELSE 'FAIL' END
FROM analysis.v_cleaning_scorecard
UNION ALL
SELECT 'duplicate_customer: planted errors missed', missed,
       CASE WHEN planted = 90 AND missed = 0 THEN 'PASS' ELSE 'FAIL' END
FROM analysis.v_cleaning_scorecard WHERE error_type = 'duplicate_customer'
UNION ALL
SELECT 'near_duplicate_product: planted errors missed', missed,
       CASE WHEN planted = 8 AND missed = 0 THEN 'PASS' ELSE 'FAIL' END
FROM analysis.v_cleaning_scorecard WHERE error_type = 'near_duplicate_product'
UNION ALL
SELECT 'name_variant: planted errors missed', missed,
       CASE WHEN planted = 15 AND missed = 0 THEN 'PASS' ELSE 'FAIL' END
FROM analysis.v_cleaning_scorecard WHERE error_type = 'name_variant'
UNION ALL
SELECT 'mixed_units: planted errors missed', missed,
       CASE WHEN planted = 19 AND missed = 0 THEN 'PASS' ELSE 'FAIL' END
FROM analysis.v_cleaning_scorecard WHERE error_type = 'mixed_units'
UNION ALL
SELECT 'text_date_format: planted errors missed', missed,
       CASE WHEN planted = 166 AND missed = 0 THEN 'PASS' ELSE 'FAIL' END
FROM analysis.v_cleaning_scorecard WHERE error_type = 'text_date_format'
UNION ALL
SELECT 'unplanted changes (good data altered or wrongly merged)', COALESCE(SUM(cases), 0),
       CASE WHEN COALESCE(SUM(cases), 0) = 0 THEN 'PASS' ELSE 'FAIL' END
FROM analysis.v_unplanted_changes
UNION ALL
SELECT 'catalogued error types with none planted (not tested)', COUNT(*), 'INFO'
FROM analysis.v_cleaning_scorecard WHERE planted = 0;
