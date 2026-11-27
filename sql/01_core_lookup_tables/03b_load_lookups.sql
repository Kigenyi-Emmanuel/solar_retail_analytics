-- ============================================================
-- Stage 3b: Load core lookup values and run reconciliation checks
-- Run while connected to the "solar_retail_analytics" database,
-- after Stage 3a. Safe to run more than once: existing rows are kept.
--
-- Sources:
--   verified_public : observed on the public online catalogue
--   inference       : derived from verified facts
--   assumption      : recorded in core.assumptions_register
-- Categories and brands not yet verified are deliberately absent.
-- ============================================================

-- ------------------------------------------------------------
-- 1. Currencies
-- ------------------------------------------------------------
INSERT INTO core.currencies (currency_code, currency_name) VALUES
    ('KES', 'Kenyan shilling'),
    ('USD', 'US dollar')
ON CONFLICT (currency_code) DO NOTHING;

-- ------------------------------------------------------------
-- 2. Channels (mix percentages: register row "Share of sales orders by channel")
-- ------------------------------------------------------------
INSERT INTO core.channels (channel_code, channel_name, default_mix_pct, basis) VALUES
    ('SHOP',   'Shop',   70, 'verified_public'),
    ('ONLINE', 'Online', 30, 'verified_public')
ON CONFLICT (channel_code) DO NOTHING;

-- ------------------------------------------------------------
-- 3. Payment methods (mix: register row "Payment method mix")
--    Cash is an inference; the other three appear on the public site.
-- ------------------------------------------------------------
INSERT INTO core.payment_methods
    (payment_method_code, payment_method_name, default_mix_pct, shop_only, basis) VALUES
    ('MPESA',  'M-Pesa',           55, FALSE, 'verified_public'),
    ('AIRTEL', 'Airtel Money',     10, FALSE, 'verified_public'),
    ('BANK',   'Bank or PesaLink', 20, FALSE, 'verified_public'),
    ('CASH',   'Cash',             15, TRUE,  'inference')
ON CONFLICT (payment_method_code) DO NOTHING;

-- ------------------------------------------------------------
-- 4. Customer types (mix: register row "Customer type mix")
-- ------------------------------------------------------------
INSERT INTO core.customer_types
    (customer_type_code, customer_type_name, default_mix_pct, basis) VALUES
    ('WALKIN',    'Walk-in',                 45, 'assumption'),
    ('REGIND',    'Registered individual',   20, 'assumption'),
    ('INSTALLER', 'Installer or contractor', 25, 'assumption'),
    ('BUSINESS',  'Business or institution', 10, 'assumption')
ON CONFLICT (customer_type_code) DO NOTHING;

-- ------------------------------------------------------------
-- 5. Stock movement reasons (register row "Stock movement reasons")
-- ------------------------------------------------------------
INSERT INTO core.stock_movement_reasons (reason_code, reason_name, direction, basis) VALUES
    ('RECEIVED',    'Received from supplier', 'in',     'assumption'),
    ('SOLD',        'Sold to customer',       'out',    'assumption'),
    ('RETURNED',    'Returned by customer',   'in',     'assumption'),
    ('WRITTEN_OFF', 'Written off',            'out',    'assumption'),
    ('ADJUSTED',    'Stock count adjustment', 'either', 'assumption')
ON CONFLICT (reason_code) DO NOTHING;

