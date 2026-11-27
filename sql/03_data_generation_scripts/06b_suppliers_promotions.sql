-- ============================================================
-- Stage 6b: Register rows, suppliers, promotions and supplier assignment
-- Run while connected to the "solar_retail_analytics" database,
-- after Stages 5b and 6a. Safe to run more than once.
--
-- 1. Adds 10 proposed register rows for the rules used in Stage 6.
-- 2. Creates 12 suppliers (9 import, 3 local) and loads raw.suppliers.
-- 3. Creates 10 promotions, loads raw.promotions and plants one date error.
-- 4. Assigns a supplier to every product in answer_key.products_truth.
-- ============================================================

-- ------------------------------------------------------------
-- 1. Register rows (proposed)
-- ------------------------------------------------------------
INSERT INTO core.assumptions_register
    (area, assumption, proposed_value, basis, source_note)
VALUES
('suppliers','Supplier naming and assignment',
 'Neutral labels (Import Supplier 01 to 09, Local Supplier 01 to 03); each brand has one import supplier; products without a brand (accessories, lights, mounting parts, cables) come from local suppliers',
 'assumption','Design rule; real suppliers are unknown'),
('promotions','Promotion schedule',
 '10 promotions from January 2025 to August 2026: heaters 30 to 40 percent, lights 10 to 15, panels 10, inverters 10, batteries 15, accessories 15, controllers 15; each lasts 3 to 4 weeks',
 'assumption','Rates follow the banner percentages seen on the public site; dates and categories are assumed'),
('customers','Customer created dates',
 '40 percent on or before 2024-11-01 (from 2022-01-01); 60 percent spread evenly across the window',
 'assumption','Needed so that sales only use customers that already exist'),
('customers','Customer names',
 'Fictional names built from name lists; business names use fictional trade words',
 'assumption','Design rule for data protection'),
('quality','Planted error counts',
 'Rate multiplied by the number of rows, rounded to the nearest whole number',
 'assumption','Gives exact, checkable counts'),
('quality','Date error formats',
 'dd/mm/yyyy, dd-Mon-yyyy and d Month yyyy; the standard format is yyyy-mm-dd',
 'assumption','Day-first order matches the exchange rate file'),
('quality','Duplicate customer variants',
 'Second record under a new code, with the name in upper case, with a double space, or with a trailing space',
 'assumption','Cleaning demonstration'),
('quality','Near-duplicate product variants',
 'Second record under a new code, with the brand moved to the end of the name',
 'assumption','Cleaning demonstration'),
('quality','Mixed unit conversions',
 'W to kW, kW to W, and Ah to kAh',
 'assumption','Cleaning demonstration'),
('quality','Product name variants',
 'Upper case, lower case or a double space',
 'assumption','Cleaning demonstration')
ON CONFLICT (area, assumption) DO NOTHING;

-- ------------------------------------------------------------
-- 2. Helper: write a standard date in a non-standard text format
-- ------------------------------------------------------------
CREATE OR REPLACE FUNCTION answer_key.date_error_text(d DATE, seed TEXT)
RETURNS TEXT
LANGUAGE SQL
STABLE
AS $$
    SELECT CASE FLOOR(answer_key.pr(seed) * 3)::INT
        WHEN 0 THEN to_char(d, 'DD/MM/YYYY')
        WHEN 1 THEN to_char(d, 'DD-Mon-YYYY')
        ELSE        to_char(d, 'FMDD FMMonth YYYY')
    END
$$;

-- ------------------------------------------------------------
-- 3. Suppliers
-- ------------------------------------------------------------
CREATE TABLE IF NOT EXISTS answer_key.suppliers_truth (
    supplier_code   TEXT PRIMARY KEY,
    supplier_name   TEXT NOT NULL UNIQUE,
    origin_label    TEXT NOT NULL CHECK (origin_label IN ('Import', 'Local')),
    currency_code   TEXT NOT NULL REFERENCES core.currencies (currency_code),
    lead_time_days  INTEGER NOT NULL CHECK (lead_time_days > 0)
);

INSERT INTO answer_key.suppliers_truth
    (supplier_code, supplier_name, origin_label, currency_code, lead_time_days)
SELECT 'IMP-' || LPAD(i::TEXT, 2, '0'),
       'Import Supplier ' || LPAD(i::TEXT, 2, '0'),
       'Import', 'USD',
       30 + FLOOR(answer_key.pr('LEAD-IMP-' || i) * 46)::INT
FROM generate_series(1, 9) AS i
UNION ALL
SELECT 'LOC-' || LPAD(i::TEXT, 2, '0'),
       'Local Supplier ' || LPAD(i::TEXT, 2, '0'),
       'Local', 'KES',
       3 + FLOOR(answer_key.pr('LEAD-LOC-' || i) * 12)::INT
FROM generate_series(1, 3) AS i
ON CONFLICT (supplier_code) DO NOTHING;

INSERT INTO raw.suppliers
    (supplier_code, supplier_name, origin_label, currency_label, typical_lead_time_days_text)
