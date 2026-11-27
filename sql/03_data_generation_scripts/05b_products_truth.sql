-- ============================================================
-- Stage 5b: Canonical product master (answer key)
-- Run while connected to the "solar_retail_analytics" database,
-- after Stage 5a. Safe to run more than once.
--
-- Builds 190 clean products in answer_key.products_truth. Later stages
-- copy these into raw.products with planted errors, and use the same
-- list to generate sales, stock and purchases.
--
-- Product names combine real manufacturer names with synthetic ratings
-- and sizes. They are fictional catalogue entries, not copies of any
-- real listing.
--
-- All "random" values come from answer_key.pr(), a hash function keyed
-- on a fixed seed text, so every run gives the same data.
-- ============================================================

-- ------------------------------------------------------------
-- 1. Repeatable pseudo-random number in [0, 1)
-- ------------------------------------------------------------
CREATE OR REPLACE FUNCTION answer_key.pr(seed TEXT)
RETURNS NUMERIC
LANGUAGE SQL
IMMUTABLE
AS $$
    SELECT (('x' || substr(md5('sanaa-solar-v1|' || seed), 1, 8))::bit(32)::bigint)::NUMERIC
           / 4294967296
$$;

-- ------------------------------------------------------------
-- 2. Table
-- ------------------------------------------------------------
CREATE TABLE IF NOT EXISTS answer_key.products_truth (
    product_code        TEXT PRIMARY KEY,
    product_name        TEXT NOT NULL UNIQUE,
    category_code       TEXT NOT NULL REFERENCES core.product_categories (category_code),
    brand_code          TEXT REFERENCES core.brands (brand_code),
    spec_value          NUMERIC,
    spec_unit           TEXT,
    list_price_kes      NUMERIC(12,2) NOT NULL CHECK (list_price_kes > 0),
    price_shown_online  BOOLEAN NOT NULL,
    introduced_date     DATE NOT NULL,
    intro_batch         INTEGER NOT NULL CHECK (intro_batch BETWEEN 0 AND 4)
);

-- ------------------------------------------------------------
-- 3. Generate the products
-- ------------------------------------------------------------
INSERT INTO answer_key.products_truth
    (product_code, product_name, category_code, brand_code, spec_value, spec_unit,
     list_price_kes, price_shown_online, introduced_date, intro_batch)
