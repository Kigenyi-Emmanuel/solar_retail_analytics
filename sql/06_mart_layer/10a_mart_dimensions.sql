-- ============================================================
-- Stage 10a: Mart dimensions (star schema, part 1 of 2)
-- Run while connected to the "solar_retail_analytics" database,
-- after Stage 9a. Safe to run more than once.
--
-- The mart is built for Power BI. Dimensions describe things (product,
-- customer, date); fact tables (Stage 10b) record events. Natural codes
-- are used as keys (they are stable and unique in core), except the date
-- key, which is the date written as a number (20261031).
--
-- Data minimisation (Kenya Data Protection Act, 2019): customer names and
-- phone numbers are NOT carried into the mart. Analysis needs the customer
-- type and the sign-up date, not who the person is. The data here is
-- synthetic, but the mart is built as if it were real.
-- Rule recorded in the assumptions register: the calendar is generated here
-- and not loaded as raw data.
-- Re-running does not refresh rows already loaded (it skips existing keys).
-- ============================================================
CREATE SCHEMA IF NOT EXISTS mart;

-- ------------------------------------------------------------
-- 1. Calendar, 2024-10-01 to 2026-12-31 (covers the first purchase order,
--    placed in the week before the data window, and the full window).
-- ------------------------------------------------------------
CREATE TABLE IF NOT EXISTS mart.dim_date (
    date_key         INTEGER PRIMARY KEY,
    full_date        DATE NOT NULL UNIQUE,
    year_num         INTEGER NOT NULL,
    quarter_num      INTEGER NOT NULL,
    month_num        INTEGER NOT NULL,
    month_name       TEXT NOT NULL,
    year_month       TEXT NOT NULL,
    month_start      DATE NOT NULL,
    iso_week_num     INTEGER NOT NULL,
    iso_year_num     INTEGER NOT NULL,
    day_of_week_num  INTEGER NOT NULL,
    day_name         TEXT NOT NULL,
    is_weekend       BOOLEAN NOT NULL,
    is_month_end     BOOLEAN NOT NULL
);

INSERT INTO mart.dim_date
SELECT TO_CHAR(d, 'YYYYMMDD')::INT,
       d::DATE,
       EXTRACT(YEAR FROM d)::INT,
       EXTRACT(QUARTER FROM d)::INT,
       EXTRACT(MONTH FROM d)::INT,
       TO_CHAR(d, 'FMMonth'),
       TO_CHAR(d, 'YYYY-MM'),
       DATE_TRUNC('month', d)::DATE,
       EXTRACT(WEEK FROM d)::INT,
       EXTRACT(ISOYEAR FROM d)::INT,
       EXTRACT(ISODOW FROM d)::INT,
       TO_CHAR(d, 'FMDay'),
       EXTRACT(ISODOW FROM d) IN (6, 7),
       (d::DATE = (DATE_TRUNC('month', d) + INTERVAL '1 month - 1 day')::DATE)
FROM generate_series(DATE '2024-10-01', DATE '2026-12-31', INTERVAL '1 day') AS g(d)
ON CONFLICT (date_key) DO NOTHING;

-- ------------------------------------------------------------
-- 2. Product (category, brand and supplier flattened in)
-- ------------------------------------------------------------
CREATE TABLE IF NOT EXISTS mart.dim_product (
    product_code          TEXT PRIMARY KEY,
    product_name          TEXT NOT NULL,
    category_code         TEXT NOT NULL,
    category_name         TEXT NOT NULL,
    brand_name            TEXT NOT NULL,
    spec_value            NUMERIC,
    spec_unit             TEXT,
    spec_label            TEXT NOT NULL,
    supplier_code         TEXT NOT NULL,
    supplier_name         TEXT NOT NULL,
    supplier_origin       TEXT NOT NULL,
    supplier_lead_days    INTEGER NOT NULL,
    list_price_kes        NUMERIC(12,2) NOT NULL,
    price_shown_online    BOOLEAN NOT NULL,
    introduced_date       DATE NOT NULL,
    on_sale_at_start      BOOLEAN NOT NULL
);

