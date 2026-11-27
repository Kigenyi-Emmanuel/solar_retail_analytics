-- ============================================================
-- Stage 7e: Load the seven remaining raw tables (clean data)
-- Run while connected to the "solar_retail_analytics" database,
-- after Stage 7d. Safe to run more than once: each table is loaded
-- only while it is empty.
--
-- Tables loaded: opening_stock, purchase_orders, purchase_order_lines,
-- sales_orders, sales_order_lines, returns, stock_movements.
-- Every value is stored as text, as in the rest of the raw layer. Dates are
-- written as yyyy-mm-dd. No errors are planted in these tables.
-- Open purchase orders (goods not yet received on 2026-10-31) have an empty
-- received date.
-- ============================================================

-- ------------------------------------------------------------
-- 1. Purchase order headers (one per supplier, order date and arrival date)
-- ------------------------------------------------------------
CREATE TABLE IF NOT EXISTS answer_key.po_headers (
    po_no          INTEGER PRIMARY KEY,
    po_number      TEXT NOT NULL UNIQUE,
    supplier_code  TEXT NOT NULL REFERENCES answer_key.suppliers_truth (supplier_code),
    order_date     DATE NOT NULL,
    arrival_date   DATE NOT NULL,
    currency_code  TEXT NOT NULL REFERENCES core.currencies (currency_code),
    fx_rate        NUMERIC(10,4) NOT NULL,
    UNIQUE (supplier_code, order_date, arrival_date)
);

INSERT INTO answer_key.po_headers
    (po_no, po_number, supplier_code, order_date, arrival_date, currency_code, fx_rate)
WITH g AS (
    SELECT supplier_code, order_date, arrival_date,
           MAX(currency_code) AS currency_code,
           MAX(fx_rate) AS fx_rate
    FROM answer_key.purchases_truth
    GROUP BY supplier_code, order_date, arrival_date
),
n AS (
    SELECT g.*,
           ROW_NUMBER() OVER (ORDER BY g.order_date, g.supplier_code, g.arrival_date)::INT AS po_no
    FROM g
)
SELECT n.po_no, 'PO-' || LPAD(n.po_no::TEXT, 6, '0'),
       n.supplier_code, n.order_date, n.arrival_date, n.currency_code, n.fx_rate
FROM n
ON CONFLICT (po_no) DO NOTHING;

-- ------------------------------------------------------------
-- 2. Opening stock (products on sale at the start of the window)
-- ------------------------------------------------------------
INSERT INTO raw.opening_stock (product_code, as_of_date_text, quantity_text, unit_cost_kes_text)
SELECT sp.product_code, '2024-11-01', sp.opening_qty::TEXT, pp.base_landed_cost_kes::TEXT
FROM answer_key.sim_products sp
JOIN answer_key.product_params pp ON pp.product_code = sp.product_code
WHERE sp.opening_qty > 0
  AND NOT EXISTS (SELECT 1 FROM raw.opening_stock)
ORDER BY sp.product_code;

-- ------------------------------------------------------------
-- 3. Purchase orders and their lines
-- ------------------------------------------------------------
INSERT INTO raw.purchase_orders
    (po_number, supplier_code, order_date_text, received_date_text, currency_label, fx_rate_text)
SELECT h.po_number, h.supplier_code, h.order_date::TEXT,
       CASE WHEN h.arrival_date <= DATE '2026-10-31' THEN h.arrival_date::TEXT END,
       h.currency_code, h.fx_rate::TEXT
FROM answer_key.po_headers h
WHERE NOT EXISTS (SELECT 1 FROM raw.purchase_orders)
ORDER BY h.po_no;

INSERT INTO raw.purchase_order_lines
    (po_number, line_no_text, product_code, quantity_text, unit_cost_text,
     freight_text, duty_clearing_text)
SELECT h.po_number,
       ROW_NUMBER() OVER (PARTITION BY h.po_no ORDER BY p.product_code)::TEXT,
       p.product_code, p.qty::TEXT, p.unit_cost_native::TEXT,
       p.freight_pct::TEXT, p.duty_pct::TEXT
FROM answer_key.purchases_truth p
JOIN answer_key.po_headers h
  ON h.supplier_code = p.supplier_code
 AND h.order_date = p.order_date
 AND h.arrival_date = p.arrival_date
WHERE NOT EXISTS (SELECT 1 FROM raw.purchase_order_lines)
ORDER BY h.po_no, p.product_code;

