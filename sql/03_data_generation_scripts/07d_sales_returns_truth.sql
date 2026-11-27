-- ============================================================
-- Stage 7d: Sales, payments and returns truth (clean data)
-- Run while connected to the "solar_retail_analytics" database,
-- after Stage 7c. Safe to run more than once.
--
-- 1. Adds 3 proposed register rows.
-- 2. Builds the sales orders that have at least one filled line,
--    numbered without gaps, each with a payment method.
-- 3. Builds the filled sales lines with list price, promotion discount
--    and net price.
-- 4. Builds the returns (1.5 percent of sold lines).
-- Nothing is loaded into the raw layer yet; that is Stage 7e.
-- ============================================================

-- ------------------------------------------------------------
-- 1. Register rows (proposed)
-- ------------------------------------------------------------
INSERT INTO core.assumptions_register
    (area, assumption, proposed_value, basis, source_note)
VALUES
('payments','Payment method mix by channel (percent)',
 'shop: M-Pesa 48.57, Airtel Money 9.14, bank 20.86, cash 21.43; online: M-Pesa 70, Airtel Money 12, bank 18',
 'assumption','Chosen so that the overall mix is close to M-Pesa 55, bank 20, cash 15, Airtel Money 10; cash is shop-only'),
('returns','Return selection',
 '1.5 percent of sold lines, chosen among lines whose return date falls inside the window; the refund equals the returned quantity times the net price paid',
 'assumption','Generation rule'),
('numbering','Document numbers',
 'Sales orders SO-000001 upward without gaps (orders with no filled line do not exist); purchase orders, returns and stock movements are numbered the same way in date order',
 'assumption','Generation rule')
ON CONFLICT (area, assumption) DO NOTHING;

-- ------------------------------------------------------------
-- 2. Sales orders (only orders with at least one filled line)
-- ------------------------------------------------------------
CREATE TABLE IF NOT EXISTS answer_key.sales_orders_truth (
    so_no                 INTEGER PRIMARY KEY,
    order_no              INTEGER NOT NULL UNIQUE REFERENCES answer_key.demand_orders (order_no),
    order_date            DATE NOT NULL,
    order_ts              TIMESTAMP NOT NULL,
    channel_code          TEXT NOT NULL REFERENCES core.channels (channel_code),
    customer_code         TEXT NOT NULL REFERENCES answer_key.customers_truth (customer_code),
    payment_method_code   TEXT NOT NULL REFERENCES core.payment_methods (payment_method_code)
);

INSERT INTO answer_key.sales_orders_truth
    (so_no, order_no, order_date, order_ts, channel_code, customer_code, payment_method_code)
SELECT ROW_NUMBER() OVER (ORDER BY o.order_no)::INT,
       o.order_no, o.order_date, o.order_ts, o.channel_code, o.customer_code,
       CASE WHEN o.channel_code = 'SHOP' THEN
                CASE WHEN x.u < 0.4857 THEN 'MPESA'
                     WHEN x.u < 0.5771 THEN 'AIRTEL'
                     WHEN x.u < 0.7857 THEN 'BANK'
                     ELSE 'CASH' END
            ELSE
                CASE WHEN x.u < 0.70 THEN 'MPESA'
                     WHEN x.u < 0.82 THEN 'AIRTEL'
                     ELSE 'BANK' END
       END
FROM answer_key.demand_orders o
CROSS JOIN LATERAL (SELECT answer_key.pr('PAY-' || o.order_no) AS u) x
WHERE EXISTS (SELECT 1
              FROM answer_key.demand_lines dl
              JOIN answer_key.line_fulfilment lf ON lf.line_id = dl.line_id AND lf.fulfilled
              WHERE dl.order_date = o.order_date AND dl.basket_id = o.basket_id)
  AND NOT EXISTS (SELECT 1 FROM answer_key.sales_orders_truth);

-- ------------------------------------------------------------
-- 3. Sales lines (filled lines only)
--    The promotion discount applies when the line date falls inside a
--    promotion for the product's category.
-- ------------------------------------------------------------
CREATE TABLE IF NOT EXISTS answer_key.sales_lines_truth (
    line_id             BIGINT PRIMARY KEY REFERENCES answer_key.demand_lines (line_id),
    so_no               INTEGER NOT NULL REFERENCES answer_key.sales_orders_truth (so_no),
    line_no             INTEGER NOT NULL,
    product_code        TEXT NOT NULL REFERENCES answer_key.products_truth (product_code),
    qty                 INTEGER NOT NULL CHECK (qty > 0),
    list_price_kes      NUMERIC(12,2) NOT NULL,
    discount_pct        NUMERIC(5,2) NOT NULL DEFAULT 0,
    promo_code          TEXT REFERENCES answer_key.promotions_truth (promo_code),
    net_unit_price_kes  NUMERIC(12,2) NOT NULL,
    order_date          DATE NOT NULL,
    UNIQUE (so_no, line_no)
);

