-- ============================================================
-- Stage 10b: Mart fact tables (star schema, part 2 of 2)
-- Run while connected to the "solar_retail_analytics" database,
-- after Stage 10a. Safe to run more than once (skips rows already loaded).
--
-- Facts (one row per event):
--   mart.fact_sales_line     one row per sales order line, with cost of goods sold
--   mart.fact_purchase_line  one row per purchase order line
--   mart.fact_return         one row per return
--   mart.fact_stock_month    one row per product per month end: stock, value, cover
--
-- Two modelling rules are written to the assumptions register as PROPOSED
-- (they are not accepted until you review them):
--   1. Unit cost of a sale = the landed unit cost of the most recent
--      purchase received on or before the sale date; before the first
--      receipt, the opening stock unit cost. (Last-cost method. It is
--      simple and traceable; it is not weighted-average or FIFO costing.)
--   2. Months of cover = units on hand at month end divided by the average
--      monthly units sold over the latest three months (fewer at the start).
--      Where that average is zero, cover is left empty, not infinite.
--
-- Not in this mart, and why: sales that were lost because an item was out
-- of stock. A real retailer's records do not hold them either, so no table
-- here can show them; stock-outs are visible only as months with zero stock.
--
-- Two indexes are added to core tables to keep the stock calculations fast.
-- They change no data.
-- ============================================================

-- ------------------------------------------------------------
-- 0. Register rows (proposed) and speed-up indexes
-- ------------------------------------------------------------
INSERT INTO core.assumptions_register
    (area, assumption, proposed_value, basis, source_note)
VALUES
('scope','Unit cost of a sale in the mart',
 'landed unit cost of the latest purchase received on or before the sale date; opening stock cost before the first receipt',
 'assumption','Modelling rule (last-cost method); not weighted-average or FIFO'),
('scope','Months of cover definition',
 'units on hand at month end divided by average monthly units sold over the latest three months',
 'assumption','Modelling rule; empty where recent sales are zero')
ON CONFLICT (area, assumption) DO NOTHING;

CREATE INDEX IF NOT EXISTS ix_core_stock_movements_product_date
    ON core.stock_movements (product_code, movement_date);
CREATE INDEX IF NOT EXISTS ix_core_po_lines_product
    ON core.purchase_order_lines (product_code);

-- ------------------------------------------------------------
-- 1. Sales lines
-- ------------------------------------------------------------
CREATE TABLE IF NOT EXISTS mart.fact_sales_line (
    order_number          TEXT NOT NULL,
    line_no               INTEGER NOT NULL,
    date_key              INTEGER NOT NULL REFERENCES mart.dim_date (date_key),
    product_code          TEXT NOT NULL REFERENCES mart.dim_product (product_code),
    customer_code         TEXT NOT NULL REFERENCES mart.dim_customer (customer_code),
    channel_code          TEXT NOT NULL REFERENCES mart.dim_channel (channel_code),
    payment_method_code   TEXT NOT NULL REFERENCES mart.dim_payment_method (payment_method_code),
    promo_code            TEXT NOT NULL REFERENCES mart.dim_promotion (promo_code),
    quantity              INTEGER NOT NULL,
    list_price_kes        NUMERIC NOT NULL,
    discount_pct          NUMERIC NOT NULL,
    net_unit_price_kes    NUMERIC NOT NULL,
    revenue_kes           NUMERIC(16,2) NOT NULL,
    discount_kes          NUMERIC(16,2) NOT NULL,
    unit_cost_kes         NUMERIC(14,2) NOT NULL,
    cogs_kes              NUMERIC(16,2) NOT NULL,
    gross_margin_kes      NUMERIC(16,2) NOT NULL,
    returned_qty          INTEGER NOT NULL,
    refund_kes            NUMERIC(16,2) NOT NULL,
    net_margin_kes        NUMERIC(16,2) NOT NULL,
    PRIMARY KEY (order_number, line_no)
);