INSERT INTO mart.dim_product
SELECT p.product_code, p.product_name, p.category_code, pc.category_name,
       COALESCE(b.brand_name, 'Unbranded'),
       p.spec_value, p.spec_unit,
       CASE WHEN p.spec_value IS NULL THEN 'No specification'
            ELSE (CASE WHEN p.spec_value = TRUNC(p.spec_value)
                       THEN TRUNC(p.spec_value)::TEXT
                       ELSE p.spec_value::TEXT END) || ' ' || p.spec_unit
       END,
       p.supplier_code, s.supplier_name, s.origin_label, s.lead_time_days,
       p.list_price_kes, p.price_shown_online, p.introduced_date,
       (p.introduced_date <= DATE '2024-11-01')
FROM core.products p
JOIN core.product_categories pc ON pc.category_code = p.category_code
LEFT JOIN core.brands b ON b.brand_code = p.brand_code
JOIN core.suppliers s ON s.supplier_code = p.supplier_code
ON CONFLICT (product_code) DO NOTHING;

-- ------------------------------------------------------------
-- 3. Customer (no name, no phone)
-- ------------------------------------------------------------
CREATE TABLE IF NOT EXISTS mart.dim_customer (
    customer_code       TEXT PRIMARY KEY,
    customer_type_code  TEXT NOT NULL,
    customer_type_name  TEXT NOT NULL,
    created_date        DATE NOT NULL
);

INSERT INTO mart.dim_customer
SELECT c.customer_code, c.customer_type_code, ct.customer_type_name, c.created_date
FROM core.customers c
JOIN core.customer_types ct ON ct.customer_type_code = c.customer_type_code
ON CONFLICT (customer_code) DO NOTHING;

-- ------------------------------------------------------------
-- 4. Supplier, channel, payment method
-- ------------------------------------------------------------
CREATE TABLE IF NOT EXISTS mart.dim_supplier (
    supplier_code   TEXT PRIMARY KEY,
    supplier_name   TEXT NOT NULL,
    origin_label    TEXT NOT NULL,
    currency_code   TEXT NOT NULL,
    lead_time_days  INTEGER NOT NULL
);

INSERT INTO mart.dim_supplier
SELECT supplier_code, supplier_name, origin_label, currency_code, lead_time_days
FROM core.suppliers
ON CONFLICT (supplier_code) DO NOTHING;

CREATE TABLE IF NOT EXISTS mart.dim_channel (
    channel_code  TEXT PRIMARY KEY,
    channel_name  TEXT NOT NULL
);

INSERT INTO mart.dim_channel
SELECT channel_code, channel_name FROM core.channels
ON CONFLICT (channel_code) DO NOTHING;

CREATE TABLE IF NOT EXISTS mart.dim_payment_method (
    payment_method_code  TEXT PRIMARY KEY,
    payment_method_name  TEXT NOT NULL,
    shop_only            BOOLEAN NOT NULL
);

INSERT INTO mart.dim_payment_method
SELECT payment_method_code, payment_method_name, shop_only FROM core.payment_methods
ON CONFLICT (payment_method_code) DO NOTHING;

-- ------------------------------------------------------------
-- 5. Promotion, with a "no promotion" row so every sales line has one
-- ------------------------------------------------------------
CREATE TABLE IF NOT EXISTS mart.dim_promotion (
    promo_code     TEXT PRIMARY KEY,
    promo_name     TEXT NOT NULL,
    category_name  TEXT,
    discount_pct   NUMERIC(5,2),
    start_date     DATE,
    end_date       DATE
);

INSERT INTO mart.dim_promotion
SELECT pr.promo_code, pr.promo_name, pc.category_name, pr.discount_pct, pr.start_date, pr.end_date
FROM core.promotions pr
JOIN core.product_categories pc ON pc.category_code = pr.category_code
ON CONFLICT (promo_code) DO NOTHING;

INSERT INTO mart.dim_promotion (promo_code, promo_name, category_name, discount_pct, start_date, end_date)
VALUES ('NONE', 'No promotion', NULL, NULL, NULL, NULL)
ON CONFLICT (promo_code) DO NOTHING;

-- ------------------------------------------------------------
-- 6. Stage 10a checks (expected: 10 rows; 9 PASS and 1 INFO)
-- ------------------------------------------------------------
SELECT 'mart dimension tables created' AS check_name, COUNT(*)::NUMERIC AS result,
       CASE WHEN COUNT(*) = 7 THEN 'PASS' ELSE 'FAIL' END AS status
