-- ============================================================
-- Stage 8a: Staging foundation, exchange rates, suppliers, promotions
-- Run while connected to the "solar_retail_analytics" database,
-- after Stage 7e. Safe to run more than once.
--
-- The staging layer reads only the raw layer. It never reads the
-- answer_key schema; the answer key is used only to score the result
-- (a later stage).
--
-- 1. Control tables: a rule catalogue, a cleaning log and a rejects table.
-- 2. A date parser that reads four text formats, day first.
-- 3. Typed, cleaned staging tables for exchange rates, suppliers and
--    promotions, with the rows removed or rejected recorded.
-- ============================================================

-- ------------------------------------------------------------
-- 1. Control tables
-- ------------------------------------------------------------
CREATE TABLE IF NOT EXISTS staging.cleaning_rules (
    rule_id      TEXT PRIMARY KEY,
    raw_table    TEXT NOT NULL,
    rule_type    TEXT NOT NULL CHECK (rule_type IN ('convert', 'clean', 'validate', 'merge', 'reject')),
    description  TEXT NOT NULL
);

CREATE TABLE IF NOT EXISTS staging.cleaning_log (
    log_id         BIGSERIAL PRIMARY KEY,
    script         TEXT NOT NULL,
    rule_id        TEXT NOT NULL REFERENCES staging.cleaning_rules (rule_id),
    rows_in        INTEGER NOT NULL,
    rows_affected  INTEGER NOT NULL,
    rows_rejected  INTEGER NOT NULL DEFAULT 0,
    logged_at      TIMESTAMP NOT NULL DEFAULT now(),
    UNIQUE (script, rule_id)
);

CREATE TABLE IF NOT EXISTS staging.rejects (
    reject_id   BIGSERIAL PRIMARY KEY,
    raw_table   TEXT NOT NULL,
    raw_row_id  BIGINT NOT NULL,
    rule_id     TEXT NOT NULL REFERENCES staging.cleaning_rules (rule_id),
    reason      TEXT NOT NULL,
    raw_value   TEXT
);

INSERT INTO staging.cleaning_rules (rule_id, raw_table, rule_type, description) VALUES
('FX-01',  'fx_rates',   'convert', 'Convert the day-first date text (dd/mm/yyyy) into a date'),
('FX-02',  'fx_rates',   'convert', 'Map the currency label US DOLLAR to the code USD'),
('FX-03',  'fx_rates',   'clean',   'Remove exact duplicate date rows, keeping the first'),
('FX-04',  'fx_rates',   'reject',  'Reject dates that carry different rates'),
('FX-05',  'fx_rates',   'reject',  'Reject rows with an unreadable date, currency or rate'),
('SUP-01', 'suppliers',  'convert', 'Convert lead time text into whole days'),
('SUP-02', 'suppliers',  'reject',  'Reject suppliers with an unknown origin or currency, or an invalid lead time'),
('PRM-01', 'promotions', 'convert', 'Read dates written in any of four formats, day first, into dates'),
('PRM-02', 'promotions', 'convert', 'Map the category label to the category code'),
('PRM-03', 'promotions', 'reject',  'Reject promotions with an unreadable date, an end before the start, or a discount outside 1 to 90 percent')
ON CONFLICT (rule_id) DO NOTHING;

-- ------------------------------------------------------------
-- 2. Date parser: yyyy-mm-dd, dd/mm/yyyy, dd-Mon-yyyy, d Month yyyy.
--    Slash dates are read day first, as in the exchange rate file.
--    Month names are read in English. Unreadable text gives NULL.
-- ------------------------------------------------------------
CREATE OR REPLACE FUNCTION staging.parse_date(t TEXT)
RETURNS DATE
LANGUAGE plpgsql
STABLE
AS $$
BEGIN
    IF t IS NULL THEN
        RETURN NULL;
    END IF;
    IF t ~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' THEN
        RETURN to_date(t, 'YYYY-MM-DD');
    ELSIF t ~ '^[0-9]{2}/[0-9]{2}/[0-9]{4}$' THEN
        RETURN to_date(t, 'DD/MM/YYYY');
    ELSIF t ~ '^[0-9]{2}-[A-Za-z]{3}-[0-9]{4}$' THEN
        RETURN to_date(t, 'DD-Mon-YYYY');
    ELSIF t ~ '^[0-9]{1,2} [A-Za-z]+ [0-9]{4}$' THEN
        RETURN to_date(t, 'DD Month YYYY');
    END IF;
    RETURN NULL;