INSERT INTO mart.fact_sales_line
SELECT l.order_number, l.line_no, dd.date_key, l.product_code, so.customer_code,
       so.channel_code, so.payment_method_code, COALESCE(l.promo_code, 'NONE'),
       l.quantity, l.list_price_kes, l.discount_pct, l.net_unit_price_kes,
       l.line_revenue_kes,
       ROUND(l.quantity * (l.list_price_kes - l.net_unit_price_kes), 2),
       c.unit_cost,
       ROUND(l.quantity * c.unit_cost, 2),
       l.line_revenue_kes - ROUND(l.quantity * c.unit_cost, 2),
       COALESCE(r.ret_qty, 0),
       COALESCE(r.refund, 0),
       l.line_revenue_kes - COALESCE(r.refund, 0)
           - ROUND((l.quantity - COALESCE(r.ret_qty, 0)) * c.unit_cost, 2)
FROM core.sales_order_lines l
JOIN core.sales_orders so ON so.order_number = l.order_number
JOIN mart.dim_date dd ON dd.full_date = so.order_date
LEFT JOIN (SELECT order_number, line_no, SUM(quantity) AS ret_qty, SUM(refund_amount_kes) AS refund
           FROM core.returns GROUP BY order_number, line_no) r
       ON r.order_number = l.order_number AND r.line_no = l.line_no
CROSS JOIN LATERAL (
    SELECT COALESCE(
        (SELECT pol.landed_unit_cost_kes
         FROM core.purchase_order_lines pol
         JOIN core.purchase_orders po ON po.po_number = pol.po_number
         WHERE pol.product_code = l.product_code
           AND po.received_date <= so.order_date
         ORDER BY po.received_date DESC, po.po_number DESC
         LIMIT 1),
        (SELECT os.unit_cost_kes FROM core.opening_stock os
         WHERE os.product_code = l.product_code
         ORDER BY os.as_of_date DESC LIMIT 1)
    ) AS unit_cost
) c
ON CONFLICT (order_number, line_no) DO NOTHING;

-- ------------------------------------------------------------
-- 2. Purchase lines
-- ------------------------------------------------------------
CREATE TABLE IF NOT EXISTS mart.fact_purchase_line (
    po_number              TEXT NOT NULL,
    line_no                INTEGER NOT NULL,
    order_date_key         INTEGER NOT NULL REFERENCES mart.dim_date (date_key),
    received_date_key      INTEGER REFERENCES mart.dim_date (date_key),
    product_code           TEXT NOT NULL REFERENCES mart.dim_product (product_code),
    supplier_code          TEXT NOT NULL REFERENCES mart.dim_supplier (supplier_code),
    currency_code          TEXT NOT NULL,
    fx_rate                NUMERIC NOT NULL,
    quantity               INTEGER NOT NULL,
    unit_cost_native       NUMERIC NOT NULL,
    freight_pct            NUMERIC NOT NULL,
    duty_pct               NUMERIC NOT NULL,
    landed_unit_cost_kes   NUMERIC(14,2) NOT NULL,
    landed_cost_total_kes  NUMERIC(16,2) NOT NULL,
    is_open                BOOLEAN NOT NULL,
    actual_lead_days       INTEGER,
    PRIMARY KEY (po_number, line_no)
);

INSERT INTO mart.fact_purchase_line
SELECT l.po_number, l.line_no, od.date_key, rd.date_key, l.product_code, po.supplier_code,
       po.currency_code, po.fx_rate, l.quantity, l.unit_cost_native, l.freight_pct, l.duty_pct,
       l.landed_unit_cost_kes, ROUND(l.quantity * l.landed_unit_cost_kes, 2),
       (po.received_date IS NULL),
       (po.received_date - po.order_date)
FROM core.purchase_order_lines l
JOIN core.purchase_orders po ON po.po_number = l.po_number
JOIN mart.dim_date od ON od.full_date = po.order_date
LEFT JOIN mart.dim_date rd ON rd.full_date = po.received_date
ON CONFLICT (po_number, line_no) DO NOTHING;

