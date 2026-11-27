-- ============================================================
-- Stage 9a: Core layer, tables and load from staging
-- Run while connected to the "solar_retail_analytics" database,
-- after Stage 8e. Safe to run more than once.
--
-- Core is the trusted layer: typed, de-duplicated, with enforced keys.
-- It is loaded only from staging (never from raw or answer_key).
--   * Master data keeps one row per real-world thing (merged codes become
--     aliases, so a raw code can always be traced to its master).
--   * Two derived columns are added, and only these two:
--       purchase_order_lines.landed_unit_cost_kes
--         = native cost x exchange rate x (1 + (freight % + duty %) / 100)
--         (for a Kenyan-shilling purchase the rate is 1 and freight and
--          duty are 0, so landed cost equals the native cost)
--       sales_order_lines.line_revenue_kes = quantity x net unit price
--   Everything else is copied as staged.
-- ============================================================

-- ------------------------------------------------------------
-- 1. Master data
-- ------------------------------------------------------------
CREATE TABLE IF NOT EXISTS core.suppliers (
    supplier_code   TEXT PRIMARY KEY,
    supplier_name   TEXT NOT NULL,
    origin_label    TEXT NOT NULL CHECK (origin_label IN ('Import', 'Local')),
    currency_code   TEXT NOT NULL REFERENCES core.currencies (currency_code),
    lead_time_days  INTEGER NOT NULL CHECK (lead_time_days > 0)
);

CREATE TABLE IF NOT EXISTS core.products (
    product_code         TEXT PRIMARY KEY,
    product_name         TEXT NOT NULL,
    category_code        TEXT NOT NULL REFERENCES core.product_categories (category_code),
    brand_code           TEXT REFERENCES core.brands (brand_code),
    spec_value           NUMERIC,
    spec_unit            TEXT,
    supplier_code        TEXT NOT NULL REFERENCES core.suppliers (supplier_code),
    list_price_kes       NUMERIC(12,2) NOT NULL CHECK (list_price_kes > 0),
    price_shown_online   BOOLEAN NOT NULL,
    introduced_date      DATE NOT NULL
);

CREATE TABLE IF NOT EXISTS core.product_aliases (
    raw_product_code  TEXT PRIMARY KEY,
    product_code      TEXT NOT NULL REFERENCES core.products (product_code)
);

CREATE TABLE IF NOT EXISTS core.customers (
    customer_code       TEXT PRIMARY KEY,
    customer_name       TEXT NOT NULL,
    customer_type_code  TEXT NOT NULL REFERENCES core.customer_types (customer_type_code),
    phone_text          TEXT NOT NULL,
    created_date        DATE NOT NULL
);

CREATE TABLE IF NOT EXISTS core.customer_aliases (
    raw_customer_code  TEXT PRIMARY KEY,
    customer_code      TEXT NOT NULL REFERENCES core.customers (customer_code)
);

CREATE TABLE IF NOT EXISTS core.promotions (
    promo_code     TEXT PRIMARY KEY,
    promo_name     TEXT NOT NULL,
    category_code  TEXT NOT NULL REFERENCES core.product_categories (category_code),
    discount_pct   NUMERIC(5,2) NOT NULL CHECK (discount_pct BETWEEN 1 AND 90),
    start_date     DATE NOT NULL,
    end_date       DATE NOT NULL,
    CHECK (end_date >= start_date)
);

CREATE TABLE IF NOT EXISTS core.fx_rates (
    fx_date        DATE PRIMARY KEY,
    currency_code  TEXT NOT NULL REFERENCES core.currencies (currency_code),
    rate           NUMERIC(10,4) NOT NULL CHECK (rate > 0)
);

-- ------------------------------------------------------------
-- 2. Transaction data
-- ------------------------------------------------------------
CREATE TABLE IF NOT EXISTS core.opening_stock (
    product_code   TEXT NOT NULL REFERENCES core.products (product_code),
    as_of_date     DATE NOT NULL,
    quantity       INTEGER NOT NULL CHECK (quantity >= 0),
    unit_cost_kes  NUMERIC NOT NULL CHECK (unit_cost_kes > 0),
    PRIMARY KEY (product_code, as_of_date)
);

