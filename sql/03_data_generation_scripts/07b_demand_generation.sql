-- ============================================================
-- Stage 7b: Demand generation (clean data, no planted errors)
-- Run while connected to the "solar_retail_analytics" database,
-- after Stage 7a. Safe to run more than once.
--
-- 1. Records the decision that the remaining tables are generated clean,
--    and marks the six unused error rules as rejected.
-- 2. Builds the day calendar with demand factors.
-- 3. Generates every demand line (product, day, quantity) before any
--    stock limit, about 17,600 lines.
-- 4. Groups lines into orders, with a channel, a customer and a time.
-- Stock limits, purchases and lost sales are handled in Stage 7c.
-- ============================================================

-- ------------------------------------------------------------
-- 1. Register: clean-data decision
-- ------------------------------------------------------------
INSERT INTO core.assumptions_register
    (area, assumption, proposed_value, basis, source_note)
VALUES
('quality','Remaining tables are generated clean',
 'opening stock, purchases, stock movements, sales and returns carry no planted errors',
 'user_provided',
 'Project decision to save time; the errors planted in suppliers, promotions, customers and products demonstrate cleaning')
ON CONFLICT (area, assumption) DO NOTHING;

-- Error rules that apply only to tables now generated clean (target: 6 rows)
UPDATE core.assumptions_register
SET status      = 'rejected',
    source_note = COALESCE(source_note, '') || ' | Not used: remaining tables are generated clean'
WHERE area = 'quality'
  AND assumption IN (
        'Missing purchase cost values',
        'Sales lines referencing a missing product',
        'Negative or zero quantities in sales lines',
        'Price typos (an extra or missing zero)',
        'Share of sales orders with a non-standard payment label',
        'Payment method label variants')
  AND status <> 'rejected';

-- ------------------------------------------------------------
-- 2. Day calendar with demand factors
-- ------------------------------------------------------------
CREATE TABLE IF NOT EXISTS answer_key.day_factors (
    d        DATE PRIMARY KEY,
    dow      INTEGER NOT NULL,
    f_dow    NUMERIC(5,2) NOT NULL,
    f_month  NUMERIC(6,4) NOT NULL,
    f_norm   NUMERIC(10,6) NOT NULL,
    tier     INTEGER NOT NULL
);

INSERT INTO answer_key.day_factors (d, dow, f_dow, f_month, f_norm, tier)
SELECT x.d, x.dow, x.f_dow, x.f_month,
       (x.f_dow * x.f_month) / AVG(x.f_dow * x.f_month) OVER (),
       x.tier
FROM (
    SELECT g::DATE AS d,
           EXTRACT(ISODOW FROM g)::INT AS dow,
           CASE WHEN EXTRACT(ISODOW FROM g) <= 5 THEN 1.00
                WHEN EXTRACT(ISODOW FROM g) = 6  THEN 0.35
                ELSE 0.15 END AS f_dow,
           0.85 + 0.30 * answer_key.pr('MONTH-' || to_char(g, 'YYYYMM')) AS f_month,
           ((g >= DATE '2025-03-03')::INT + (g >= DATE '2025-08-04')::INT
            + (g >= DATE '2026-07-06')::INT + (g >= DATE '2026-10-05')::INT) AS tier
    FROM generate_series(DATE '2024-11-01', DATE '2026-10-31', INTERVAL '1 day') AS g
) x
ON CONFLICT (d) DO NOTHING;

-- ------------------------------------------------------------
-- 3. Demand lines
--    Expected lines per product per day = base demand x day factor x
--    promotion uplift (1.5 in the promoted category during a promotion),
--    scaled so that the expected total is 17,600. Fractions become
--    whole lines by stochastic rounding.
-- ------------------------------------------------------------
CREATE TABLE IF NOT EXISTS answer_key.demand_lines (
    line_id       BIGSERIAL PRIMARY KEY,
    order_date    DATE NOT NULL,
    product_code  TEXT NOT NULL REFERENCES answer_key.products_truth (product_code),
    k             INTEGER NOT NULL,
    qty           INTEGER NOT NULL CHECK (qty > 0),
    basket_id     INTEGER,
    UNIQUE (order_date, product_code, k)
);