-- ------------------------------------------------------------
-- 4. Sales orders and their lines
-- ------------------------------------------------------------
INSERT INTO raw.sales_orders
    (order_number, order_datetime_text, channel_label, customer_code, payment_method_label)
SELECT 'SO-' || LPAD(so.so_no::TEXT, 6, '0'),
       to_char(so.order_ts, 'YYYY-MM-DD HH24:MI:SS'),
       ch.channel_name,
       so.customer_code,
       pm.payment_method_name
FROM answer_key.sales_orders_truth so
JOIN core.channels ch ON ch.channel_code = so.channel_code
JOIN core.payment_methods pm ON pm.payment_method_code = so.payment_method_code
WHERE NOT EXISTS (SELECT 1 FROM raw.sales_orders)
ORDER BY so.so_no;

INSERT INTO raw.sales_order_lines
    (order_number, line_no_text, product_code, quantity_text, list_price_text,
     discount_pct_text, net_unit_price_text, promo_code)
SELECT 'SO-' || LPAD(sl.so_no::TEXT, 6, '0'),
       sl.line_no::TEXT, sl.product_code, sl.qty::TEXT, sl.list_price_kes::TEXT,
       sl.discount_pct::TEXT, sl.net_unit_price_kes::TEXT, sl.promo_code
FROM answer_key.sales_lines_truth sl
WHERE NOT EXISTS (SELECT 1 FROM raw.sales_order_lines)
ORDER BY sl.so_no, sl.line_no;

-- ------------------------------------------------------------
-- 5. Returns
-- ------------------------------------------------------------
INSERT INTO raw.returns
    (return_number, order_number, line_no_text, return_date_text, quantity_text,
     claim_type_label, refund_amount_text)
SELECT 'RT-' || LPAD(rt.rt_no::TEXT, 6, '0'),
       'SO-' || LPAD(rt.so_no::TEXT, 6, '0'),
       rt.line_no::TEXT, rt.return_date::TEXT, rt.qty::TEXT, 'Return', rt.refund_kes::TEXT
FROM answer_key.returns_truth rt
WHERE NOT EXISTS (SELECT 1 FROM raw.returns)
ORDER BY rt.rt_no;

-- ------------------------------------------------------------
-- 6. Stock movements: receipts, returns and sales, numbered in date order
--    (receipts first, then returns, then sales on the same day).
--    Quantities are signed: receipts and returns positive, sales negative.
--    Opening stock is held in raw.opening_stock, not as a movement.
-- ------------------------------------------------------------
INSERT INTO raw.stock_movements
    (movement_number, movement_date_text, product_code, reason_label, quantity_text, reference_text)
SELECT 'SM-' || LPAD(ROW_NUMBER() OVER (ORDER BY m.d, m.ord, m.ref, m.product_code)::TEXT, 6, '0'),
       m.d::TEXT, m.product_code, r.reason_name, m.q::TEXT, m.ref
FROM (
    SELECT h.arrival_date AS d, 1 AS ord, h.po_number AS ref, p.product_code,
           'RECEIVED'::TEXT AS rc, p.qty AS q
    FROM answer_key.purchases_truth p
    JOIN answer_key.po_headers h
      ON h.supplier_code = p.supplier_code
     AND h.order_date = p.order_date
     AND h.arrival_date = p.arrival_date
    WHERE p.arrival_date <= DATE '2026-10-31'
    UNION ALL
    SELECT rt.return_date, 2, 'RT-' || LPAD(rt.rt_no::TEXT, 6, '0'), rt.product_code,
           'RETURNED', rt.qty
    FROM answer_key.returns_truth rt
    UNION ALL
    SELECT sl.order_date, 3, 'SO-' || LPAD(sl.so_no::TEXT, 6, '0'), sl.product_code,
           'SOLD', -sl.qty
    FROM answer_key.sales_lines_truth sl
) m
JOIN core.stock_movement_reasons r ON r.reason_code = m.rc
WHERE NOT EXISTS (SELECT 1 FROM raw.stock_movements);

-- ------------------------------------------------------------
-- 7. Stage 7e checks (expected: 15 rows, all PASS)
-- ------------------------------------------------------------
SELECT 'opening stock rows (products on sale at the start)' AS check_name,
       COUNT(*)::NUMERIC AS result,
       CASE WHEN COUNT(*) = 142 THEN 'PASS' ELSE 'FAIL' END AS status