-- ------------------------------------------------------------
-- 6. Product categories
--    Price bands and listing counts come from the register rows of the
--    same names. Margin ranges are register assumptions.
--    Heaters and controllers: count and price not captured (NULL).
-- ------------------------------------------------------------
INSERT INTO core.product_categories
    (category_code, category_name, verified_listing_count,
     price_band_low_kes, price_band_high_kes, price_band_basis,
     margin_low_pct, margin_high_pct, note) VALUES
    ('PANEL',      'Solar panels',      19,   18000,  25000, 'verified_public', 12, 18,
     'Price band from five priced listings'),
    ('BATTERY',    'Batteries',          9,   17000, 209000, 'verified_public', 15, 25,
     'Price band from four priced listings'),
    ('INVERTER',   'Inverters',         51,   32500, 432000, 'verified_public', 14, 22,
     'Price band from thirty-three priced listings'),
    ('ACCESSORY',  'Accessories',       66,     800,  40000, 'assumption',      25, 40,
     'Priced enclosures (1680 to 7200) are verified; the rest of the band is assumed'),
    ('LIGHT',      'Solar lights',       6,    6000,   8000, 'verified_public', 20, 30,
     'Price band from priced street and flood lights'),
    ('MOUNT',      'Mounting structures', 6,    250,    300, 'verified_public', NULL, NULL,
     'Band covers small parts only; larger structures are not priced publicly'),
    ('CABLE',      'PV cables',          3,   15000,  15000, 'verified_public', NULL, NULL,
     'One reel price seen; other listings not priced'),
    ('HEATER',     'Water heaters',      NULL, NULL,   NULL, NULL,              NULL, NULL,
     'Count and prices not captured'),
    ('CONTROLLER', 'Charge controllers', NULL, NULL,   NULL, NULL,              NULL, NULL,
     'Count and prices not captured')
ON CONFLICT (category_code) DO NOTHING;

-- ------------------------------------------------------------
-- 7. Brands (19 names seen across panels, batteries and inverters)
-- ------------------------------------------------------------
INSERT INTO core.brands (brand_code, brand_name) VALUES
    ('JINKO',   'Jinko'),
    ('SOLINC',  'Solinc'),
    ('JASOLAR', 'JA Solar'),
    ('TRINA',   'Trina Solar'),
    ('RITAR',   'Ritar'),
    ('EASTMAN', 'Eastman'),
    ('EXIDE',   'Chloride Exide'),
    ('MEGATANK','Megatank'),
    ('DEYE',    'Deye'),
    ('HOMMY',   'Hommy'),
    ('AOTAI',   'Aotai'),
    ('INGESOLA','Ingesola'),
    ('TBB',     'TBB'),
    ('HUAWEI',  'Huawei'),
    ('GROWATT', 'Growatt'),
    ('MUST',    'Must'),
    ('VICTRON', 'Victron'),
    ('HOBER',   'Hober'),
    ('VEICHI',  'Veichi')
ON CONFLICT (brand_code) DO NOTHING;

-- Brand to category links. Listing counts are given only where every
-- listing in the category was read (panels and batteries).
INSERT INTO core.brand_categories (brand_code, category_code, verified_listing_count) VALUES
    ('JINKO',   'PANEL',   13),
    ('SOLINC',  'PANEL',    4),
    ('JASOLAR', 'PANEL',    1),
    ('TRINA',   'PANEL',    1),
    ('RITAR',   'BATTERY',  5),
    ('EASTMAN', 'BATTERY',  2),
    ('EXIDE',   'BATTERY',  1),
    ('MEGATANK','BATTERY',  1),
    ('DEYE',    'INVERTER', NULL),
    ('HOMMY',   'INVERTER', NULL),
    ('AOTAI',   'INVERTER', NULL),
    ('INGESOLA','INVERTER', NULL),
    ('TBB',     'INVERTER', NULL),
    ('HUAWEI',  'INVERTER', NULL),
    ('GROWATT', 'INVERTER', NULL),
    ('MUST',    'INVERTER', NULL),
    ('VICTRON', 'INVERTER', NULL),
    ('HOBER',   'INVERTER', NULL),
    ('VEICHI',  'INVERTER', NULL)
ON CONFLICT (brand_code, category_code) DO NOTHING;

-- ------------------------------------------------------------
-- 8. Stage 3 checks (expected: 16 rows, all PASS)
-- ------------------------------------------------------------
SELECT 'currencies' AS check_name, COUNT(*) AS result,
       CASE WHEN COUNT(*) = 2 THEN 'PASS' ELSE 'FAIL' END AS status