WITH
-- Solar panels: 19 (Jinko 13, Solinc 4, JA Solar 1, Trina 1)
panel AS (
    SELECT 'PANEL'::TEXT AS category_code, s AS seq,
           CASE WHEN s <= 13 THEN 'JINKO'
                WHEN s <= 17 THEN 'SOLINC'
                WHEN s = 18  THEN 'JASOLAR'
                ELSE 'TRINA' END AS brand_code,
           x.w || 'W ' || x.tech || ' Solar Panel' AS descriptor,
           x.w::NUMERIC AS spec_value,
           'W'::TEXT AS spec_unit,
           18000 + 7000 * (0.8 * ((s - 1) / 18.0) + 0.2 * answer_key.pr('PANEL-' || s)) AS price_raw
    FROM generate_series(1, 19) AS s
    CROSS JOIN LATERAL (
        SELECT (ARRAY[405,410,420,430,440,450,455,460,470,480,
                      490,500,510,520,530,535,540,545,550])[s] AS w,
               (ARRAY['Mono','Half-cell Mono','Bifacial'])[1 + (s % 3)] AS tech
    ) AS x
),
-- Batteries: 9 (Ritar 5, Eastman 2, Chloride Exide 1, Megatank 1)
battery AS (
    SELECT 'BATTERY'::TEXT AS category_code, v.seq, v.brand_code::TEXT AS brand_code,
           v.descriptor::TEXT AS descriptor,
           v.spec_value::NUMERIC AS spec_value,
           'Ah'::TEXT AS spec_unit,
           v.lo + (v.hi - v.lo) * answer_key.pr('BATTERY-' || v.seq) AS price_raw
    FROM (VALUES
        (1, 'RITAR',    'OPzV 2V 800Ah',        800,   95000, 150000),
        (2, 'RITAR',    'OPzV 2V 1500Ah',      1500,  150000, 209000),
        (3, 'RITAR',    'DC 12V 100Ah Sealed',  100,   17000,  25000),
        (4, 'RITAR',    'DC 12V 200Ah Sealed',  200,   30000,  45000),
        (5, 'RITAR',    'DG 12V 150Ah Gel',     150,   28000,  42000),
        (6, 'EASTMAN',  'Tubular 12V 200Ah',    200,   36000,  48000),
        (7, 'EASTMAN',  'Deep Cycle 12V 200Ah', 200,   44000,  58000),
        (8, 'EXIDE',    'Sealed 12V 100Ah',     100,   17000,  26000),
        (9, 'MEGATANK', 'Lithium 48V 100Ah',    100,  150000, 209000)
    ) AS v(seq, brand_code, descriptor, spec_value, lo, hi)
),
-- Inverters: 51 across 13 brands. The last brands in the order below
-- supply the October 2026 batch.
inv_brands (ord, brand_code, n, inv_type) AS (
    VALUES
        (1,  'HUAWEI',   4, 'Grid-Tie Inverter'),
        (2,  'GROWATT',  3, 'Hybrid Inverter'),
        (3,  'MUST',     4, 'Off-grid Inverter'),
        (4,  'VICTRON',  4, 'Inverter-Charger'),
        (5,  'HOBER',    3, 'Water Pumping Inverter'),
        (6,  'VEICHI',   3, 'Water Pumping Inverter'),
        (7,  'EPEVER',   3, 'Off-grid Inverter'),
        (8,  'FRONIUS',  3, 'Grid-Tie Inverter'),
        (9,  'DEYE',     5, 'Hybrid Inverter'),
        (10, 'HOMMY',    4, 'Hybrid Inverter'),
        (11, 'TBB',      9, 'Hybrid Inverter'),
        (12, 'AOTAI',    4, 'Hybrid Inverter'),
        (13, 'INGESOLA', 2, 'Hybrid Inverter')
),
inv_items AS (
    SELECT b.brand_code, b.inv_type, b.n, k,
           ROW_NUMBER() OVER (ORDER BY b.ord, k) AS seq
    FROM inv_brands b
    CROSS JOIN LATERAL generate_series(1, b.n) AS k
),
inverter AS (
    SELECT 'INVERTER'::TEXT AS category_code, i.seq::INT AS seq, i.brand_code::TEXT AS brand_code,
           x.kw || 'kW ' || i.inv_type AS descriptor,
           x.kw::NUMERIC AS spec_value,
           'kW'::TEXT AS spec_unit,
           LEAST(432000, GREATEST(32500,
               x.kw * (9000 + 12000 * answer_key.pr('INVERTER-' || i.seq)))) AS price_raw
    FROM inv_items i
    CROSS JOIN LATERAL (
        SELECT (ARRAY[3,5,6,8,10,12,15,20,25])[1 + FLOOR((i.k - 1) * 8.0 / (i.n - 1))::INT] AS kw
    ) AS x
),
-- Accessories: 66 across 11 types
acc_types (ord, type_name, spec_unit, specs, price_lo, price_hi) AS (
    VALUES
        (1,  'DC Breaker',             'A',      ARRAY[16,20,25,32,40,50,63,100]::NUMERIC[],      1200,  6500),
        (2,  'AC Circuit Breaker',     'A',      ARRAY[16,20,32,40,63,100,125,160]::NUMERIC[],     800, 12000),
        (3,  'Fuse and Holder',        'A',      ARRAY[10,16,20,32,63,100,150,250]::NUMERIC[],     800,  9000),
        (4,  'Surge Protector',        'kA',     ARRAY[20,40,60,80,100,120]::NUMERIC[],           3500, 18000),
        (5,  'Changeover Switch',      'A',      ARRAY[32,63,100,125,160,250]::NUMERIC[],         3000, 22000),
        (6,  'Distribution Enclosure', 'way',    ARRAY[4,6,8,9,12,18,24,36]::NUMERIC[],           1680,  7200),
        (7,  'PV Combiner Box',        'string', ARRAY[2,4,6,8,10,12]::NUMERIC[],                 6000, 40000),
        (8,  'Voltage Protector',      'A',      ARRAY[32,40,63,100]::NUMERIC[],                  2500,  9000),
        (9,  'Isolator Switch',        'A',      ARRAY[32,63,125,160,250,315]::NUMERIC[],         2500, 25000),
        (10, 'MC4 Connector Set',      'A',      ARRAY[30,40,50,60]::NUMERIC[],                    800,  2500),
        (11, 'Earth Rod Kit',          'm',      ARRAY[1.2,1.5]::NUMERIC[],                       1500,  3500)
),
acc_items AS (
    SELECT t.type_name, t.spec_unit, t.price_lo, t.price_hi,
           u.spec, u.idx,
           ARRAY_LENGTH(t.specs, 1) AS n,
           ROW_NUMBER() OVER (ORDER BY t.ord, u.idx) AS seq
    FROM acc_types t
    CROSS JOIN LATERAL unnest(t.specs) WITH ORDINALITY AS u(spec, idx)
),
accessory AS (
    SELECT 'ACCESSORY'::TEXT AS category_code, a.seq::INT AS seq, NULL::TEXT AS brand_code,
           a.type_name || ' ' || a.spec::TEXT || ' ' || a.spec_unit AS descriptor,
           a.spec::NUMERIC AS spec_value,
           a.spec_unit::TEXT AS spec_unit,
           a.price_lo + (a.price_hi - a.price_lo)
             * (0.8 * ((a.idx - 1) / (a.n - 1.0)) + 0.2 * answer_key.pr('ACCESSORY-' || a.seq)) AS price_raw
    FROM acc_items a
),
-- Solar lights: 6
light AS (
    SELECT 'LIGHT'::TEXT AS category_code, v.seq, NULL::TEXT AS brand_code,
           v.descriptor::TEXT AS descriptor,
           v.spec_value::NUMERIC AS spec_value,
           'W'::TEXT AS spec_unit,
           v.lo + (v.hi - v.lo) * answer_key.pr('LIGHT-' || v.seq) AS price_raw
    FROM (VALUES
        (1, 'Solar Street Light 30 W',  30, 6000, 6500),
        (2, 'Solar Street Light 60 W',  60, 7000, 8000),
        (3, 'Solar Flood Light 50 W',   50, 6000, 6800),
        (4, 'Solar Flood Light 100 W', 100, 7500, 8000),
        (5, 'Solar Flood Light 200 W', 200, 7500, 8000),
        (6, 'Solar Garden Light 10 W',  10, 6000, 6400)
    ) AS v(seq, descriptor, spec_value, lo, hi)
),
-- Mounting parts: 6 small parts, priced in the verified 250 to 300 band
mount AS (
    SELECT 'MOUNT'::TEXT AS category_code, v.seq, NULL::TEXT AS brand_code,
           v.descriptor::TEXT AS descriptor,
           v.spec_value::NUMERIC AS spec_value,
           v.spec_unit::TEXT AS spec_unit,
           250 + 50 * answer_key.pr('MOUNT-' || v.seq) AS price_raw
    FROM (VALUES
        (1, 'Mid Clamp 35 mm',    35,   'mm'),
        (2, 'End Clamp 35 mm',    35,   'mm'),
        (3, 'Rail Splice Kit',    NULL, NULL),
        (4, 'Roof Hook',          NULL, NULL),
        (5, 'L-Foot Bracket',     NULL, NULL),
        (6, 'Tile Roof Hook',     NULL, NULL)
    ) AS v(seq, descriptor, spec_value, spec_unit)
),
-- PV cables: 3 reels (the 6 mm2 reel price is the one verified price)
cable AS (
    SELECT 'CABLE'::TEXT AS category_code, v.seq, NULL::TEXT AS brand_code,
           v.descriptor::TEXT AS descriptor,
           v.spec_value::NUMERIC AS spec_value,
           'mm2'::TEXT AS spec_unit,
           v.lo + (v.hi - v.lo) * answer_key.pr('CABLE-' || v.seq) AS price_raw
    FROM (VALUES
        (1, 'PV Cable 4 mm2 100 m Reel',   4, 10000, 11000),
        (2, 'PV Cable 6 mm2 100 m Reel',   6, 15000, 15000),
        (3, 'PV Cable 10 mm2 100 m Reel', 10, 23000, 26000)
    ) AS v(seq, descriptor, spec_value, lo, hi)
),
-- Water heaters: 12 (Megasun assumed for all)
heater AS (
    SELECT 'HEATER'::TEXT AS category_code, v.seq, 'MEGASUN'::TEXT AS brand_code,
           v.descriptor::TEXT AS descriptor,
           v.spec_value::NUMERIC AS spec_value,
           'L'::TEXT AS spec_unit,
           LEAST(350000, GREATEST(40000,
               v.spec_value * (400 + 300 * answer_key.pr('HEATER-' || v.seq)))) AS price_raw
    FROM (VALUES
        (1,  'Direct Flat Plate 150 L',   150),
        (2,  'Indirect Flat Plate 150 L', 150),
        (3,  'Direct Flat Plate 200 L',   200),
        (4,  'Indirect Flat Plate 200 L', 200),
        (5,  'Direct Flat Plate 300 L',   300),
        (6,  'Indirect Flat Plate 300 L', 300),
        (7,  'Heat Pipe 100 L',           100),
        (8,  'Heat Pipe 150 L',           150),
        (9,  'Heat Pipe 200 L',           200),
        (10, 'Heat Pipe 250 L',           250),
        (11, 'Heat Pipe 300 L',           300),
        (12, 'Heat Pipe 500 L',           500)
    ) AS v(seq, descriptor, spec_value)
),
-- Charge controllers: 18 (Victron 9, Phocos 9)
controller AS (
    SELECT 'CONTROLLER'::TEXT AS category_code,
           ((b.ord - 1) * 9 + a.idx)::INT AS seq,
           b.brand_code::TEXT AS brand_code,
           b.ctrl_type || ' ' || a.amp || ' A' AS descriptor,
           a.amp::NUMERIC AS spec_value,
           'A'::TEXT AS spec_unit,
           LEAST(80000, GREATEST(3000,
               a.amp * (550 + 350 * answer_key.pr('CONTROLLER-' || ((b.ord - 1) * 9 + a.idx))))) AS price_raw
    FROM (VALUES
        (1, 'VICTRON', 'SmartSolar MPPT', ARRAY[15,20,30,35,45,50,60,70,85]),
        (2, 'PHOCOS',  'PWM',             ARRAY[10,15,20,30,40,50,60,70,80])
    ) AS b(ord, brand_code, ctrl_type, amps)
    CROSS JOIN LATERAL unnest(b.amps) WITH ORDINALITY AS a(amp, idx)
),
src AS (
    SELECT * FROM panel
    UNION ALL SELECT * FROM battery
    UNION ALL SELECT * FROM inverter
    UNION ALL SELECT * FROM accessory
    UNION ALL SELECT * FROM light
    UNION ALL SELECT * FROM mount
    UNION ALL SELECT * FROM cable
    UNION ALL SELECT * FROM heater
    UNION ALL SELECT * FROM controller
)
SELECT
    CASE s.category_code
        WHEN 'PANEL'      THEN 'PNL'
        WHEN 'BATTERY'    THEN 'BAT'
        WHEN 'INVERTER'   THEN 'INV'
        WHEN 'ACCESSORY'  THEN 'ACC'
        WHEN 'LIGHT'      THEN 'LGT'
        WHEN 'MOUNT'      THEN 'MNT'
        WHEN 'CABLE'      THEN 'CBL'
        WHEN 'HEATER'     THEN 'HTR'
        WHEN 'CONTROLLER' THEN 'CTL'
    END || '-' || LPAD(s.seq::TEXT, 3, '0') AS product_code,
    CASE WHEN s.brand_code IS NULL THEN s.descriptor
         ELSE br.brand_name || ' ' || s.descriptor END AS product_name,
    s.category_code,
    s.brand_code,
    s.spec_value,
    s.spec_unit,
    (CASE WHEN s.price_raw >= 10000 THEN ROUND(s.price_raw / 100) * 100
          ELSE ROUND(s.price_raw / 10) * 10 END)::NUMERIC(12,2) AS list_price_kes,
    answer_key.pr('SHOWN-' || s.category_code || s.seq) <
        CASE s.category_code
            WHEN 'PANEL'     THEN 0.26
            WHEN 'BATTERY'   THEN 0.44
            WHEN 'INVERTER'  THEN 0.92
            WHEN 'ACCESSORY' THEN 0.14
            ELSE 0.47
        END AS price_shown_online,
    dt.introduced_date,
    bt.intro_batch