FROM raw.opening_stock
UNION ALL
SELECT 'raw purchase orders differ from headers', ABS(
           (SELECT COUNT(*) FROM raw.purchase_orders)
         - (SELECT COUNT(*) FROM answer_key.po_headers)),
       CASE WHEN (SELECT COUNT(*) FROM raw.purchase_orders)
               = (SELECT COUNT(*) FROM answer_key.po_headers) THEN 'PASS' ELSE 'FAIL' END
UNION ALL
SELECT 'raw purchase order lines differ from purchases', ABS(
           (SELECT COUNT(*) FROM raw.purchase_order_lines)
         - (SELECT COUNT(*) FROM answer_key.purchases_truth)),
       CASE WHEN (SELECT COUNT(*) FROM raw.purchase_order_lines)
               = (SELECT COUNT(*) FROM answer_key.purchases_truth) THEN 'PASS' ELSE 'FAIL' END
UNION ALL
SELECT 'raw sales orders differ from truth', ABS(
           (SELECT COUNT(*) FROM raw.sales_orders)
         - (SELECT COUNT(*) FROM answer_key.sales_orders_truth)),
       CASE WHEN (SELECT COUNT(*) FROM raw.sales_orders)
               = (SELECT COUNT(*) FROM answer_key.sales_orders_truth) THEN 'PASS' ELSE 'FAIL' END
UNION ALL
SELECT 'raw sales lines differ from truth', ABS(
           (SELECT COUNT(*) FROM raw.sales_order_lines)
         - (SELECT COUNT(*) FROM answer_key.sales_lines_truth)),
       CASE WHEN (SELECT COUNT(*) FROM raw.sales_order_lines)
               = (SELECT COUNT(*) FROM answer_key.sales_lines_truth) THEN 'PASS' ELSE 'FAIL' END
UNION ALL
SELECT 'raw returns differ from truth', ABS(
           (SELECT COUNT(*) FROM raw.returns)
         - (SELECT COUNT(*) FROM answer_key.returns_truth)),
       CASE WHEN (SELECT COUNT(*) FROM raw.returns)
               = (SELECT COUNT(*) FROM answer_key.returns_truth) THEN 'PASS' ELSE 'FAIL' END
UNION ALL
SELECT 'raw stock movements differ from receipts + sales + returns', ABS(
           (SELECT COUNT(*) FROM raw.stock_movements)
         - ((SELECT COUNT(*) FROM answer_key.purchases_truth WHERE arrival_date <= DATE '2026-10-31')
            + (SELECT COUNT(*) FROM answer_key.sales_lines_truth)
            + (SELECT COUNT(*) FROM answer_key.returns_truth))),
       CASE WHEN (SELECT COUNT(*) FROM raw.stock_movements)
               = (SELECT COUNT(*) FROM answer_key.purchases_truth WHERE arrival_date <= DATE '2026-10-31')
               + (SELECT COUNT(*) FROM answer_key.sales_lines_truth)
               + (SELECT COUNT(*) FROM answer_key.returns_truth)
            THEN 'PASS' ELSE 'FAIL' END
UNION ALL
SELECT 'sales revenue difference between raw and truth (KES)',
       ROUND(ABS((SELECT SUM(quantity_text::NUMERIC * net_unit_price_text::NUMERIC)
                  FROM raw.sales_order_lines)
               - (SELECT SUM(qty * net_unit_price_kes) FROM answer_key.sales_lines_truth)), 2),
       CASE WHEN ABS((SELECT SUM(quantity_text::NUMERIC * net_unit_price_text::NUMERIC)
                      FROM raw.sales_order_lines)
                   - (SELECT SUM(qty * net_unit_price_kes) FROM answer_key.sales_lines_truth)) < 0.005
            THEN 'PASS' ELSE 'FAIL' END
UNION ALL
SELECT 'raw sales orders with no lines', COUNT(*),
       CASE WHEN COUNT(*) = 0 THEN 'PASS' ELSE 'FAIL' END
FROM raw.sales_orders so
WHERE NOT EXISTS (SELECT 1 FROM raw.sales_order_lines l WHERE l.order_number = so.order_number)
UNION ALL
SELECT 'sales lines with a product missing from raw.products', COUNT(*),
       CASE WHEN COUNT(*) = 0 THEN 'PASS' ELSE 'FAIL' END