EXCEPTION WHEN others THEN
    RETURN NULL;
END;
$$;

-- ------------------------------------------------------------
-- 3a. Exchange rates
-- ------------------------------------------------------------
CREATE TABLE IF NOT EXISTS staging.stg_fx_rates (
    fx_date        DATE PRIMARY KEY,
    currency_code  TEXT NOT NULL REFERENCES core.currencies (currency_code),
    rate           NUMERIC(10,4) NOT NULL CHECK (rate > 0),
    raw_row_id     BIGINT NOT NULL
);

-- Rows that cannot be read at all (rule FX-05)
INSERT INTO staging.rejects (raw_table, raw_row_id, rule_id, reason, raw_value)
SELECT 'fx_rates', r.raw_row_id, 'FX-05', 'Unreadable date, currency or rate',
       r.rate_date_text || ' | ' || r.currency_pair_text || ' | ' || r.rate_text
FROM raw.fx_rates r
WHERE r.source_batch = 'cbk_file_v1'
  AND (staging.parse_date(r.rate_date_text) IS NULL
       OR BTRIM(r.currency_pair_text) <> 'US DOLLAR'
       OR r.rate_text !~ '^[0-9]+(\.[0-9]+)?$')
  AND NOT EXISTS (SELECT 1 FROM staging.rejects x
                  WHERE x.raw_table = 'fx_rates' AND x.raw_row_id = r.raw_row_id AND x.rule_id = 'FX-05');

-- Dates that carry different rates (rule FX-04)
INSERT INTO staging.rejects (raw_table, raw_row_id, rule_id, reason, raw_value)
SELECT 'fx_rates', r.raw_row_id, 'FX-04', 'Same date with different rates',
       r.rate_date_text || ' | ' || r.rate_text
FROM raw.fx_rates r
WHERE r.source_batch = 'cbk_file_v1'
  AND staging.parse_date(r.rate_date_text) IN (
        SELECT staging.parse_date(c.rate_date_text)
        FROM raw.fx_rates c
        WHERE c.source_batch = 'cbk_file_v1'
          AND staging.parse_date(c.rate_date_text) IS NOT NULL
          AND c.rate_text ~ '^[0-9]+(\.[0-9]+)?$'
        GROUP BY staging.parse_date(c.rate_date_text)
        HAVING COUNT(DISTINCT c.rate_text::NUMERIC) > 1)
  AND NOT EXISTS (SELECT 1 FROM staging.rejects x
                  WHERE x.raw_table = 'fx_rates' AND x.raw_row_id = r.raw_row_id AND x.rule_id = 'FX-04');

INSERT INTO staging.stg_fx_rates (fx_date, currency_code, rate, raw_row_id)
SELECT DISTINCT ON (o.fx_date) o.fx_date, 'USD', o.rate, o.raw_row_id
FROM (
    SELECT r.raw_row_id,
           staging.parse_date(r.rate_date_text) AS fx_date,
           CASE WHEN r.rate_text ~ '^[0-9]+(\.[0-9]+)?$' THEN r.rate_text::NUMERIC END AS rate
    FROM raw.fx_rates r
    WHERE r.source_batch = 'cbk_file_v1'
      AND BTRIM(r.currency_pair_text) = 'US DOLLAR'
) o
WHERE o.fx_date IS NOT NULL
  AND o.rate IS NOT NULL AND o.rate > 0
  AND NOT EXISTS (SELECT 1 FROM staging.rejects x
                  WHERE x.raw_table = 'fx_rates' AND x.raw_row_id = o.raw_row_id)
ORDER BY o.fx_date, o.raw_row_id
ON CONFLICT (fx_date) DO NOTHING;