CREATE TABLE IF NOT EXISTS core.purchase_orders (
    po_number      TEXT PRIMARY KEY,
    supplier_code  TEXT NOT NULL REFERENCES core.suppliers (supplier_code),
    order_date     DATE NOT NULL,
    received_date  DATE,
    currency_code  TEXT NOT NULL REFERENCES core.currencies (currency_code),
    fx_rate        NUMERIC NOT NULL CHECK (fx_rate > 0),
    CHECK (received_date IS NULL OR received_date >= order_date)
);

CREATE TABLE IF NOT EXISTS core.purchase_order_lines (
    po_number              TEXT NOT NULL REFERENCES core.purchase_orders (po_number),
    line_no                INTEGER NOT NULL CHECK (line_no > 0),
    product_code           TEXT NOT NULL REFERENCES core.products (product_code),
    quantity               INTEGER NOT NULL CHECK (quantity > 0),
    unit_cost_native       NUMERIC NOT NULL CHECK (unit_cost_native > 0),
    freight_pct            NUMERIC NOT NULL CHECK (freight_pct BETWEEN 0 AND 100),
    duty_pct               NUMERIC NOT NULL CHECK (duty_pct BETWEEN 0 AND 100),
    landed_unit_cost_kes   NUMERIC(14,2) NOT NULL CHECK (landed_unit_cost_kes > 0),
    PRIMARY KEY (po_number, line_no)
);

CREATE TABLE IF NOT EXISTS core.sales_orders (
    order_number         TEXT PRIMARY KEY,
    order_ts             TIMESTAMP NOT NULL,
    order_date           DATE NOT NULL,
    channel_code         TEXT NOT NULL REFERENCES core.channels (channel_code),
    customer_code        TEXT NOT NULL REFERENCES core.customers (customer_code),
    payment_method_code  TEXT NOT NULL REFERENCES core.payment_methods (payment_method_code)
);

CREATE TABLE IF NOT EXISTS core.sales_order_lines (
    order_number        TEXT NOT NULL REFERENCES core.sales_orders (order_number),
    line_no             INTEGER NOT NULL CHECK (line_no > 0),
    product_code        TEXT NOT NULL REFERENCES core.products (product_code),
    quantity            INTEGER NOT NULL CHECK (quantity > 0),
    list_price_kes      NUMERIC NOT NULL CHECK (list_price_kes > 0),
    discount_pct        NUMERIC NOT NULL CHECK (discount_pct BETWEEN 0 AND 90),
    net_unit_price_kes  NUMERIC NOT NULL CHECK (net_unit_price_kes > 0),
    promo_code          TEXT REFERENCES core.promotions (promo_code),
    line_revenue_kes    NUMERIC(16,2) NOT NULL,
    PRIMARY KEY (order_number, line_no)
);

CREATE TABLE IF NOT EXISTS core.returns (
    return_number       TEXT PRIMARY KEY,
    order_number        TEXT NOT NULL,
    line_no             INTEGER NOT NULL,
    return_date         DATE NOT NULL,
    quantity            INTEGER NOT NULL CHECK (quantity > 0),
    claim_type          TEXT NOT NULL,
    refund_amount_kes   NUMERIC NOT NULL CHECK (refund_amount_kes >= 0),
    FOREIGN KEY (order_number, line_no) REFERENCES core.sales_order_lines (order_number, line_no)
);

CREATE TABLE IF NOT EXISTS core.stock_movements (
    movement_number  TEXT PRIMARY KEY,
    movement_date    DATE NOT NULL,
    product_code     TEXT NOT NULL REFERENCES core.products (product_code),
    reason_code      TEXT NOT NULL REFERENCES core.stock_movement_reasons (reason_code),
    quantity         INTEGER NOT NULL CHECK (quantity <> 0),
    reference_text   TEXT
);

-- ------------------------------------------------------------
-- 3. Load, in key order. Each insert skips rows already loaded.
-- ------------------------------------------------------------
INSERT INTO core.suppliers (supplier_code, supplier_name, origin_label, currency_code, lead_time_days)
SELECT supplier_code, supplier_name, origin_label, currency_code, lead_time_days
FROM staging.stg_suppliers
ON CONFLICT (supplier_code) DO NOTHING;