-- ------------------------------------------------------------
-- 3. Returns
-- ------------------------------------------------------------
CREATE TABLE IF NOT EXISTS mart.fact_return (
    return_number       TEXT PRIMARY KEY,
    date_key            INTEGER NOT NULL REFERENCES mart.dim_date (date_key),
    order_number        TEXT NOT NULL,
    line_no             INTEGER NOT NULL,
    product_code        TEXT NOT NULL REFERENCES mart.dim_product (product_code),
    customer_code       TEXT NOT NULL REFERENCES mart.dim_customer (customer_code),
    quantity            INTEGER NOT NULL,
    claim_type          TEXT NOT NULL,
    refund_amount_kes   NUMERIC(16,2) NOT NULL,
    days_after_sale     INTEGER NOT NULL
);

INSERT INTO mart.fact_return
SELECT r.return_number, dd.date_key, r.order_number, r.line_no, l.product_code, so.customer_code,
       r.quantity, r.claim_type, r.refund_amount_kes, (r.return_date - so.order_date)
FROM core.returns r
JOIN core.sales_order_lines l ON l.order_number = r.order_number AND l.line_no = r.line_no
JOIN core.sales_orders so ON so.order_number = r.order_number
JOIN mart.dim_date dd ON dd.full_date = r.return_date
ON CONFLICT (return_number) DO NOTHING;

-- ------------------------------------------------------------
-- 4. Monthly stock snapshot, one row per product per month end, from the
--    month the product is introduced. Window: 2024-11-30 to 2026-10-31.
-- ------------------------------------------------------------
CREATE TABLE IF NOT EXISTS mart.fact_stock_month (
    product_code        TEXT NOT NULL REFERENCES mart.dim_product (product_code),
    month_end_key       INTEGER NOT NULL REFERENCES mart.dim_date (date_key),
    year_month          TEXT NOT NULL,
    on_hand_units       INTEGER NOT NULL,
    units_sold_month    INTEGER NOT NULL,
    avg_units_3m        NUMERIC(12,2) NOT NULL,
    unit_cost_kes       NUMERIC(14,2),
    stock_value_kes     NUMERIC(16,2) NOT NULL,
    months_of_cover     NUMERIC(10,2),
    is_out_of_stock     BOOLEAN NOT NULL,
    PRIMARY KEY (product_code, month_end_key)
);

INSERT INTO mart.fact_stock_month
WITH months AS (
    SELECT full_date AS me, date_key, month_start AS ms, year_month
    FROM mart.dim_date
    WHERE is_month_end AND full_date BETWEEN DATE '2024-11-30' AND DATE '2026-10-31'
),
pm AS (
    SELECT p.product_code, m.me, m.date_key, m.ms, m.year_month
    FROM core.products p
    JOIN months m ON p.introduced_date <= m.me
),
calc AS (
    SELECT pm.*,
           (COALESCE((SELECT SUM(os.quantity) FROM core.opening_stock os
                      WHERE os.product_code = pm.product_code AND os.as_of_date <= pm.me), 0)
          + COALESCE((SELECT SUM(sm.quantity) FROM core.stock_movements sm
                      WHERE sm.product_code = pm.product_code AND sm.movement_date <= pm.me), 0))::INT AS on_hand,
           COALESCE((SELECT -SUM(sm.quantity) FROM core.stock_movements sm
                     WHERE sm.product_code = pm.product_code AND sm.reason_code = 'SOLD'
                       AND sm.movement_date BETWEEN pm.ms AND pm.me), 0)::INT AS units_sold,
           COALESCE(
               (SELECT pol.landed_unit_cost_kes
                FROM core.purchase_order_lines pol
                JOIN core.purchase_orders po ON po.po_number = pol.po_number
                WHERE pol.product_code = pm.product_code AND po.received_date <= pm.me
                ORDER BY po.received_date DESC, po.po_number DESC LIMIT 1),
               (SELECT os.unit_cost_kes FROM core.opening_stock os
                WHERE os.product_code = pm.product_code ORDER BY os.as_of_date DESC LIMIT 1)
           ) AS unit_cost
    FROM pm
),
w AS (
    SELECT calc.*,
           AVG(units_sold) OVER (PARTITION BY product_code ORDER BY me
                                 ROWS BETWEEN 2 PRECEDING AND CURRENT ROW) AS avg3
    FROM calc
)
SELECT w.product_code, w.date_key, w.year_month, w.on_hand, w.units_sold,
       ROUND(w.avg3, 2), ROUND(w.unit_cost, 2),
       ROUND(w.on_hand * COALESCE(w.unit_cost, 0), 2),
       CASE WHEN w.avg3 > 0 THEN ROUND(w.on_hand / w.avg3, 2) END,
       (w.on_hand = 0)