-- ------------------------------------------------------------
-- 3b. Suppliers
-- ------------------------------------------------------------
CREATE TABLE IF NOT EXISTS staging.stg_suppliers (
    supplier_code   TEXT PRIMARY KEY,
    supplier_name   TEXT NOT NULL,
    origin_label    TEXT NOT NULL CHECK (origin_label IN ('Import', 'Local')),
    currency_code   TEXT NOT NULL REFERENCES core.currencies (currency_code),
    lead_time_days  INTEGER NOT NULL CHECK (lead_time_days > 0),
    raw_row_id      BIGINT NOT NULL
);

INSERT INTO staging.stg_suppliers
    (supplier_code, supplier_name, origin_label, currency_code, lead_time_days, raw_row_id)
SELECT BTRIM(r.supplier_code), BTRIM(r.supplier_name), BTRIM(r.origin_label),
       BTRIM(r.currency_label),
       r.typical_lead_time_days_text::INT,
       r.raw_row_id
FROM raw.suppliers r
JOIN core.currencies c ON c.currency_code = BTRIM(r.currency_label)
WHERE BTRIM(r.origin_label) IN ('Import', 'Local')
  AND r.typical_lead_time_days_text ~ '^[0-9]+$'
  AND (CASE WHEN r.typical_lead_time_days_text ~ '^[0-9]+$'
            THEN r.typical_lead_time_days_text::INT END) > 0
ON CONFLICT (supplier_code) DO NOTHING;

INSERT INTO staging.rejects (raw_table, raw_row_id, rule_id, reason, raw_value)
SELECT 'suppliers', r.raw_row_id, 'SUP-02', 'Failed supplier validation', r.supplier_code
FROM raw.suppliers r
WHERE NOT EXISTS (SELECT 1 FROM staging.stg_suppliers s WHERE s.raw_row_id = r.raw_row_id)
  AND NOT EXISTS (SELECT 1 FROM staging.rejects x
                  WHERE x.raw_table = 'suppliers' AND x.raw_row_id = r.raw_row_id AND x.rule_id = 'SUP-02');

-- ------------------------------------------------------------
-- 3c. Promotions
-- ------------------------------------------------------------
CREATE TABLE IF NOT EXISTS staging.stg_promotions (
    promo_code     TEXT PRIMARY KEY,
    promo_name     TEXT NOT NULL,
    category_code  TEXT NOT NULL REFERENCES core.product_categories (category_code),
    discount_pct   NUMERIC(5,2) NOT NULL CHECK (discount_pct BETWEEN 1 AND 90),
    start_date     DATE NOT NULL,
    end_date       DATE NOT NULL,
    raw_row_id     BIGINT NOT NULL,
    CHECK (end_date >= start_date)
);

INSERT INTO staging.stg_promotions
    (promo_code, promo_name, category_code, discount_pct, start_date, end_date, raw_row_id)
SELECT p.promo_code, BTRIM(p.promo_name), pc.category_code, p.disc, p.sd, p.ed, p.raw_row_id
FROM (
    SELECT r.*,
           staging.parse_date(r.start_date_text) AS sd,
           staging.parse_date(r.end_date_text)   AS ed,
           CASE WHEN r.discount_pct_text ~ '^[0-9]+(\.[0-9]+)?$'
                THEN r.discount_pct_text::NUMERIC END AS disc
    FROM raw.promotions r
) p
JOIN core.product_categories pc ON pc.category_name = BTRIM(p.category_label)
WHERE p.sd IS NOT NULL AND p.ed IS NOT NULL AND p.ed >= p.sd
  AND p.disc BETWEEN 1 AND 90
ON CONFLICT (promo_code) DO NOTHING;

INSERT INTO staging.rejects (raw_table, raw_row_id, rule_id, reason, raw_value)
SELECT 'promotions', r.raw_row_id, 'PRM-03', 'Failed promotion validation', r.promo_code
FROM raw.promotions r
WHERE NOT EXISTS (SELECT 1 FROM staging.stg_promotions s WHERE s.raw_row_id = r.raw_row_id)
  AND NOT EXISTS (SELECT 1 FROM staging.rejects x
                  WHERE x.raw_table = 'promotions' AND x.raw_row_id = r.raw_row_id AND x.rule_id = 'PRM-03');