SELECT supplier_code, supplier_name, origin_label, currency_code, lead_time_days::TEXT
FROM answer_key.suppliers_truth
WHERE NOT EXISTS (SELECT 1 FROM raw.suppliers)
ORDER BY supplier_code;

-- ------------------------------------------------------------
-- 4. Promotions
-- ------------------------------------------------------------
CREATE TABLE IF NOT EXISTS answer_key.promotions_truth (
    promo_code     TEXT PRIMARY KEY,
    promo_name     TEXT NOT NULL UNIQUE,
    category_code  TEXT NOT NULL REFERENCES core.product_categories (category_code),
    discount_pct   NUMERIC(5,2) NOT NULL CHECK (discount_pct BETWEEN 1 AND 90),
    start_date     DATE NOT NULL,
    end_date       DATE NOT NULL,
    CHECK (end_date >= start_date)
);

INSERT INTO answer_key.promotions_truth
    (promo_code, promo_name, category_code, discount_pct, start_date, end_date)
VALUES
    ('P01', 'Heater Season Sale',     'HEATER',     30, DATE '2025-01-13', DATE '2025-02-09'),
    ('P02', 'Street Light Promotion', 'LIGHT',      10, DATE '2025-03-10', DATE '2025-03-30'),
    ('P03', 'Panel Promotion',        'PANEL',      10, DATE '2025-05-05', DATE '2025-05-25'),
    ('P04', 'Garden Light Promotion', 'LIGHT',      15, DATE '2025-06-16', DATE '2025-07-06'),
    ('P05', 'Inverter Promotion',     'INVERTER',   10, DATE '2025-08-11', DATE '2025-08-31'),
    ('P06', 'Heater Mid-year Sale',   'HEATER',     40, DATE '2025-10-06', DATE '2025-11-02'),
    ('P07', 'Battery Promotion',      'BATTERY',    15, DATE '2025-12-01', DATE '2025-12-21'),
    ('P08', 'Accessories Clearance',  'ACCESSORY',  15, DATE '2026-02-02', DATE '2026-02-22'),
    ('P09', 'Controller Promotion',   'CONTROLLER', 15, DATE '2026-04-13', DATE '2026-05-03'),
    ('P10', 'Heater Winter Sale',     'HEATER',     40, DATE '2026-08-03', DATE '2026-08-30')
ON CONFLICT (promo_code) DO NOTHING;

INSERT INTO raw.promotions
    (promo_code, promo_name, category_label, discount_pct_text, start_date_text, end_date_text)
SELECT p.promo_code, p.promo_name, pc.category_name,
       p.discount_pct::INT::TEXT, p.start_date::TEXT, p.end_date::TEXT
FROM answer_key.promotions_truth p
JOIN core.product_categories pc ON pc.category_code = p.category_code
WHERE NOT EXISTS (SELECT 1 FROM raw.promotions)
ORDER BY p.promo_code;

-- Plant date-format errors: 5 percent of the 20 date values = 1 value
DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM answer_key.planted_errors
                   WHERE raw_table = 'promotions' AND error_type = 'text_date_format') THEN
        WITH chosen AS (
            SELECT raw_row_id, start_date_text AS correct_text
            FROM raw.promotions
            ORDER BY answer_key.pr('DATEERR-promotions-' || raw_row_id), raw_row_id
            LIMIT 1
        ),
        upd AS (
            UPDATE raw.promotions p
            SET start_date_text = answer_key.date_error_text(
                    c.correct_text::DATE, 'DATEFMT-promotions-' || p.raw_row_id)
            FROM chosen c
            WHERE p.raw_row_id = c.raw_row_id
            RETURNING p.raw_row_id, c.correct_text, p.start_date_text AS bad_text
        )
        INSERT INTO answer_key.planted_errors
            (raw_table, raw_row_id, column_name, error_type, raw_value, correct_value)
        SELECT 'promotions', raw_row_id, 'start_date_text', 'text_date_format',
               bad_text, correct_text
        FROM upd;
    END IF;
END $$;

-- ------------------------------------------------------------
-- 5. Assign a supplier to every product
--    Branded products: one import supplier per brand (brands taken in
--    alphabetical order, cycling through the 9 import suppliers).
--    Unbranded products: local suppliers, cycling through the 3.
-- ------------------------------------------------------------
ALTER TABLE answer_key.products_truth
    ADD COLUMN IF NOT EXISTS supplier_code TEXT REFERENCES answer_key.suppliers_truth (supplier_code);

UPDATE answer_key.products_truth t
SET supplier_code = x.sup
FROM (
    SELECT t2.product_code,
           COALESCE(bm.sup, lm.sup) AS sup
    FROM answer_key.products_truth t2
    LEFT JOIN (
        SELECT brand_code,
               'IMP-' || LPAD((((ROW_NUMBER() OVER (ORDER BY brand_code) - 1) % 9) + 1)::TEXT, 2, '0') AS sup
        FROM (SELECT DISTINCT brand_code
              FROM answer_key.products_truth
              WHERE brand_code IS NOT NULL) b
    ) bm ON bm.brand_code = t2.brand_code
    LEFT JOIN (
        SELECT product_code,
               'LOC-' || LPAD((((ROW_NUMBER() OVER (ORDER BY product_code) - 1) % 3) + 1)::TEXT, 2, '0') AS sup
        FROM answer_key.products_truth
        WHERE brand_code IS NULL
    ) lm ON lm.product_code = t2.product_code
) x
WHERE t.product_code = x.product_code
  AND t.supplier_code IS NULL;

