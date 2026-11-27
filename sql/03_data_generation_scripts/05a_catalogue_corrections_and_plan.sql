-- ============================================================
-- Stage 5a: Catalogue corrections and product master plan
-- Run while connected to the "solar_retail_analytics" database,
-- after Stage 4a. Safe to run more than once.
--
-- 1. Adds four brands seen in the public shop menu (EPEVER, Fronius,
--    Phocos, Megasun) and their category links.
-- 2. Corrects one register value: the brand count across panels,
--    batteries and inverters is 21, not 19.
-- 3. Records assumed price bands for water heaters and charge
--    controllers, which have no public price.
-- 4. Adds 9 proposed rows describing how the product master is built.
--
-- Note: the Stage 3b check "brands = 19" is a point-in-time check. If
-- 03b is run again after this file, that check reads 23. This is expected.
-- ============================================================

-- ------------------------------------------------------------
-- 1. Brands and links
-- ------------------------------------------------------------
INSERT INTO core.brands (brand_code, brand_name) VALUES
    ('EPEVER',  'EPEVER'),
    ('FRONIUS', 'Fronius'),
    ('PHOCOS',  'Phocos'),
    ('MEGASUN', 'Megasun')
ON CONFLICT (brand_code) DO NOTHING;

INSERT INTO core.brand_categories (brand_code, category_code, verified_listing_count) VALUES
    ('EPEVER',  'INVERTER',   NULL),
    ('FRONIUS', 'INVERTER',   NULL),
    ('PHOCOS',  'CONTROLLER', NULL),
    ('VICTRON', 'CONTROLLER', NULL),
    ('MEGASUN', 'HEATER',     NULL)
ON CONFLICT (brand_code, category_code) DO NOTHING;

-- ------------------------------------------------------------
-- 2. Correct the brand count in the register (target: one row)
-- ------------------------------------------------------------
UPDATE core.assumptions_register
SET proposed_value = '21',
    source_note    = 'Panels 4, batteries 4, inverters 13; the public shop menu also lists EPEVER and Fronius under inverters'
WHERE area = 'catalogue'
  AND assumption = 'Distinct brand or series names across panels, batteries and inverters';

-- ------------------------------------------------------------
-- 3. Assumed price bands where no public price exists
-- ------------------------------------------------------------
UPDATE core.product_categories
SET price_band_low_kes  = 40000,
    price_band_high_kes = 350000,
    price_band_basis    = 'assumption',
    note                = 'Price band assumed; the heater listing read shows no price'
WHERE category_code = 'HEATER'
  AND price_band_low_kes IS NULL;

UPDATE core.product_categories
SET price_band_low_kes  = 3000,
    price_band_high_kes = 80000,
    price_band_basis    = 'assumption',
    note                = 'Price band assumed; no controller price was read'
WHERE category_code = 'CONTROLLER'
  AND price_band_low_kes IS NULL;

-- ------------------------------------------------------------
-- 4. Product master plan (proposed rows)
-- ------------------------------------------------------------
INSERT INTO core.assumptions_register
    (area, assumption, proposed_value, basis, source_note)
VALUES
('catalogue','Water pumping inverters are a sub-category of inverters (Hober, Veichi)',
 'included in the 51 inverter listings','inference',
 'The shop menu lists the sub-category; Hober and Veichi listings appear on the inverters page'),
('catalogue','Split of the 30 listings in heaters and controllers',
 'heaters 12, controllers 18','assumption',
 'Both categories exist on the public site; the real split is unknown'),
('catalogue','Inverter listings by brand',
 'Deye 5, Hommy 4, Aotai 4, Huawei 4, TBB 9; the other 25 split across 8 brands in the case study',
 'assumption','First five are site filter counts; the remaining split is assumed'),
('catalogue','Accessory listings by type',
 'DC breaker 8, AC breaker 8, fuse 8, enclosure 8, surge protector 6, changeover 6, combiner box 6, isolator 6, voltage protector 4, MC4 connector 4, earth rod kit 2',
 'assumption','Types seen on the public accessories page; counts per type assumed'),
('pricing','Price within a category rises with item size (watts, kW, Ah, amps, litres) with a random spread',
 'size-linked price','assumption','Generation rule'),
('pricing','Heater and controller price bands (KES)',
 'heaters 40000-350000, controllers 3000-80000','assumption',
 'Not verified; no heater or controller price was read'),
('catalogue','Share of listings showing an online price by category (percent)',
 'panels 26, batteries 44, inverters 92, accessories 14, all other categories 47','assumption',
 'First four come from the sample read; the rest are assumed'),
('time','Product introduction dates',
 'initial catalogue 2024-11-01; batches on 2025-03-03, 2025-08-04, 2026-07-06 and 2026-10-05','assumption',
 'The last two batches mirror the July and October 2026 additions seen on the public site; the first two are assumed'),
('method','Repeatable random values come from a hash function keyed on a fixed seed text',
 'answer_key.pr() with a fixed seed text','assumption',
 'Gives the same output on every run, independent of session settings')
ON CONFLICT (area, assumption) DO NOTHING;

-- The new register rows stay 'proposed' until reviewed.

-- ------------------------------------------------------------
-- Stage 5a checks (expected: 7 rows, all PASS)
-- ------------------------------------------------------------
SELECT 'total register rows' AS check_name, COUNT(*) AS result,
       CASE WHEN COUNT(*) = 89 THEN 'PASS' ELSE 'FAIL' END AS status
FROM core.assumptions_register
UNION ALL
SELECT 'assumption rows', COUNT(*),
       CASE WHEN COUNT(*) = 58 THEN 'PASS' ELSE 'FAIL' END
FROM core.assumptions_register WHERE basis = 'assumption'
UNION ALL
SELECT 'inference rows', COUNT(*),
       CASE WHEN COUNT(*) = 4 THEN 'PASS' ELSE 'FAIL' END
FROM core.assumptions_register WHERE basis = 'inference'
UNION ALL
SELECT 'brand count row corrected to 21', COUNT(*),
       CASE WHEN COUNT(*) = 1 THEN 'PASS' ELSE 'FAIL' END
FROM core.assumptions_register
WHERE assumption = 'Distinct brand or series names across panels, batteries and inverters'
  AND proposed_value = '21'
UNION ALL
SELECT 'brands', COUNT(*),
       CASE WHEN COUNT(*) = 23 THEN 'PASS' ELSE 'FAIL' END
FROM core.brands
UNION ALL
SELECT 'brand-category links', COUNT(*),
       CASE WHEN COUNT(*) = 24 THEN 'PASS' ELSE 'FAIL' END
FROM core.brand_categories
UNION ALL
SELECT 'heater and controller bands set', COUNT(*),
       CASE WHEN COUNT(*) = 2 THEN 'PASS' ELSE 'FAIL' END
FROM core.product_categories
WHERE category_code IN ('HEATER', 'CONTROLLER')
  AND price_band_low_kes IS NOT NULL;