FROM src s
LEFT JOIN core.brands br ON br.brand_code = s.brand_code
CROSS JOIN LATERAL (
    SELECT CASE
        WHEN s.category_code = 'HEATER'     AND s.seq BETWEEN 8 AND 12 THEN 1
        WHEN s.category_code = 'CONTROLLER' AND s.seq BETWEEN 14 AND 18 THEN 2
        WHEN s.category_code = 'ACCESSORY'  AND s.seq >= 43 THEN 3
        WHEN s.category_code = 'INVERTER'   AND s.seq >= 38 THEN 4
        ELSE 0
    END AS intro_batch
) AS bt
CROSS JOIN LATERAL (
    SELECT CASE bt.intro_batch
        WHEN 0 THEN DATE '2024-11-01'
        WHEN 1 THEN DATE '2025-03-03'
        WHEN 2 THEN DATE '2025-08-04'
        WHEN 3 THEN DATE '2026-07-06'
        WHEN 4 THEN DATE '2026-10-05'
    END AS introduced_date
) AS dt
ON CONFLICT (product_code) DO NOTHING;

-- ------------------------------------------------------------
-- 4. Stage 5b checks (expected: 11 rows, all PASS)
-- ------------------------------------------------------------
SELECT 'products' AS check_name, COUNT(*) AS result,
       CASE WHEN COUNT(*) = 190 THEN 'PASS' ELSE 'FAIL' END AS status