INSERT INTO core.products
    (product_code, product_name, category_code, brand_code, spec_value, spec_unit,
     supplier_code, list_price_kes, price_shown_online, introduced_date)
SELECT product_code, product_name, category_code, brand_code, spec_value, spec_unit,
       supplier_code, list_price_kes, price_shown_online, introduced_date
FROM staging.stg_products
ON CONFLICT (product_code) DO NOTHING;

INSERT INTO core.product_aliases (raw_product_code, product_code)
SELECT raw_product_code, master_product_code
FROM staging.product_map
ON CONFLICT (raw_product_code) DO NOTHING;

INSERT INTO core.customers (customer_code, customer_name, customer_type_code, phone_text, created_date)
SELECT customer_code, customer_name, customer_type_code, phone_text, created_date
FROM staging.stg_customers
ON CONFLICT (customer_code) DO NOTHING;

INSERT INTO core.customer_aliases (raw_customer_code, customer_code)
SELECT raw_customer_code, master_customer_code
FROM staging.customer_map
ON CONFLICT (raw_customer_code) DO NOTHING;

INSERT INTO core.promotions (promo_code, promo_name, category_code, discount_pct, start_date, end_date)
SELECT promo_code, promo_name, category_code, discount_pct, start_date, end_date
FROM staging.stg_promotions
ON CONFLICT (promo_code) DO NOTHING;

INSERT INTO core.fx_rates (fx_date, currency_code, rate)
SELECT fx_date, currency_code, rate
FROM staging.stg_fx_rates
ON CONFLICT (fx_date) DO NOTHING;

INSERT INTO core.opening_stock (product_code, as_of_date, quantity, unit_cost_kes)
SELECT product_code, as_of_date, quantity, unit_cost_kes
FROM staging.stg_opening_stock
ON CONFLICT (product_code, as_of_date) DO NOTHING;

INSERT INTO core.purchase_orders
    (po_number, supplier_code, order_date, received_date, currency_code, fx_rate)
SELECT po_number, supplier_code, order_date, received_date, currency_code, fx_rate
FROM staging.stg_purchase_orders
ON CONFLICT (po_number) DO NOTHING;

INSERT INTO core.purchase_order_lines
    (po_number, line_no, product_code, quantity, unit_cost_native, freight_pct, duty_pct,
     landed_unit_cost_kes)
SELECT l.po_number, l.line_no, l.product_code, l.quantity, l.unit_cost_native,
       l.freight_pct, l.duty_pct,
       ROUND(l.unit_cost_native * po.fx_rate * (1 + (l.freight_pct + l.duty_pct) / 100), 2)
FROM staging.stg_purchase_order_lines l
JOIN staging.stg_purchase_orders po ON po.po_number = l.po_number
ON CONFLICT (po_number, line_no) DO NOTHING;

INSERT INTO core.sales_orders
    (order_number, order_ts, order_date, channel_code, customer_code, payment_method_code)
SELECT order_number, order_ts, order_date, channel_code, customer_code, payment_method_code
FROM staging.stg_sales_orders
ON CONFLICT (order_number) DO NOTHING;

INSERT INTO core.sales_order_lines
    (order_number, line_no, product_code, quantity, list_price_kes, discount_pct,
     net_unit_price_kes, promo_code, line_revenue_kes)
SELECT order_number, line_no, product_code, quantity, list_price_kes, discount_pct,
       net_unit_price_kes, promo_code, ROUND(quantity * net_unit_price_kes, 2)
FROM staging.stg_sales_order_lines
ON CONFLICT (order_number, line_no) DO NOTHING;

INSERT INTO core.returns
    (return_number, order_number, line_no, return_date, quantity, claim_type, refund_amount_kes)
SELECT return_number, order_number, line_no, return_date, quantity, claim_type, refund_amount_kes
FROM staging.stg_returns
ON CONFLICT (return_number) DO NOTHING;

INSERT INTO core.stock_movements
    (movement_number, movement_date, product_code, reason_code, quantity, reference_text)
SELECT movement_number, movement_date, product_code, reason_code, quantity, reference_text
FROM staging.stg_stock_movements
ON CONFLICT (movement_number) DO NOTHING;