INSERT INTO answer_key.sales_lines_truth
    (line_id, so_no, line_no, product_code, qty, list_price_kes, discount_pct,
     promo_code, net_unit_price_kes, order_date)
SELECT dl.line_id,
       so.so_no,
       ROW_NUMBER() OVER (PARTITION BY so.so_no ORDER BY dl.line_id)::INT,
       dl.product_code,
       dl.qty,
       t.list_price_kes,
       COALESCE(pm.discount_pct, 0),
       pm.promo_code,
       ROUND(t.list_price_kes * (1 - COALESCE(pm.discount_pct, 0) / 100), 2),
       dl.order_date
FROM answer_key.demand_lines dl
JOIN answer_key.line_fulfilment lf ON lf.line_id = dl.line_id AND lf.fulfilled
JOIN answer_key.demand_orders o ON o.order_date = dl.order_date AND o.basket_id = dl.basket_id
JOIN answer_key.sales_orders_truth so ON so.order_no = o.order_no
JOIN answer_key.products_truth t ON t.product_code = dl.product_code
LEFT JOIN answer_key.promotions_truth pm
       ON pm.category_code = t.category_code
      AND dl.order_date BETWEEN pm.start_date AND pm.end_date
WHERE NOT EXISTS (SELECT 1 FROM answer_key.sales_lines_truth);

-- ------------------------------------------------------------
-- 4. Returns: 1.5 percent of sold lines, 3 to 30 days after the sale,
--    only where the return date is on or before 2026-10-31
-- ------------------------------------------------------------
CREATE TABLE IF NOT EXISTS answer_key.returns_truth (
    rt_no         INTEGER PRIMARY KEY,
    line_id       BIGINT NOT NULL UNIQUE REFERENCES answer_key.sales_lines_truth (line_id),
    so_no         INTEGER NOT NULL,
    line_no       INTEGER NOT NULL,
    product_code  TEXT NOT NULL REFERENCES answer_key.products_truth (product_code),
    return_date   DATE NOT NULL,
    qty           INTEGER NOT NULL CHECK (qty > 0),
    refund_kes    NUMERIC(14,2) NOT NULL
);

INSERT INTO answer_key.returns_truth
    (rt_no, line_id, so_no, line_no, product_code, return_date, qty, refund_kes)
WITH cand AS (
    SELECT sl.line_id, sl.so_no, sl.line_no, sl.product_code, sl.qty, sl.net_unit_price_kes,
           sl.order_date + 3 + FLOOR(answer_key.pr('RDELAY-' || sl.line_id) * 28)::INT AS return_date
    FROM answer_key.sales_lines_truth sl
),
elig AS (
    SELECT c.* FROM cand c WHERE c.return_date <= DATE '2026-10-31'
),
ranked AS (
    SELECT e.*,
           ROW_NUMBER() OVER (ORDER BY answer_key.pr('RETURN-' || e.line_id), e.line_id) AS rn
    FROM elig e
),
chosen AS (
    SELECT r.*,
           1 + FLOOR(answer_key.pr('RQTY-' || r.line_id) * r.qty)::INT AS rq
    FROM ranked r
    WHERE r.rn <= (SELECT ROUND(0.015 * COUNT(*))::INT FROM answer_key.sales_lines_truth)
)
SELECT ROW_NUMBER() OVER (ORDER BY c.return_date, c.line_id)::INT,
       c.line_id, c.so_no, c.line_no, c.product_code, c.return_date,
       c.rq,
       ROUND(c.rq * c.net_unit_price_kes, 2)
FROM chosen c
WHERE NOT EXISTS (SELECT 1 FROM answer_key.returns_truth);

-- ------------------------------------------------------------
-- 5. Stage 7d checks (expected: 12 rows, all PASS)
-- ------------------------------------------------------------
SELECT 'total register rows' AS check_name, COUNT(*)::NUMERIC AS result,
       CASE WHEN COUNT(*) = 131 THEN 'PASS' ELSE 'FAIL' END AS status
FROM core.assumptions_register
UNION ALL
SELECT 'sales orders differ from orders with a filled line', ABS(
           (SELECT COUNT(*) FROM answer_key.sales_orders_truth)
         - (SELECT COUNT(*) FROM (SELECT DISTINCT dl.order_date, dl.basket_id
                                  FROM answer_key.demand_lines dl
                                  JOIN answer_key.line_fulfilment lf
                                    ON lf.line_id = dl.line_id AND lf.fulfilled) q)),
       CASE WHEN (SELECT COUNT(*) FROM answer_key.sales_orders_truth)
               = (SELECT COUNT(*) FROM (SELECT DISTINCT dl.order_date, dl.basket_id
                                        FROM answer_key.demand_lines dl
                                        JOIN answer_key.line_fulfilment lf
                                          ON lf.line_id = dl.line_id AND lf.fulfilled) q)
            THEN 'PASS' ELSE 'FAIL' END