FROM answer_key.products_truth
UNION ALL
SELECT 'distinct product names', COUNT(DISTINCT product_name),
       CASE WHEN COUNT(DISTINCT product_name) = 190 THEN 'PASS' ELSE 'FAIL' END
FROM answer_key.products_truth
UNION ALL
SELECT 'category counts match core listing counts', COUNT(*),
       CASE WHEN COUNT(*) = 7 THEN 'PASS' ELSE 'FAIL' END
FROM core.product_categories pc
WHERE pc.verified_listing_count IS NOT NULL
  AND pc.verified_listing_count =
      (SELECT COUNT(*) FROM answer_key.products_truth t
       WHERE t.category_code = pc.category_code)
UNION ALL
SELECT 'heaters', COUNT(*),
       CASE WHEN COUNT(*) = 12 THEN 'PASS' ELSE 'FAIL' END
FROM answer_key.products_truth WHERE category_code = 'HEATER'
UNION ALL
SELECT 'controllers', COUNT(*),
       CASE WHEN COUNT(*) = 18 THEN 'PASS' ELSE 'FAIL' END
FROM answer_key.products_truth WHERE category_code = 'CONTROLLER'
UNION ALL
SELECT 'panel and battery brand counts match core', COUNT(*),
       CASE WHEN COUNT(*) = 8 THEN 'PASS' ELSE 'FAIL' END