INSERT INTO answer_key.demand_lines (order_date, product_code, k, qty)
WITH cells AS (
    SELECT f.d, pp.product_code, pp.qty_min, pp.qty_max,
           pp.base_daily_lines * f.f_norm *
               CASE WHEN EXISTS (SELECT 1 FROM answer_key.promotions_truth pr2
                                 WHERE pr2.category_code = t.category_code
                                   AND f.d BETWEEN pr2.start_date AND pr2.end_date)
                    THEN 1.5 ELSE 1 END AS lam
    FROM answer_key.day_factors f
    CROSS JOIN answer_key.product_params pp
    JOIN answer_key.products_truth t ON t.product_code = pp.product_code
    WHERE t.intro_batch <= f.tier
),
tot AS (
    SELECT 17600.0 / SUM(lam) AS scale FROM cells
),
expanded AS (
    SELECT c.d, c.product_code, c.qty_min, c.qty_max,
           FLOOR(c.lam * tot.scale
                 + answer_key.pr('LINES-' || c.product_code || '-' || c.d::TEXT))::INT AS n_lines
    FROM cells c
    CROSS JOIN tot
)
SELECT e.d, e.product_code, k,
       e.qty_min + FLOOR(answer_key.pr('QTY-' || e.product_code || '-' || e.d::TEXT || '-' || k)
                         * (e.qty_max - e.qty_min + 1))::INT
FROM expanded e
CROSS JOIN LATERAL generate_series(1, e.n_lines) AS k
WHERE e.n_lines >= 1
  AND NOT EXISTS (SELECT 1 FROM answer_key.demand_lines)
ORDER BY e.d, e.product_code, k;

-- Basket assignment: lines of one day are spread at random over about
-- (lines / 1.86) baskets, which gives about 2.2 lines per non-empty order
UPDATE answer_key.demand_lines dl
SET basket_id = 1 + FLOOR(answer_key.pr('BASKET-' || dl.product_code || '-'
                                        || dl.order_date::TEXT || '-' || dl.k)
                          * GREATEST(1, ROUND(dc.n / 1.86)))::INT
FROM (SELECT order_date, COUNT(*) AS n
      FROM answer_key.demand_lines
      GROUP BY order_date) dc
WHERE dc.order_date = dl.order_date
  AND dl.basket_id IS NULL;

-- ------------------------------------------------------------
-- 4. Customers in creation order, then demand orders
-- ------------------------------------------------------------
CREATE TABLE IF NOT EXISTS answer_key.customers_ordered (
    idx            INTEGER PRIMARY KEY,
    customer_code  TEXT NOT NULL UNIQUE REFERENCES answer_key.customers_truth (customer_code),
    created_date   DATE NOT NULL
);

INSERT INTO answer_key.customers_ordered (idx, customer_code, created_date)
SELECT ROW_NUMBER() OVER (ORDER BY created_date, customer_code)::INT,
       customer_code, created_date
FROM answer_key.customers_truth
ON CONFLICT (idx) DO NOTHING;

CREATE TABLE IF NOT EXISTS answer_key.demand_orders (
    order_no       INTEGER PRIMARY KEY,
    order_date     DATE NOT NULL,
    basket_id      INTEGER NOT NULL,
    channel_code   TEXT NOT NULL REFERENCES core.channels (channel_code),
    customer_code  TEXT NOT NULL REFERENCES answer_key.customers_truth (customer_code),
    order_ts       TIMESTAMP NOT NULL,
    UNIQUE (order_date, basket_id)
);

INSERT INTO answer_key.demand_orders
    (order_no, order_date, basket_id, channel_code, customer_code, order_ts)
WITH o AS (
    SELECT b.order_date, b.basket_id,
           ROW_NUMBER() OVER (ORDER BY b.order_date, b.basket_id)::INT AS order_no
    FROM (SELECT DISTINCT order_date, basket_id FROM answer_key.demand_lines) b
),
ch AS (
    SELECT o.*,
           CASE WHEN EXTRACT(ISODOW FROM o.order_date) >= 6 THEN 'ONLINE'
                WHEN answer_key.pr('CHAN-' || o.order_date::TEXT || '-' || o.basket_id) < 0.23
                     THEN 'ONLINE'
                ELSE 'SHOP' END AS channel_code
    FROM o
)
SELECT ch.order_no, ch.order_date, ch.basket_id, ch.channel_code, co.customer_code,
       ch.order_date::TIMESTAMP
         + CASE WHEN ch.channel_code = 'SHOP'
                THEN INTERVAL '8 hours'
                     + FLOOR(answer_key.pr('TS-' || ch.order_date::TEXT || '-' || ch.basket_id)
                             * 32400)::INT * INTERVAL '1 second'
                ELSE FLOOR(answer_key.pr('TS-' || ch.order_date::TEXT || '-' || ch.basket_id)
                           * 86400)::INT * INTERVAL '1 second'
           END
FROM ch
JOIN answer_key.customers_ordered co
  ON co.idx = 1 + FLOOR(answer_key.pr('CUST-' || ch.order_date::TEXT || '-' || ch.basket_id)
                        * (SELECT COUNT(*) FROM answer_key.customers_truth ct
                           WHERE ct.created_date <= ch.order_date))::INT
WHERE NOT EXISTS (SELECT 1 FROM answer_key.demand_orders);

-- ------------------------------------------------------------
-- 5. Stage 7b checks (expected: 14 rows, all PASS)
-- ------------------------------------------------------------
SELECT 'register rows rejected (unused error rules)' AS check_name,
       COUNT(*)::NUMERIC AS result,
       CASE WHEN COUNT(*) = 6 THEN 'PASS' ELSE 'FAIL' END AS status