FROM w
ON CONFLICT (product_code, month_end_key) DO NOTHING;

-- ------------------------------------------------------------
-- 5. Stage 10b checks (expected: 16 rows; 10 PASS and 6 INFO)
-- ------------------------------------------------------------
SELECT 'mart fact tables created' AS check_name, COUNT(*)::NUMERIC AS result,
       CASE WHEN COUNT(*) = 4 THEN 'PASS' ELSE 'FAIL' END AS status
FROM information_schema.tables
WHERE table_schema = 'mart'
  AND table_name IN ('fact_sales_line','fact_purchase_line','fact_return','fact_stock_month')
UNION ALL
SELECT 'sales lines differing from core',
       ABS((SELECT COUNT(*) FROM mart.fact_sales_line) - (SELECT COUNT(*) FROM core.sales_order_lines)),
       CASE WHEN (SELECT COUNT(*) FROM mart.fact_sales_line) = (SELECT COUNT(*) FROM core.sales_order_lines)
            THEN 'PASS' ELSE 'FAIL' END
UNION ALL
SELECT 'sales revenue difference, mart vs core (KES)',
       ROUND(ABS((SELECT SUM(revenue_kes) FROM mart.fact_sales_line)
               - (SELECT SUM(line_revenue_kes) FROM core.sales_order_lines)), 2),
       CASE WHEN ABS((SELECT SUM(revenue_kes) FROM mart.fact_sales_line)
                   - (SELECT SUM(line_revenue_kes) FROM core.sales_order_lines)) < 0.005
            THEN 'PASS' ELSE 'FAIL' END
UNION ALL
SELECT 'sales lines whose unit cost is missing or not positive', COUNT(*),
       CASE WHEN COUNT(*) = 0 THEN 'PASS' ELSE 'FAIL' END
FROM mart.fact_sales_line WHERE unit_cost_kes IS NULL OR unit_cost_kes <= 0
UNION ALL
SELECT 'returned units above units sold on any line', COUNT(*),
       CASE WHEN COUNT(*) = 0 THEN 'PASS' ELSE 'FAIL' END
FROM mart.fact_sales_line WHERE returned_qty > quantity
UNION ALL
SELECT 'return rows, units and refunds differing from core',
       ABS((SELECT COUNT(*) FROM mart.fact_return) - (SELECT COUNT(*) FROM core.returns))
     + ABS((SELECT COALESCE(SUM(quantity), 0) FROM mart.fact_return) - (SELECT COALESCE(SUM(quantity), 0) FROM core.returns))
     + ABS((SELECT COALESCE(SUM(refund_amount_kes), 0) FROM mart.fact_return)
         - (SELECT COALESCE(SUM(refund_amount_kes), 0) FROM core.returns))
     + ABS((SELECT COALESCE(SUM(refund_kes), 0) FROM mart.fact_sales_line)
         - (SELECT COALESCE(SUM(refund_amount_kes), 0) FROM core.returns)),
       CASE WHEN (SELECT COUNT(*) FROM mart.fact_return) = (SELECT COUNT(*) FROM core.returns)
             AND (SELECT COALESCE(SUM(quantity), 0) FROM mart.fact_return) = (SELECT COALESCE(SUM(quantity), 0) FROM core.returns)
             AND ABS((SELECT COALESCE(SUM(refund_amount_kes), 0) FROM mart.fact_return)
                   - (SELECT COALESCE(SUM(refund_amount_kes), 0) FROM core.returns)) < 0.005
             AND ABS((SELECT COALESCE(SUM(refund_kes), 0) FROM mart.fact_sales_line)
                   - (SELECT COALESCE(SUM(refund_amount_kes), 0) FROM core.returns)) < 0.005
            THEN 'PASS' ELSE 'FAIL' END