FROM core.brand_categories bc
WHERE bc.verified_listing_count IS NOT NULL
  AND bc.verified_listing_count =
      (SELECT COUNT(*) FROM answer_key.products_truth t
       WHERE t.brand_code = bc.brand_code AND t.category_code = bc.category_code)
UNION ALL
SELECT 'inverter brand counts match site filter counts', COUNT(*),
       CASE WHEN COUNT(*) = 5 THEN 'PASS' ELSE 'FAIL' END
FROM (VALUES ('DEYE', 5), ('HOMMY', 4), ('AOTAI', 4), ('HUAWEI', 4), ('TBB', 9)) AS v(b, n)
WHERE (SELECT COUNT(*) FROM answer_key.products_truth t
       WHERE t.brand_code = v.b AND t.category_code = 'INVERTER') = v.n
UNION ALL
SELECT 'prices outside category bands (cables excluded)', COUNT(*),
       CASE WHEN COUNT(*) = 0 THEN 'PASS' ELSE 'FAIL' END
FROM answer_key.products_truth t
JOIN core.product_categories pc ON pc.category_code = t.category_code
WHERE t.category_code <> 'CABLE'
  AND pc.price_band_low_kes IS NOT NULL
  AND (t.list_price_kes < pc.price_band_low_kes OR t.list_price_kes > pc.price_band_high_kes)
UNION ALL
SELECT 'introduction batch sizes (0:142, 1:5, 2:5, 3:24, 4:14)', COUNT(*),
       CASE WHEN COUNT(*) = 5 THEN 'PASS' ELSE 'FAIL' END
FROM (SELECT intro_batch, COUNT(*) AS c
      FROM answer_key.products_truth GROUP BY intro_batch) g
WHERE (g.intro_batch, g.c) IN ((0, 142), (1, 5), (2, 5), (3, 24), (4, 14))
UNION ALL
SELECT 'batch dates fall on a Monday', COUNT(*),
       CASE WHEN COUNT(*) = 48 THEN 'PASS' ELSE 'FAIL' END
FROM answer_key.products_truth
WHERE intro_batch > 0 AND EXTRACT(ISODOW FROM introduced_date) = 1
UNION ALL
SELECT 'branded categories missing a brand', COUNT(*),
       CASE WHEN COUNT(*) = 0 THEN 'PASS' ELSE 'FAIL' END
FROM answer_key.products_truth
WHERE category_code IN ('PANEL', 'BATTERY', 'INVERTER', 'HEATER', 'CONTROLLER')
  AND brand_code IS NULL;