-- ------------------------------------------------------------
-- 4. Stage 9a checks (expected: 11 rows; 10 PASS and 1 INFO)
-- ------------------------------------------------------------
SELECT 'core tables created' AS check_name, COUNT(*)::NUMERIC AS result,
       CASE WHEN COUNT(*) = 14 THEN 'PASS' ELSE 'FAIL' END AS status
FROM information_schema.tables
WHERE table_schema = 'core'
  AND table_name IN ('suppliers','products','product_aliases','customers','customer_aliases',
                     'promotions','fx_rates','opening_stock','purchase_orders',
                     'purchase_order_lines','sales_orders','sales_order_lines','returns',
                     'stock_movements')
UNION ALL
SELECT 'products and customers differing from staging (190 and 3000)',
       ABS((SELECT COUNT(*) FROM core.products) - (SELECT COUNT(*) FROM staging.stg_products))
     + ABS((SELECT COUNT(*) FROM core.customers) - (SELECT COUNT(*) FROM staging.stg_customers)),
       CASE WHEN (SELECT COUNT(*) FROM core.products) = 190
             AND (SELECT COUNT(*) FROM core.customers) = 3000
             AND (SELECT COUNT(*) FROM core.products) = (SELECT COUNT(*) FROM staging.stg_products)
             AND (SELECT COUNT(*) FROM core.customers) = (SELECT COUNT(*) FROM staging.stg_customers)
            THEN 'PASS' ELSE 'FAIL' END
UNION ALL
SELECT 'suppliers, promotions and exchange rates differing from staging (12, 10, 496)',
       ABS((SELECT COUNT(*) FROM core.suppliers)  - (SELECT COUNT(*) FROM staging.stg_suppliers))
     + ABS((SELECT COUNT(*) FROM core.promotions) - (SELECT COUNT(*) FROM staging.stg_promotions))
     + ABS((SELECT COUNT(*) FROM core.fx_rates)   - (SELECT COUNT(*) FROM staging.stg_fx_rates)),
       CASE WHEN (SELECT COUNT(*) FROM core.suppliers) = (SELECT COUNT(*) FROM staging.stg_suppliers)
             AND (SELECT COUNT(*) FROM core.promotions) = (SELECT COUNT(*) FROM staging.stg_promotions)
             AND (SELECT COUNT(*) FROM core.fx_rates) = (SELECT COUNT(*) FROM staging.stg_fx_rates)
             AND (SELECT COUNT(*) FROM core.fx_rates) = 496
            THEN 'PASS' ELSE 'FAIL' END
UNION ALL
SELECT 'alias rows (198 product codes and 3090 customer codes)',
       (SELECT COUNT(*) FROM core.product_aliases) + (SELECT COUNT(*) FROM core.customer_aliases),
       CASE WHEN (SELECT COUNT(*) FROM core.product_aliases) = 198
             AND (SELECT COUNT(*) FROM core.customer_aliases) = 3090
            THEN 'PASS' ELSE 'FAIL' END
UNION ALL
SELECT 'transaction rows differing from staging (seven tables)',
       ABS((SELECT COUNT(*) FROM core.opening_stock)        - (SELECT COUNT(*) FROM staging.stg_opening_stock))
     + ABS((SELECT COUNT(*) FROM core.purchase_orders)      - (SELECT COUNT(*) FROM staging.stg_purchase_orders))
     + ABS((SELECT COUNT(*) FROM core.purchase_order_lines) - (SELECT COUNT(*) FROM staging.stg_purchase_order_lines))
     + ABS((SELECT COUNT(*) FROM core.sales_orders)         - (SELECT COUNT(*) FROM staging.stg_sales_orders))
     + ABS((SELECT COUNT(*) FROM core.sales_order_lines)    - (SELECT COUNT(*) FROM staging.stg_sales_order_lines))
     + ABS((SELECT COUNT(*) FROM core.returns)              - (SELECT COUNT(*) FROM staging.stg_returns))
     + ABS((SELECT COUNT(*) FROM core.stock_movements)      - (SELECT COUNT(*) FROM staging.stg_stock_movements)),
       CASE WHEN (SELECT COUNT(*) FROM core.opening_stock)        = (SELECT COUNT(*) FROM staging.stg_opening_stock)
             AND (SELECT COUNT(*) FROM core.purchase_orders)      = (SELECT COUNT(*) FROM staging.stg_purchase_orders)
             AND (SELECT COUNT(*) FROM core.purchase_order_lines) = (SELECT COUNT(*) FROM staging.stg_purchase_order_lines)
             AND (SELECT COUNT(*) FROM core.sales_orders)         = (SELECT COUNT(*) FROM staging.stg_sales_orders)
             AND (SELECT COUNT(*) FROM core.sales_order_lines)    = (SELECT COUNT(*) FROM staging.stg_sales_order_lines)
             AND (SELECT COUNT(*) FROM core.returns)              = (SELECT COUNT(*) FROM staging.stg_returns)
             AND (SELECT COUNT(*) FROM core.stock_movements)      = (SELECT COUNT(*) FROM staging.stg_stock_movements)
            THEN 'PASS' ELSE 'FAIL' END