FROM raw.sales_order_lines l
WHERE NOT EXISTS (SELECT 1 FROM raw.products p WHERE p.product_code = l.product_code)
UNION ALL
SELECT 'sales orders with a customer missing from raw.customers', COUNT(*),
       CASE WHEN COUNT(*) = 0 THEN 'PASS' ELSE 'FAIL' END
FROM raw.sales_orders so
WHERE NOT EXISTS (SELECT 1 FROM raw.customers c WHERE c.customer_code = so.customer_code)
UNION ALL
SELECT 'purchase references missing (supplier or product)',
       (SELECT COUNT(*) FROM raw.purchase_orders po
        WHERE NOT EXISTS (SELECT 1 FROM raw.suppliers s WHERE s.supplier_code = po.supplier_code))
     + (SELECT COUNT(*) FROM raw.purchase_order_lines l
        WHERE NOT EXISTS (SELECT 1 FROM raw.products p WHERE p.product_code = l.product_code)),
       CASE WHEN (SELECT COUNT(*) FROM raw.purchase_orders po
                  WHERE NOT EXISTS (SELECT 1 FROM raw.suppliers s WHERE s.supplier_code = po.supplier_code))
               + (SELECT COUNT(*) FROM raw.purchase_order_lines l
                  WHERE NOT EXISTS (SELECT 1 FROM raw.products p WHERE p.product_code = l.product_code)) = 0
            THEN 'PASS' ELSE 'FAIL' END
UNION ALL
SELECT 'products where opening + movements differ from closing stock', COUNT(*),
       CASE WHEN COUNT(*) = 0 THEN 'PASS' ELSE 'FAIL' END
FROM answer_key.sim_state st
WHERE COALESCE((SELECT SUM(os.quantity_text::INT) FROM raw.opening_stock os
                WHERE os.product_code = st.product_code), 0)
    + COALESCE((SELECT SUM(m.quantity_text::INT) FROM raw.stock_movements m
                WHERE m.product_code = st.product_code), 0)
   <> st.on_hand
    + COALESCE((SELECT SUM(r.qty) FROM answer_key.returns_truth r
                WHERE r.product_code = st.product_code), 0)
UNION ALL
SELECT 'stock balance below zero when movements are replayed in order', COUNT(*),
       CASE WHEN COUNT(*) = 0 THEN 'PASS' ELSE 'FAIL' END
FROM (
    SELECT e.product_code,
           SUM(e.q) OVER (PARTITION BY e.product_code ORDER BY e.ord, e.mnum) AS bal
    FROM (
        SELECT product_code, 0 AS ord, ''::TEXT AS mnum, quantity_text::INT AS q
        FROM raw.opening_stock
        UNION ALL
        SELECT product_code, 1, movement_number, quantity_text::INT
        FROM raw.stock_movements
    ) e
) z
WHERE z.bal < 0
UNION ALL
SELECT 'dates or timestamps not in the standard form',
       (SELECT COUNT(*) FROM raw.sales_orders
        WHERE order_datetime_text !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2} [0-9]{2}:[0-9]{2}:[0-9]{2}$')
     + (SELECT COUNT(*) FROM raw.returns
        WHERE return_date_text !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$')
     + (SELECT COUNT(*) FROM raw.stock_movements
        WHERE movement_date_text !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$')
     + (SELECT COUNT(*) FROM raw.purchase_orders
        WHERE order_date_text !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$'
           OR (received_date_text IS NOT NULL
               AND received_date_text !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$'))
     + (SELECT COUNT(*) FROM raw.opening_stock
        WHERE as_of_date_text !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$'),
       CASE WHEN (SELECT COUNT(*) FROM raw.sales_orders
                  WHERE order_datetime_text !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2} [0-9]{2}:[0-9]{2}:[0-9]{2}$')
               + (SELECT COUNT(*) FROM raw.returns
                  WHERE return_date_text !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$')
               + (SELECT COUNT(*) FROM raw.stock_movements
                  WHERE movement_date_text !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$')
               + (SELECT COUNT(*) FROM raw.purchase_orders
                  WHERE order_date_text !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$'
                     OR (received_date_text IS NOT NULL
                         AND received_date_text !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$'))
               + (SELECT COUNT(*) FROM raw.opening_stock
                  WHERE as_of_date_text !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$') = 0
            THEN 'PASS' ELSE 'FAIL' END;