FROM core.currencies
UNION ALL
SELECT 'channels', COUNT(*), CASE WHEN COUNT(*) = 2 THEN 'PASS' ELSE 'FAIL' END
FROM core.channels
UNION ALL
SELECT 'channel mix sums to 100', SUM(default_mix_pct)::INT,
       CASE WHEN SUM(default_mix_pct) = 100 THEN 'PASS' ELSE 'FAIL' END
FROM core.channels
UNION ALL
SELECT 'payment methods', COUNT(*), CASE WHEN COUNT(*) = 4 THEN 'PASS' ELSE 'FAIL' END
FROM core.payment_methods
UNION ALL
SELECT 'payment mix sums to 100', SUM(default_mix_pct)::INT,
       CASE WHEN SUM(default_mix_pct) = 100 THEN 'PASS' ELSE 'FAIL' END
FROM core.payment_methods
UNION ALL
SELECT 'only cash is shop-only', COUNT(*),
       CASE WHEN COUNT(*) = 1 AND MIN(payment_method_code) = 'CASH' THEN 'PASS' ELSE 'FAIL' END
FROM core.payment_methods WHERE shop_only
UNION ALL
SELECT 'customer types', COUNT(*), CASE WHEN COUNT(*) = 4 THEN 'PASS' ELSE 'FAIL' END
FROM core.customer_types
UNION ALL
SELECT 'customer mix sums to 100', SUM(default_mix_pct)::INT,
       CASE WHEN SUM(default_mix_pct) = 100 THEN 'PASS' ELSE 'FAIL' END
FROM core.customer_types
UNION ALL
SELECT 'stock movement reasons', COUNT(*), CASE WHEN COUNT(*) = 5 THEN 'PASS' ELSE 'FAIL' END
FROM core.stock_movement_reasons
UNION ALL
SELECT 'product categories', COUNT(*), CASE WHEN COUNT(*) = 9 THEN 'PASS' ELSE 'FAIL' END
FROM core.product_categories
UNION ALL
SELECT 'known listing counts total 160', COALESCE(SUM(verified_listing_count), 0),
       CASE WHEN COALESCE(SUM(verified_listing_count), 0) = 160 THEN 'PASS' ELSE 'FAIL' END
FROM core.product_categories
UNION ALL
SELECT 'brands', COUNT(*), CASE WHEN COUNT(*) = 19 THEN 'PASS' ELSE 'FAIL' END
FROM core.brands
UNION ALL
SELECT 'brand-category links', COUNT(*), CASE WHEN COUNT(*) = 19 THEN 'PASS' ELSE 'FAIL' END
FROM core.brand_categories
UNION ALL
SELECT 'brands with no category', COUNT(*),
       CASE WHEN COUNT(*) = 0 THEN 'PASS' ELSE 'FAIL' END
FROM core.brands b
WHERE NOT EXISTS (SELECT 1 FROM core.brand_categories bc WHERE bc.brand_code = b.brand_code)
UNION ALL
SELECT 'panel and battery brand counts match category totals', COUNT(*),
       CASE WHEN COUNT(*) = 2 THEN 'PASS' ELSE 'FAIL' END
FROM core.product_categories pc
WHERE pc.category_code IN ('PANEL','BATTERY')
  AND pc.verified_listing_count =
      (SELECT SUM(bc.verified_listing_count)
       FROM core.brand_categories bc
       WHERE bc.category_code = pc.category_code)
UNION ALL
SELECT 'category counts match the assumptions register', COUNT(*),
       CASE WHEN COUNT(*) = 5 THEN 'PASS' ELSE 'FAIL' END
FROM core.product_categories pc
JOIN core.assumptions_register ar
  ON ar.assumption = CASE pc.category_code
        WHEN 'PANEL'     THEN 'Solar panel listings'
        WHEN 'BATTERY'   THEN 'Battery listings'
        WHEN 'INVERTER'  THEN 'Inverter listings'
        WHEN 'ACCESSORY' THEN 'Accessory listings'
        WHEN 'LIGHT'     THEN 'Solar light listings'
     END
WHERE ar.area = 'catalogue'
  AND ar.proposed_value = pc.verified_listing_count::TEXT;