-- ------------------------------------------------------------
-- 6. Stage 6b checks (expected: 16 rows, all PASS)
-- ------------------------------------------------------------
SELECT 'total register rows' AS check_name, COUNT(*) AS result,
       CASE WHEN COUNT(*) = 102 THEN 'PASS' ELSE 'FAIL' END AS status
FROM core.assumptions_register
UNION ALL
SELECT 'assumption register rows', COUNT(*),
       CASE WHEN COUNT(*) = 69 THEN 'PASS' ELSE 'FAIL' END
FROM core.assumptions_register WHERE basis = 'assumption'
UNION ALL
SELECT 'suppliers', COUNT(*),
       CASE WHEN COUNT(*) = 12 THEN 'PASS' ELSE 'FAIL' END
FROM answer_key.suppliers_truth
UNION ALL
SELECT 'import suppliers', COUNT(*),
       CASE WHEN COUNT(*) = 9 THEN 'PASS' ELSE 'FAIL' END
FROM answer_key.suppliers_truth WHERE origin_label = 'Import'
UNION ALL
SELECT 'local suppliers', COUNT(*),
       CASE WHEN COUNT(*) = 3 THEN 'PASS' ELSE 'FAIL' END
FROM answer_key.suppliers_truth WHERE origin_label = 'Local'
UNION ALL
SELECT 'lead times outside range (import 30-75, local 3-14)', COUNT(*),
       CASE WHEN COUNT(*) = 0 THEN 'PASS' ELSE 'FAIL' END
FROM answer_key.suppliers_truth
WHERE (origin_label = 'Import' AND lead_time_days NOT BETWEEN 30 AND 75)
   OR (origin_label = 'Local'  AND lead_time_days NOT BETWEEN 3 AND 14)
UNION ALL
SELECT 'raw suppliers', COUNT(*),
       CASE WHEN COUNT(*) = 12 THEN 'PASS' ELSE 'FAIL' END
FROM raw.suppliers
UNION ALL
SELECT 'promotions', COUNT(*),
       CASE WHEN COUNT(*) = 10 THEN 'PASS' ELSE 'FAIL' END
FROM answer_key.promotions_truth
UNION ALL
SELECT 'raw promotions', COUNT(*),
       CASE WHEN COUNT(*) = 10 THEN 'PASS' ELSE 'FAIL' END
FROM raw.promotions
UNION ALL
SELECT 'discounts outside 10-40 percent', COUNT(*),
       CASE WHEN COUNT(*) = 0 THEN 'PASS' ELSE 'FAIL' END
FROM answer_key.promotions_truth WHERE discount_pct NOT BETWEEN 10 AND 40
UNION ALL
SELECT 'promotions outside the history window', COUNT(*),
       CASE WHEN COUNT(*) = 0 THEN 'PASS' ELSE 'FAIL' END
FROM answer_key.promotions_truth
WHERE start_date < DATE '2024-11-01' OR end_date > DATE '2026-10-31'
UNION ALL
SELECT 'promotions starting on a Monday', COUNT(*),
       CASE WHEN COUNT(*) = 10 THEN 'PASS' ELSE 'FAIL' END
FROM answer_key.promotions_truth WHERE EXTRACT(ISODOW FROM start_date) = 1
UNION ALL
SELECT 'promotion date errors logged', COUNT(*),
       CASE WHEN COUNT(*) = 1 THEN 'PASS' ELSE 'FAIL' END
FROM answer_key.planted_errors
WHERE raw_table = 'promotions' AND error_type = 'text_date_format'
UNION ALL
SELECT 'products without a supplier', COUNT(*),
       CASE WHEN COUNT(*) = 0 THEN 'PASS' ELSE 'FAIL' END
FROM answer_key.products_truth WHERE supplier_code IS NULL
UNION ALL
SELECT 'suppliers with no products', COUNT(*),
       CASE WHEN COUNT(*) = 0 THEN 'PASS' ELSE 'FAIL' END
FROM answer_key.suppliers_truth s
WHERE NOT EXISTS (SELECT 1 FROM answer_key.products_truth t
                  WHERE t.supplier_code = s.supplier_code)
UNION ALL
SELECT 'supplier type does not match brand rule', COUNT(*),
       CASE WHEN COUNT(*) = 0 THEN 'PASS' ELSE 'FAIL' END
FROM answer_key.products_truth t
JOIN answer_key.suppliers_truth s ON s.supplier_code = t.supplier_code
WHERE (t.brand_code IS NOT NULL AND s.origin_label <> 'Import')
   OR (t.brand_code IS NULL     AND s.origin_label <> 'Local');