FROM information_schema.tables
WHERE table_schema = 'mart'
  AND table_name IN ('dim_date','dim_product','dim_customer','dim_supplier',
                     'dim_channel','dim_payment_method','dim_promotion')
UNION ALL
SELECT 'calendar days (2024-10-01 to 2026-12-31)', COUNT(*),
       CASE WHEN COUNT(*) = 822 THEN 'PASS' ELSE 'FAIL' END
FROM mart.dim_date
UNION ALL
SELECT 'calendar gaps (days missing between first and last date)',
       (MAX(full_date) - MIN(full_date) + 1) - COUNT(*),
       CASE WHEN (MAX(full_date) - MIN(full_date) + 1) - COUNT(*) = 0 THEN 'PASS' ELSE 'FAIL' END
FROM mart.dim_date
UNION ALL
SELECT 'products, customers, suppliers differing from core (190, 3000, 12)',
       ABS((SELECT COUNT(*) FROM mart.dim_product)  - (SELECT COUNT(*) FROM core.products))
     + ABS((SELECT COUNT(*) FROM mart.dim_customer) - (SELECT COUNT(*) FROM core.customers))
     + ABS((SELECT COUNT(*) FROM mart.dim_supplier) - (SELECT COUNT(*) FROM core.suppliers)),
       CASE WHEN (SELECT COUNT(*) FROM mart.dim_product) = 190
             AND (SELECT COUNT(*) FROM mart.dim_customer) = 3000
             AND (SELECT COUNT(*) FROM mart.dim_supplier) = 12
            THEN 'PASS' ELSE 'FAIL' END
UNION ALL
SELECT 'channels, payment methods, promotions (2, 4, 10 plus the "none" row)',
       (SELECT COUNT(*) FROM mart.dim_channel) + (SELECT COUNT(*) FROM mart.dim_payment_method)
       + (SELECT COUNT(*) FROM mart.dim_promotion),
       CASE WHEN (SELECT COUNT(*) FROM mart.dim_channel) = 2
             AND (SELECT COUNT(*) FROM mart.dim_payment_method) = 4
             AND (SELECT COUNT(*) FROM mart.dim_promotion) = 11
            THEN 'PASS' ELSE 'FAIL' END
UNION ALL
SELECT 'transaction dates not found in the calendar', COUNT(*),
       CASE WHEN COUNT(*) = 0 THEN 'PASS' ELSE 'FAIL' END
FROM (
    SELECT order_date AS d FROM core.sales_orders
    UNION SELECT order_date FROM core.purchase_orders
    UNION SELECT received_date FROM core.purchase_orders WHERE received_date IS NOT NULL
    UNION SELECT return_date FROM core.returns
    UNION SELECT movement_date FROM core.stock_movements
    UNION SELECT as_of_date FROM core.opening_stock
    UNION SELECT introduced_date FROM core.products
) t
WHERE NOT EXISTS (SELECT 1 FROM mart.dim_date dd WHERE dd.full_date = t.d)
UNION ALL
SELECT 'products with no category name or specification label', COUNT(*),
       CASE WHEN COUNT(*) = 0 THEN 'PASS' ELSE 'FAIL' END
FROM mart.dim_product
WHERE category_name IS NULL OR spec_label IS NULL
UNION ALL
SELECT 'unbranded products match core (brand missing in core)',
       (SELECT COUNT(*) FROM mart.dim_product WHERE brand_name = 'Unbranded'),
       CASE WHEN (SELECT COUNT(*) FROM mart.dim_product WHERE brand_name = 'Unbranded')
               = (SELECT COUNT(*) FROM core.products WHERE brand_code IS NULL)
            THEN 'PASS' ELSE 'FAIL' END
UNION ALL
SELECT 'personal columns (name or phone) in the customer dimension', COUNT(*),
       CASE WHEN COUNT(*) = 0 THEN 'PASS' ELSE 'FAIL' END
FROM information_schema.columns
WHERE table_schema = 'mart' AND table_name = 'dim_customer'
  AND (column_name LIKE '%name' OR column_name LIKE '%phone%')
  AND column_name <> 'customer_type_name'
UNION ALL
SELECT 'products on sale at the start of the window', COUNT(*), 'INFO'
FROM mart.dim_product WHERE on_sale_at_start;