FROM core.assumptions_register WHERE status = 'rejected'
UNION ALL
SELECT 'total register rows', COUNT(*),
       CASE WHEN COUNT(*) = 122 THEN 'PASS' ELSE 'FAIL' END
FROM core.assumptions_register
UNION ALL
SELECT 'calendar days', COUNT(*),
       CASE WHEN COUNT(*) = 730 THEN 'PASS' ELSE 'FAIL' END
FROM answer_key.day_factors
UNION ALL
SELECT 'average normalised day factor equals 1', ROUND(AVG(f_norm), 4),
       CASE WHEN ABS(AVG(f_norm) - 1) < 0.0001 THEN 'PASS' ELSE 'FAIL' END
FROM answer_key.day_factors
UNION ALL
SELECT 'demand lines (expected near 17600)', COUNT(*),
       CASE WHEN COUNT(*) BETWEEN 17000 AND 18200 THEN 'PASS' ELSE 'FAIL' END
FROM answer_key.demand_lines
UNION ALL
SELECT 'demand orders (expected near 8000)', COUNT(*),
       CASE WHEN COUNT(*) BETWEEN 7300 AND 8700 THEN 'PASS' ELSE 'FAIL' END
FROM answer_key.demand_orders
UNION ALL
SELECT 'average lines per order (2.0 to 2.5)',
       ROUND((SELECT COUNT(*) FROM answer_key.demand_lines)::NUMERIC
             / (SELECT COUNT(*) FROM answer_key.demand_orders), 2),
       CASE WHEN (SELECT COUNT(*) FROM answer_key.demand_lines)::NUMERIC
                 / (SELECT COUNT(*) FROM answer_key.demand_orders) BETWEEN 2.0 AND 2.5
            THEN 'PASS' ELSE 'FAIL' END
UNION ALL
SELECT 'lines with no matching order', COUNT(*),
       CASE WHEN COUNT(*) = 0 THEN 'PASS' ELSE 'FAIL' END
FROM answer_key.demand_lines dl
WHERE NOT EXISTS (SELECT 1 FROM answer_key.demand_orders o
                  WHERE o.order_date = dl.order_date AND o.basket_id = dl.basket_id)
UNION ALL
SELECT 'lines dated before the product introduction', COUNT(*),
       CASE WHEN COUNT(*) = 0 THEN 'PASS' ELSE 'FAIL' END
FROM answer_key.demand_lines dl
JOIN answer_key.products_truth t ON t.product_code = dl.product_code
WHERE dl.order_date < t.introduced_date
UNION ALL
SELECT 'quantities outside the category range', COUNT(*),
       CASE WHEN COUNT(*) = 0 THEN 'PASS' ELSE 'FAIL' END
FROM answer_key.demand_lines dl
JOIN answer_key.product_params pp ON pp.product_code = dl.product_code
WHERE dl.qty < pp.qty_min OR dl.qty > pp.qty_max
UNION ALL
SELECT 'shop orders on a weekend', COUNT(*),
       CASE WHEN COUNT(*) = 0 THEN 'PASS' ELSE 'FAIL' END
FROM answer_key.demand_orders
WHERE channel_code = 'SHOP' AND EXTRACT(ISODOW FROM order_date) >= 6
UNION ALL
SELECT 'online share of orders in percent (27 to 33)',
       ROUND(100.0 * SUM(CASE WHEN channel_code = 'ONLINE' THEN 1 ELSE 0 END) / COUNT(*), 1),
       CASE WHEN 100.0 * SUM(CASE WHEN channel_code = 'ONLINE' THEN 1 ELSE 0 END) / COUNT(*)
                 BETWEEN 27 AND 33 THEN 'PASS' ELSE 'FAIL' END
FROM answer_key.demand_orders
UNION ALL
SELECT 'orders placed before the customer existed', COUNT(*),
       CASE WHEN COUNT(*) = 0 THEN 'PASS' ELSE 'FAIL' END
FROM answer_key.demand_orders o
JOIN answer_key.customers_truth c ON c.customer_code = o.customer_code
WHERE c.created_date > o.order_date
UNION ALL
SELECT 'accessory share of lines in percent (30 to 44)',
       ROUND(100.0 * SUM(CASE WHEN t.category_code = 'ACCESSORY' THEN 1 ELSE 0 END) / COUNT(*), 1),
       CASE WHEN 100.0 * SUM(CASE WHEN t.category_code = 'ACCESSORY' THEN 1 ELSE 0 END) / COUNT(*)
                 BETWEEN 30 AND 44 THEN 'PASS' ELSE 'FAIL' END
FROM answer_key.demand_lines dl
JOIN answer_key.products_truth t ON t.product_code = dl.product_code;