UNION ALL
SELECT 'purchase lines and landed cost differing from core',
       ABS((SELECT COUNT(*) FROM mart.fact_purchase_line) - (SELECT COUNT(*) FROM core.purchase_order_lines))
     + ROUND(ABS((SELECT SUM(landed_cost_total_kes) FROM mart.fact_purchase_line)
               - (SELECT SUM(ROUND(quantity * landed_unit_cost_kes, 2)) FROM core.purchase_order_lines)), 2),
       CASE WHEN (SELECT COUNT(*) FROM mart.fact_purchase_line) = (SELECT COUNT(*) FROM core.purchase_order_lines)
             AND ABS((SELECT SUM(landed_cost_total_kes) FROM mart.fact_purchase_line)
                   - (SELECT SUM(ROUND(quantity * landed_unit_cost_kes, 2)) FROM core.purchase_order_lines)) < 0.005
            THEN 'PASS' ELSE 'FAIL' END
UNION ALL
SELECT 'stock snapshot rows differing from product-months expected',
       ABS((SELECT COUNT(*) FROM mart.fact_stock_month)
         - (SELECT COUNT(*) FROM core.products p
            JOIN mart.dim_date d ON d.is_month_end
             AND d.full_date BETWEEN DATE '2024-11-30' AND DATE '2026-10-31'
             AND p.introduced_date <= d.full_date)),
       CASE WHEN (SELECT COUNT(*) FROM mart.fact_stock_month)
               = (SELECT COUNT(*) FROM core.products p
                  JOIN mart.dim_date d ON d.is_month_end
                   AND d.full_date BETWEEN DATE '2024-11-30' AND DATE '2026-10-31'
                   AND p.introduced_date <= d.full_date)
            THEN 'PASS' ELSE 'FAIL' END
UNION ALL
SELECT 'closing units at 2026-10-31 differing from opening plus all movements',
       ABS((SELECT SUM(on_hand_units) FROM mart.fact_stock_month WHERE month_end_key = 20261031)
         - ((SELECT SUM(quantity) FROM core.opening_stock) + (SELECT SUM(quantity) FROM core.stock_movements))),
       CASE WHEN (SELECT SUM(on_hand_units) FROM mart.fact_stock_month WHERE month_end_key = 20261031)
               = (SELECT SUM(quantity) FROM core.opening_stock) + (SELECT SUM(quantity) FROM core.stock_movements)
            THEN 'PASS' ELSE 'FAIL' END
UNION ALL
SELECT 'stock snapshot rows with negative stock', COUNT(*),
       CASE WHEN COUNT(*) = 0 THEN 'PASS' ELSE 'FAIL' END
FROM mart.fact_stock_month WHERE on_hand_units < 0
UNION ALL
SELECT 'gross margin before returns, percent of revenue',
       ROUND(100.0 * SUM(gross_margin_kes) / SUM(revenue_kes), 1), 'INFO'
FROM mart.fact_sales_line
UNION ALL
SELECT 'sales lines sold below landed cost (of all lines)', COUNT(*), 'INFO'
FROM mart.fact_sales_line WHERE gross_margin_kes < 0
UNION ALL
SELECT 'purchase lines not yet received at 2026-10-31', COUNT(*), 'INFO'
FROM mart.fact_purchase_line WHERE is_open
UNION ALL
SELECT 'stock value at 2026-10-31 (KES)', ROUND(SUM(stock_value_kes)), 'INFO'
FROM mart.fact_stock_month WHERE month_end_key = 20261031
UNION ALL
SELECT 'months of cover at 2026-10-31, 10th percentile',
       ROUND((PERCENTILE_CONT(0.1) WITHIN GROUP (ORDER BY months_of_cover))::NUMERIC, 1), 'INFO'
FROM mart.fact_stock_month WHERE month_end_key = 20261031 AND months_of_cover IS NOT NULL
UNION ALL
SELECT 'months of cover at 2026-10-31, 90th percentile',
       ROUND((PERCENTILE_CONT(0.9) WITHIN GROUP (ORDER BY months_of_cover))::NUMERIC, 1), 'INFO'
FROM mart.fact_stock_month WHERE month_end_key = 20261031 AND months_of_cover IS NOT NULL;