UNION ALL
SELECT 'sales revenue difference, core vs staging (KES)',
       ROUND(ABS((SELECT SUM(line_revenue_kes) FROM core.sales_order_lines)
               - (SELECT SUM(quantity * net_unit_price_kes) FROM staging.stg_sales_order_lines)), 2),
       CASE WHEN ABS((SELECT SUM(line_revenue_kes) FROM core.sales_order_lines)
                   - (SELECT SUM(quantity * net_unit_price_kes) FROM staging.stg_sales_order_lines)) < 1
            THEN 'PASS' ELSE 'FAIL' END
UNION ALL
SELECT 'purchase lines whose landed cost is below the native cost converted to KES', COUNT(*),
       CASE WHEN COUNT(*) = 0 THEN 'PASS' ELSE 'FAIL' END
FROM core.purchase_order_lines l
JOIN core.purchase_orders po ON po.po_number = l.po_number
WHERE l.landed_unit_cost_kes < ROUND(l.unit_cost_native * po.fx_rate, 2)
UNION ALL
SELECT 'products with a sale dated before their introduction date', COUNT(DISTINCT l.product_code),
       CASE WHEN COUNT(DISTINCT l.product_code) = 0 THEN 'PASS' ELSE 'FAIL' END
FROM core.sales_order_lines l
JOIN core.sales_orders so ON so.order_number = l.order_number
JOIN core.products p ON p.product_code = l.product_code
WHERE so.order_date < p.introduced_date
UNION ALL
SELECT 'products whose stock balance goes below zero (replayed from core)', COUNT(*),
       CASE WHEN COUNT(*) = 0 THEN 'PASS' ELSE 'FAIL' END
FROM (
    SELECT DISTINCT z.product_code
    FROM (
        SELECT e.product_code,
               SUM(e.q) OVER (PARTITION BY e.product_code ORDER BY e.d, e.ord, e.mnum) AS bal
        FROM (
            SELECT product_code, as_of_date AS d, 0 AS ord, ''::TEXT AS mnum, quantity AS q
            FROM core.opening_stock
            UNION ALL
            SELECT product_code, movement_date, 1, movement_number, quantity
            FROM core.stock_movements
        ) e
    ) z
    WHERE z.bal < 0
) neg
UNION ALL
SELECT 'sales orders loaded into core',
       (SELECT COUNT(*) FROM core.sales_orders), 'INFO'
UNION ALL
SELECT 'orphan check: sales lines without an order or product',
       (SELECT COUNT(*) FROM core.sales_order_lines l
        WHERE NOT EXISTS (SELECT 1 FROM core.sales_orders o WHERE o.order_number = l.order_number)
           OR NOT EXISTS (SELECT 1 FROM core.products p WHERE p.product_code = l.product_code)),
       CASE WHEN (SELECT COUNT(*) FROM core.sales_order_lines l
                  WHERE NOT EXISTS (SELECT 1 FROM core.sales_orders o WHERE o.order_number = l.order_number)
                     OR NOT EXISTS (SELECT 1 FROM core.products p WHERE p.product_code = l.product_code)) = 0
            THEN 'PASS' ELSE 'FAIL' END;