-- ------------------------------------------------------------
-- 4. Cleaning log (written once)
-- ------------------------------------------------------------
INSERT INTO staging.cleaning_log (script, rule_id, rows_in, rows_affected, rows_rejected)
SELECT '08a', v.rule_id, v.rows_in, v.rows_affected, v.rows_rejected
FROM (
    SELECT 'FX-01' AS rule_id,
           (SELECT COUNT(*) FROM raw.fx_rates WHERE source_batch = 'cbk_file_v1')::INT AS rows_in,
           (SELECT COUNT(*) FROM raw.fx_rates
            WHERE source_batch = 'cbk_file_v1'
              AND rate_date_text !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$')::INT AS rows_affected,
           0 AS rows_rejected
    UNION ALL
    SELECT 'FX-02',
           (SELECT COUNT(*) FROM raw.fx_rates WHERE source_batch = 'cbk_file_v1')::INT,
           (SELECT COUNT(*) FROM staging.stg_fx_rates)::INT, 0
    UNION ALL
    SELECT 'FX-03',
           (SELECT COUNT(*) FROM raw.fx_rates WHERE source_batch = 'cbk_file_v1')::INT,
           ((SELECT COUNT(*) FROM raw.fx_rates WHERE source_batch = 'cbk_file_v1')
            - (SELECT COUNT(*) FROM staging.stg_fx_rates)
            - (SELECT COUNT(*) FROM staging.rejects WHERE raw_table = 'fx_rates'))::INT, 0
    UNION ALL
    SELECT 'FX-04',
           (SELECT COUNT(*) FROM raw.fx_rates WHERE source_batch = 'cbk_file_v1')::INT, 0,
           (SELECT COUNT(*) FROM staging.rejects WHERE rule_id = 'FX-04')::INT
    UNION ALL
    SELECT 'FX-05',
           (SELECT COUNT(*) FROM raw.fx_rates WHERE source_batch = 'cbk_file_v1')::INT, 0,
           (SELECT COUNT(*) FROM staging.rejects WHERE rule_id = 'FX-05')::INT
    UNION ALL
    SELECT 'SUP-01', (SELECT COUNT(*) FROM raw.suppliers)::INT,
           (SELECT COUNT(*) FROM staging.stg_suppliers)::INT, 0
    UNION ALL
    SELECT 'SUP-02', (SELECT COUNT(*) FROM raw.suppliers)::INT, 0,
           (SELECT COUNT(*) FROM staging.rejects WHERE rule_id = 'SUP-02')::INT
    UNION ALL
    SELECT 'PRM-01', (SELECT COUNT(*) FROM raw.promotions)::INT,
           (SELECT COUNT(*) FROM raw.promotions
            WHERE start_date_text !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$'
               OR end_date_text   !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$')::INT, 0
    UNION ALL
    SELECT 'PRM-02', (SELECT COUNT(*) FROM raw.promotions)::INT,
           (SELECT COUNT(*) FROM staging.stg_promotions)::INT, 0
    UNION ALL
    SELECT 'PRM-03', (SELECT COUNT(*) FROM raw.promotions)::INT, 0,
           (SELECT COUNT(*) FROM staging.rejects WHERE rule_id = 'PRM-03')::INT
) v
WHERE NOT EXISTS (SELECT 1 FROM staging.cleaning_log WHERE script = '08a');

-- ------------------------------------------------------------
-- 5. Stage 8a checks (expected: 12 rows, all PASS)
-- ------------------------------------------------------------
SELECT 'staging control tables' AS check_name, COUNT(*)::NUMERIC AS result,
       CASE WHEN COUNT(*) = 3 THEN 'PASS' ELSE 'FAIL' END AS status
FROM information_schema.tables
WHERE table_schema = 'staging'
  AND table_name IN ('cleaning_rules', 'cleaning_log', 'rejects')
UNION ALL
SELECT 'rules for exchange rates, suppliers and promotions', COUNT(*),
       CASE WHEN COUNT(*) = 10 THEN 'PASS' ELSE 'FAIL' END
FROM staging.cleaning_rules
WHERE rule_id LIKE 'FX-%' OR rule_id LIKE 'SUP-%' OR rule_id LIKE 'PRM-%'
UNION ALL
SELECT 'staged exchange rates (497 rows less one duplicate)', COUNT(*),
       CASE WHEN COUNT(*) = 496 THEN 'PASS' ELSE 'FAIL' END
FROM staging.stg_fx_rates
UNION ALL
SELECT 'exchange rate dates outside 2024-11-04 to 2026-10-30', COUNT(*),
       CASE WHEN COUNT(*) = 0 THEN 'PASS' ELSE 'FAIL' END
FROM staging.stg_fx_rates
WHERE fx_date < DATE '2024-11-04' OR fx_date > DATE '2026-10-30'
UNION ALL
SELECT 'exchange rate moves of more than 5 percent between published days', COUNT(*),
       CASE WHEN COUNT(*) = 0 THEN 'PASS' ELSE 'FAIL' END
FROM (SELECT rate, LAG(rate) OVER (ORDER BY fx_date) AS prev_rate FROM staging.stg_fx_rates) m
WHERE m.prev_rate IS NOT NULL AND ABS(m.rate - m.prev_rate) / m.prev_rate > 0.05
UNION ALL
SELECT 'duplicate exchange rate rows removed (log)', COALESCE(MAX(rows_affected), 0),
       CASE WHEN COALESCE(MAX(rows_affected), 0) = 1 THEN 'PASS' ELSE 'FAIL' END
FROM staging.cleaning_log WHERE script = '08a' AND rule_id = 'FX-03'
UNION ALL
SELECT 'staged suppliers', COUNT(*),
       CASE WHEN COUNT(*) = 12 THEN 'PASS' ELSE 'FAIL' END
FROM staging.stg_suppliers
UNION ALL
SELECT 'staged promotions', COUNT(*),
       CASE WHEN COUNT(*) = 10 THEN 'PASS' ELSE 'FAIL' END
FROM staging.stg_promotions
UNION ALL
SELECT 'promotions not starting on a Monday (date-reading sanity check)', COUNT(*),
       CASE WHEN COUNT(*) = 0 THEN 'PASS' ELSE 'FAIL' END
FROM staging.stg_promotions WHERE EXTRACT(ISODOW FROM start_date) <> 1
UNION ALL
SELECT 'rows rejected from these three tables', COUNT(*),
       CASE WHEN COUNT(*) = 0 THEN 'PASS' ELSE 'FAIL' END
FROM staging.rejects
WHERE raw_table IN ('fx_rates', 'suppliers', 'promotions')
UNION ALL
SELECT 'cleaning log rows written by this script', COUNT(*),
       CASE WHEN COUNT(*) = 10 THEN 'PASS' ELSE 'FAIL' END
FROM staging.cleaning_log WHERE script = '08a'
UNION ALL
SELECT 'raw suppliers and promotions not accounted for in staging or rejects',
       (SELECT COUNT(*) FROM raw.suppliers)
     + (SELECT COUNT(*) FROM raw.promotions)
     - (SELECT COUNT(*) FROM staging.stg_suppliers)
     - (SELECT COUNT(*) FROM staging.stg_promotions)
     - (SELECT COUNT(*) FROM staging.rejects WHERE raw_table IN ('suppliers', 'promotions')),
       CASE WHEN (SELECT COUNT(*) FROM raw.suppliers) + (SELECT COUNT(*) FROM raw.promotions)
               - (SELECT COUNT(*) FROM staging.stg_suppliers) - (SELECT COUNT(*) FROM staging.stg_promotions)
               - (SELECT COUNT(*) FROM staging.rejects WHERE raw_table IN ('suppliers', 'promotions')) = 0
            THEN 'PASS' ELSE 'FAIL' END;