UNION ALL
SELECT 'sales lines differ from filled demand lines', ABS(
           (SELECT COUNT(*) FROM answer_key.sales_lines_truth)
         - (SELECT COUNT(*) FROM answer_key.line_fulfilment WHERE fulfilled)),
       CASE WHEN (SELECT COUNT(*) FROM answer_key.sales_lines_truth)
               = (SELECT COUNT(*) FROM answer_key.line_fulfilment WHERE fulfilled)
            THEN 'PASS' ELSE 'FAIL' END
UNION ALL
SELECT 'sales orders with no lines', COUNT(*),
       CASE WHEN COUNT(*) = 0 THEN 'PASS' ELSE 'FAIL' END
FROM answer_key.sales_orders_truth so
WHERE NOT EXISTS (SELECT 1 FROM answer_key.sales_lines_truth sl WHERE sl.so_no = so.so_no)
UNION ALL
SELECT 'average lines per order (1.9 to 2.5)',
       ROUND((SELECT COUNT(*) FROM answer_key.sales_lines_truth)::NUMERIC
             / (SELECT COUNT(*) FROM answer_key.sales_orders_truth), 2),
       CASE WHEN (SELECT COUNT(*) FROM answer_key.sales_lines_truth)::NUMERIC
                 / (SELECT COUNT(*) FROM answer_key.sales_orders_truth) BETWEEN 1.9 AND 2.5
            THEN 'PASS' ELSE 'FAIL' END
UNION ALL
SELECT 'discounted lines as percent of lines (1 to 15)',
       ROUND(100.0 * SUM(CASE WHEN discount_pct > 0 THEN 1 ELSE 0 END) / COUNT(*), 1),
       CASE WHEN 100.0 * SUM(CASE WHEN discount_pct > 0 THEN 1 ELSE 0 END) / COUNT(*)
                 BETWEEN 1 AND 15 THEN 'PASS' ELSE 'FAIL' END
FROM answer_key.sales_lines_truth
UNION ALL
SELECT 'net price above list price', COUNT(*),
       CASE WHEN COUNT(*) = 0 THEN 'PASS' ELSE 'FAIL' END
FROM answer_key.sales_lines_truth WHERE net_unit_price_kes > list_price_kes
UNION ALL
SELECT 'discounted lines without a promotion code', COUNT(*),
       CASE WHEN COUNT(*) = 0 THEN 'PASS' ELSE 'FAIL' END
FROM answer_key.sales_lines_truth WHERE discount_pct > 0 AND promo_code IS NULL
UNION ALL
SELECT 'returns differ from 1.5 percent of lines', ABS(
           (SELECT COUNT(*) FROM answer_key.returns_truth)
         - (SELECT ROUND(0.015 * COUNT(*)) FROM answer_key.sales_lines_truth)),
       CASE WHEN (SELECT COUNT(*) FROM answer_key.returns_truth)
               = (SELECT ROUND(0.015 * COUNT(*)) FROM answer_key.sales_lines_truth)
            THEN 'PASS' ELSE 'FAIL' END
UNION ALL
SELECT 'returns outside 3 to 30 days, after the window, or above the sold quantity', COUNT(*),
       CASE WHEN COUNT(*) = 0 THEN 'PASS' ELSE 'FAIL' END
FROM answer_key.returns_truth rt
JOIN answer_key.sales_lines_truth sl ON sl.line_id = rt.line_id
WHERE rt.return_date < sl.order_date + 3
   OR rt.return_date > sl.order_date + 30
   OR rt.return_date > DATE '2026-10-31'
   OR rt.qty > sl.qty
UNION ALL
SELECT 'cash payments on online orders', COUNT(*),
       CASE WHEN COUNT(*) = 0 THEN 'PASS' ELSE 'FAIL' END
FROM answer_key.sales_orders_truth
WHERE payment_method_code = 'CASH' AND channel_code = 'ONLINE'
UNION ALL
SELECT 'payment methods within 5 points of the register mix', COUNT(*),
       CASE WHEN COUNT(*) = 4 THEN 'PASS' ELSE 'FAIL' END
FROM core.payment_methods pm
WHERE ABS(100.0 * (SELECT COUNT(*) FROM answer_key.sales_orders_truth so
                   WHERE so.payment_method_code = pm.payment_method_code)
              / (SELECT COUNT(*) FROM answer_key.sales_orders_truth)
          - pm.default_mix_pct) <= 5;
