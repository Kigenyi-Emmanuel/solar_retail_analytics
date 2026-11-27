-- ============================================================
-- Stage 7c: Weekly stock and purchase simulation (clean data)
-- Run while connected to the "solar_retail_analytics" database,
-- after Stage 7b. Safe to run more than once.
--
-- Steps
--   1. Register: 2 rows rejected, 6 rows added.
--   2. Daily exchange rates (real rates, gaps filled by the last rate).
--   3. Monthly cost index per product (bounded random walk).
--   4. Per-product buying settings (order-up-to level, reorder point,
--      opening stock, initial orders for late products).
--   5. A week-by-week loop. Each Monday: receive goods that arrive, place
--      orders, then fill that week's sales from stock. Sales lines that
--      cannot be filled in full are lost.
-- Version 2: the reorder point now covers the lead time plus one review week,
-- and the order-up-to level adds six weeks of cover. The first version used
-- half of the order-up-to level as the reorder point, which lost about 33
-- percent of sales to stock-outs. Run 07c0_reset_simulation.sql first.
-- Weeks are numbered from Monday 2024-10-28. Week 0 holds only 1 to 3
-- November 2024; week 104 holds 26 to 31 October 2026.
-- ============================================================

-- ------------------------------------------------------------
-- 1. Register
-- ------------------------------------------------------------
UPDATE core.assumptions_register
SET status      = 'rejected',
    source_note = COALESCE(source_note, '') || ' | Not used: not generated, to keep the simulation simple'
WHERE ((area = 'returns' AND assumption = 'Warranty claim rate (share of sold lines)')
    OR (area = 'stock'   AND assumption = 'Write-offs and adjustments'))
  AND status <> 'rejected';

INSERT INTO core.assumptions_register
    (area, assumption, proposed_value, basis, source_note)
VALUES
('stock','Weekly stock simulation',
 'Orders are placed on Mondays; goods arrive on a Monday after the lead time rounded up to whole weeks; sales in a week are filled in date order until the stock held at the start of the week runs out; a line is filled in full or lost',
 'assumption','Generation rule'),
('purchasing','Order-up-to level and reorder point',
 'Reorder point s = weekly demand x (lead weeks + 1) x buying factor, at least 1 unit; order-up-to level S = weekly demand x (lead weeks + 1 + 6) x buying factor, at least s + 1; reorder when stock on hand plus on order is at or below s, ordering up to S',
 'assumption','Revised after version 1 lost about 33 percent of sales; the weekly demand estimate ignores seasonality and promotions, as a buyer would'),
('purchasing','Initial order for late products',
 'Placed so that stock arrives on the introduction date; size S',
 'assumption','Generation rule'),
('purchasing','Open purchase orders at the end of the window',
 'Orders whose goods have not arrived by 31 October 2026 are kept with an empty received date',
 'assumption','Generation rule'),
('returns','Returns only',
 'Returns go back into stock and are refunded; warranty claims are not generated',
 'assumption','Simplification'),
('stock','No write-offs or adjustments',
 'None are generated; the stock reasons for them stay unused',
 'assumption','Simplification')
ON CONFLICT (area, assumption) DO NOTHING;

-- Bring the rule text up to date where version 1 was already recorded (target: one row)
UPDATE core.assumptions_register
SET proposed_value = 'Reorder point s = weekly demand x (lead weeks + 1) x buying factor, at least 1 unit; order-up-to level S = weekly demand x (lead weeks + 1 + 6) x buying factor, at least s + 1; reorder when stock on hand plus on order is at or below s, ordering up to S',
    source_note    = 'Revised after version 1 lost about 33 percent of sales; the weekly demand estimate ignores seasonality and promotions, as a buyer would'
WHERE area = 'purchasing'
  AND assumption = 'Order-up-to level and reorder point';

-- ------------------------------------------------------------
-- 2. Daily exchange rates
--    A day with no published rate uses the most recent earlier rate;
--    days before the first published rate use the first published rate.
-- ------------------------------------------------------------
CREATE TABLE IF NOT EXISTS answer_key.fx_daily (
    d     DATE PRIMARY KEY,
    rate  NUMERIC(10,4) NOT NULL CHECK (rate > 0)
);

INSERT INTO answer_key.fx_daily (d, rate)
WITH fx_clean AS (
    SELECT DISTINCT to_date(rate_date_text, 'DD/MM/YYYY') AS fx_date,
                    rate_text::NUMERIC AS rate
    FROM raw.fx_rates
    WHERE source_batch = 'cbk_file_v1'
)
SELECT f.d,
       COALESCE(r.rate, (SELECT c.rate FROM fx_clean c ORDER BY c.fx_date LIMIT 1))
FROM answer_key.day_factors f
LEFT JOIN LATERAL (
    SELECT x.rate
    FROM fx_clean x
    WHERE x.fx_date <= f.d
    ORDER BY x.fx_date DESC
    LIMIT 1
) r ON TRUE
ON CONFLICT (d) DO NOTHING;

-- ------------------------------------------------------------
-- 3. Monthly cost index per product (starts at 1.00)
--    Each month moves by a random step within plus or minus 2 percent;
--    the cumulative index is kept between 0.85 and 1.15.
-- ------------------------------------------------------------
CREATE TABLE IF NOT EXISTS answer_key.cost_index (
    product_code  TEXT NOT NULL REFERENCES answer_key.products_truth (product_code),
    month_start   DATE NOT NULL,
    idx           NUMERIC(8,6) NOT NULL,
    PRIMARY KEY (product_code, month_start)
);

INSERT INTO answer_key.cost_index (product_code, month_start, idx)
SELECT x.product_code, x.month_start,
       LEAST(1.15, GREATEST(0.85,
             EXP(SUM(x.step) OVER (PARTITION BY x.product_code ORDER BY x.month_start))))
FROM (
    SELECT pp.product_code,
           m::DATE AS month_start,
           CASE WHEN m::DATE = DATE '2024-11-01' THEN 0
                ELSE (answer_key.pr('DRIFT-' || pp.product_code || '-' || to_char(m, 'YYYYMM')) - 0.5) * 0.04
           END AS step
    FROM answer_key.product_params pp
    CROSS JOIN generate_series(DATE '2024-11-01', DATE '2026-10-01', INTERVAL '1 month') AS m
) x
ON CONFLICT (product_code, month_start) DO NOTHING;

-- ------------------------------------------------------------
-- 4. Buying settings per product
-- ------------------------------------------------------------
CREATE TABLE IF NOT EXISTS answer_key.sim_products (
    product_code        TEXT PRIMARY KEY REFERENCES answer_key.products_truth (product_code),
    lead_weeks          INTEGER NOT NULL,
    weekly_units        NUMERIC(12,6) NOT NULL,
    order_up_to         INTEGER NOT NULL,
    reorder_point       INTEGER NOT NULL,
    opening_qty         INTEGER NOT NULL,
    intro_week          INTEGER NOT NULL,
    first_review_week   INTEGER NOT NULL,
    initial_order_week  INTEGER
);

INSERT INTO answer_key.sim_products
    (product_code, lead_weeks, weekly_units, order_up_to, reorder_point,
     opening_qty, intro_week, first_review_week, initial_order_week)
WITH a AS (
    SELECT pp.product_code, pp.buy_factor, t.intro_batch,
           CEIL(pp.lead_time_days / 7.0)::INT AS lead_weeks,
           ROUND(pp.base_daily_lines * ((pp.qty_min + pp.qty_max) / 2.0) * 7, 6) AS weekly_units,
           ((t.introduced_date - DATE '2024-10-28') / 7) AS intro_week
    FROM answer_key.product_params pp
    JOIN answer_key.products_truth t ON t.product_code = pp.product_code
),
r AS (
    SELECT a.*,
           GREATEST(1, CEIL(a.weekly_units * (a.lead_weeks + 1) * a.buy_factor))::INT AS reorder_point
    FROM a
),
b AS (
    SELECT r.*,
           GREATEST(r.reorder_point + 1,
                    CEIL(r.weekly_units * (r.lead_weeks + 1 + 6) * r.buy_factor))::INT AS order_up_to
    FROM r
)
SELECT b.product_code,
       b.lead_weeks,
       b.weekly_units,
       b.order_up_to,
       b.reorder_point,
       CASE WHEN b.intro_batch = 0
            THEN GREATEST(1, CEIL(b.weekly_units * 60 / 7.0))::INT
            ELSE 0 END,
       b.intro_week,
       GREATEST(b.intro_week, 1),
       CASE WHEN b.intro_batch > 0 THEN b.intro_week - b.lead_weeks END
FROM b
ON CONFLICT (product_code) DO NOTHING;

-- ------------------------------------------------------------
-- 5. Simulation tables
-- ------------------------------------------------------------
ALTER TABLE answer_key.demand_lines ADD COLUMN IF NOT EXISTS week_no INTEGER;

UPDATE answer_key.demand_lines
SET week_no = ((order_date - DATE '2024-10-28') / 7)
WHERE week_no IS NULL;

CREATE INDEX IF NOT EXISTS ix_demand_lines_week
    ON answer_key.demand_lines (week_no, product_code);

CREATE TABLE IF NOT EXISTS answer_key.purchases_truth (
    po_line_id            BIGSERIAL PRIMARY KEY,
    product_code          TEXT NOT NULL REFERENCES answer_key.products_truth (product_code),
    supplier_code         TEXT NOT NULL REFERENCES answer_key.suppliers_truth (supplier_code),
    order_week            INTEGER NOT NULL,
    arrival_week          INTEGER NOT NULL,
    order_date            DATE NOT NULL,
    arrival_date          DATE NOT NULL,
    qty                   INTEGER NOT NULL CHECK (qty > 0),
    kind                  TEXT NOT NULL CHECK (kind IN ('INITIAL', 'REORDER')),
    currency_code         TEXT NOT NULL REFERENCES core.currencies (currency_code),
    unit_cost_native      NUMERIC(14,4) NOT NULL CHECK (unit_cost_native > 0),
    fx_rate               NUMERIC(10,4) NOT NULL,
    freight_pct           NUMERIC(5,2) NOT NULL,
    duty_pct              NUMERIC(5,2) NOT NULL,
    unit_landed_cost_kes  NUMERIC(12,2) NOT NULL CHECK (unit_landed_cost_kes > 0)
);

CREATE INDEX IF NOT EXISTS ix_purchases_arrival ON answer_key.purchases_truth (arrival_week);
CREATE INDEX IF NOT EXISTS ix_purchases_product ON answer_key.purchases_truth (product_code);

CREATE TABLE IF NOT EXISTS answer_key.sim_state (
    product_code  TEXT PRIMARY KEY REFERENCES answer_key.products_truth (product_code),
    on_hand       INTEGER NOT NULL CHECK (on_hand >= 0)
);

CREATE TABLE IF NOT EXISTS answer_key.line_fulfilment (
    line_id    BIGINT PRIMARY KEY REFERENCES answer_key.demand_lines (line_id),
    fulfilled  BOOLEAN NOT NULL
);

-- ------------------------------------------------------------
-- 6. The weekly loop (runs once, all or nothing)
-- ------------------------------------------------------------
DO $$
DECLARE
    wk INTEGER;
BEGIN
    IF EXISTS (SELECT 1 FROM answer_key.line_fulfilment) THEN
        RETURN;
    END IF;

    INSERT INTO answer_key.sim_state (product_code, on_hand)
    SELECT product_code, opening_qty FROM answer_key.sim_products
    ON CONFLICT (product_code) DO UPDATE SET on_hand = EXCLUDED.on_hand;

    FOR wk IN 0..104 LOOP

        IF wk >= 1 THEN
            -- Goods arriving on this Monday
            UPDATE answer_key.sim_state st
            SET on_hand = st.on_hand + a.q
            FROM (SELECT product_code, SUM(qty)::INT AS q
                  FROM answer_key.purchases_truth
                  WHERE arrival_week = wk
                  GROUP BY product_code) a
            WHERE st.product_code = a.product_code;

            -- Orders placed on this Monday: initial orders and reorders
            INSERT INTO answer_key.purchases_truth
                (product_code, supplier_code, order_week, arrival_week, order_date, arrival_date,
                 qty, kind, currency_code, unit_cost_native, fx_rate, freight_pct, duty_pct,
                 unit_landed_cost_kes)
            WITH cand AS (
                SELECT sp.product_code, sp.lead_weeks,
                       sp.order_up_to AS qty, 'INITIAL'::TEXT AS kind
                FROM answer_key.sim_products sp
                WHERE sp.initial_order_week = wk
                UNION ALL
                SELECT sp.product_code, sp.lead_weeks,
                       sp.order_up_to - (st.on_hand + it.in_transit)::INT, 'REORDER'::TEXT
                FROM answer_key.sim_products sp
                JOIN answer_key.sim_state st ON st.product_code = sp.product_code
                CROSS JOIN LATERAL (
                    SELECT COALESCE(SUM(p.qty), 0) AS in_transit
                    FROM answer_key.purchases_truth p
                    WHERE p.product_code = sp.product_code
                      AND p.arrival_week > wk
                ) it
                WHERE sp.first_review_week <= wk
                  AND st.on_hand + it.in_transit <= sp.reorder_point
            ),
            dated AS (
                SELECT c.*, (DATE '2024-10-28' + 7 * wk) AS order_date
                FROM cand c
            ),
            priced AS (
                SELECT d.product_code, d.lead_weeks, d.qty, d.kind, d.order_date,
                       t.supplier_code, pp.is_import, pp.freight_pct, pp.duty_pct,
                       CASE WHEN pp.is_import
                            THEN ROUND(pp.base_unit_cost_usd * ci.idx, 4)
                            ELSE ROUND(pp.base_landed_cost_kes * ci.idx, 2)
                       END AS native_cost,
                       CASE WHEN pp.is_import THEN fx.rate ELSE 1 END AS fx_rate
                FROM dated d
                JOIN answer_key.products_truth t ON t.product_code = d.product_code
                JOIN answer_key.product_params pp ON pp.product_code = d.product_code
                JOIN answer_key.cost_index ci
                  ON ci.product_code = d.product_code
                 AND ci.month_start = date_trunc('month', d.order_date)::DATE
                JOIN answer_key.fx_daily fx ON fx.d = d.order_date
            )
            SELECT p.product_code, p.supplier_code, wk, wk + p.lead_weeks,
                   p.order_date, p.order_date + 7 * p.lead_weeks,
                   p.qty, p.kind,
                   CASE WHEN p.is_import THEN 'USD' ELSE 'KES' END,
                   p.native_cost, p.fx_rate, p.freight_pct, p.duty_pct,
                   ROUND(CASE WHEN p.is_import
                              THEN p.native_cost * p.fx_rate * (1 + (p.freight_pct + p.duty_pct) / 100)
                              ELSE p.native_cost END, 2)
            FROM priced p;
        END IF;

        -- Sales of this week: a line is filled in full while the running
        -- total stays within the stock held at the start of the week
        INSERT INTO answer_key.line_fulfilment (line_id, fulfilled)
        SELECT l.line_id, (l.cum_qty <= st.on_hand)
        FROM (
            SELECT dl.line_id, dl.product_code,
                   SUM(dl.qty) OVER (PARTITION BY dl.product_code
                                     ORDER BY dl.order_date, dl.line_id) AS cum_qty
            FROM answer_key.demand_lines dl
            WHERE dl.week_no = wk
        ) l
        JOIN answer_key.sim_state st ON st.product_code = l.product_code;

        UPDATE answer_key.sim_state st
        SET on_hand = st.on_hand - f.q
        FROM (
            SELECT dl.product_code, SUM(dl.qty)::INT AS q
            FROM answer_key.demand_lines dl
            JOIN answer_key.line_fulfilment lf ON lf.line_id = dl.line_id AND lf.fulfilled
            WHERE dl.week_no = wk
            GROUP BY dl.product_code
        ) f
        WHERE st.product_code = f.product_code;

    END LOOP;
END $$;

-- ------------------------------------------------------------
-- 7. Stage 7c checks (expected: 17 rows, all PASS)
-- ------------------------------------------------------------
SELECT 'total register rows (128 after this stage; more if later stages already ran)' AS check_name,
       COUNT(*)::NUMERIC AS result,
       CASE WHEN COUNT(*) >= 128 THEN 'PASS' ELSE 'FAIL' END AS status
FROM core.assumptions_register
UNION ALL
SELECT 'rejected register rows', COUNT(*),
       CASE WHEN COUNT(*) = 8 THEN 'PASS' ELSE 'FAIL' END
FROM core.assumptions_register WHERE status = 'rejected'
UNION ALL
SELECT 'products with buying settings', COUNT(*),
       CASE WHEN COUNT(*) = 190 THEN 'PASS' ELSE 'FAIL' END
FROM answer_key.sim_products
UNION ALL
SELECT 'daily exchange rates', COUNT(*),
       CASE WHEN COUNT(*) = 730 THEN 'PASS' ELSE 'FAIL' END
FROM answer_key.fx_daily
UNION ALL
SELECT 'daily rates outside the file range', COUNT(*),
       CASE WHEN COUNT(*) = 0 THEN 'PASS' ELSE 'FAIL' END
FROM answer_key.fx_daily WHERE rate < 128.9334 OR rate > 130.06
UNION ALL
SELECT 'cost index rows (190 products x 24 months)', COUNT(*),
       CASE WHEN COUNT(*) = 4560 THEN 'PASS' ELSE 'FAIL' END
FROM answer_key.cost_index
UNION ALL
SELECT 'cost index outside 0.85 to 1.15', COUNT(*),
       CASE WHEN COUNT(*) = 0 THEN 'PASS' ELSE 'FAIL' END
FROM answer_key.cost_index WHERE idx < 0.85 OR idx > 1.15
UNION ALL
SELECT 'demand lines with no fulfilment result', COUNT(*),
       CASE WHEN COUNT(*) = 0 THEN 'PASS' ELSE 'FAIL' END
FROM answer_key.demand_lines dl
WHERE NOT EXISTS (SELECT 1 FROM answer_key.line_fulfilment lf WHERE lf.line_id = dl.line_id)
UNION ALL
SELECT 'purchase lines (expected 1500 to 12000)', COUNT(*),
       CASE WHEN COUNT(*) BETWEEN 1500 AND 12000 THEN 'PASS' ELSE 'FAIL' END
FROM answer_key.purchases_truth
UNION ALL
SELECT 'initial orders (one per late product)', COUNT(*),
       CASE WHEN COUNT(*) = 48 THEN 'PASS' ELSE 'FAIL' END
FROM answer_key.purchases_truth WHERE kind = 'INITIAL'
UNION ALL
SELECT 'late products ordered before week 1', COUNT(*),
       CASE WHEN COUNT(*) = 0 THEN 'PASS' ELSE 'FAIL' END
FROM answer_key.sim_products WHERE initial_order_week IS NOT NULL AND initial_order_week < 1
UNION ALL
SELECT 'orders or arrivals not on a Monday', COUNT(*),
       CASE WHEN COUNT(*) = 0 THEN 'PASS' ELSE 'FAIL' END
FROM answer_key.purchases_truth
WHERE EXTRACT(ISODOW FROM order_date) <> 1 OR EXTRACT(ISODOW FROM arrival_date) <> 1
UNION ALL
SELECT 'arrival week minus order week differs from lead weeks', COUNT(*),
       CASE WHEN COUNT(*) = 0 THEN 'PASS' ELSE 'FAIL' END
FROM answer_key.purchases_truth p
JOIN answer_key.sim_products sp ON sp.product_code = p.product_code
WHERE p.arrival_week - p.order_week <> sp.lead_weeks
UNION ALL
SELECT 'landed cost outside 0.83 to 1.17 of the starting cost', COUNT(*),
       CASE WHEN COUNT(*) = 0 THEN 'PASS' ELSE 'FAIL' END
FROM answer_key.purchases_truth p
JOIN answer_key.product_params pp ON pp.product_code = p.product_code
WHERE p.unit_landed_cost_kes / pp.base_landed_cost_kes NOT BETWEEN 0.83 AND 1.17
UNION ALL
SELECT 'stock balance below zero (events in date order)', COUNT(*),
       CASE WHEN COUNT(*) = 0 THEN 'PASS' ELSE 'FAIL' END
FROM (
    SELECT e.product_code,
           SUM(e.q) OVER (PARTITION BY e.product_code ORDER BY e.d, e.ord, e.id) AS bal
    FROM (
        SELECT product_code, DATE '2024-11-01' AS d, 0 AS ord, 0::BIGINT AS id, opening_qty AS q
        FROM answer_key.sim_products WHERE opening_qty > 0
        UNION ALL
        SELECT product_code, arrival_date, 1, po_line_id, qty
        FROM answer_key.purchases_truth WHERE arrival_date <= DATE '2026-10-31'
        UNION ALL
        SELECT dl.product_code, dl.order_date, 2, dl.line_id, -dl.qty
        FROM answer_key.demand_lines dl
        JOIN answer_key.line_fulfilment lf ON lf.line_id = dl.line_id AND lf.fulfilled
    ) e
) z
WHERE z.bal < 0
UNION ALL
SELECT 'closing stock differs from the ledger', COUNT(*),
       CASE WHEN COUNT(*) = 0 THEN 'PASS' ELSE 'FAIL' END
FROM answer_key.sim_state st
WHERE st.on_hand <>
      (SELECT sp.opening_qty FROM answer_key.sim_products sp WHERE sp.product_code = st.product_code)
    + COALESCE((SELECT SUM(p.qty) FROM answer_key.purchases_truth p
                WHERE p.product_code = st.product_code
                  AND p.arrival_date <= DATE '2026-10-31'), 0)
    - COALESCE((SELECT SUM(dl.qty) FROM answer_key.demand_lines dl
                JOIN answer_key.line_fulfilment lf ON lf.line_id = dl.line_id AND lf.fulfilled
                WHERE dl.product_code = st.product_code), 0)
UNION ALL
SELECT 'lost lines as percent of demand lines (4 to 15; about 7.7 expected)',
       ROUND(100.0 * SUM(CASE WHEN NOT lf.fulfilled THEN 1 ELSE 0 END) / COUNT(*), 1),
       CASE WHEN 100.0 * SUM(CASE WHEN NOT lf.fulfilled THEN 1 ELSE 0 END) / COUNT(*)
                 BETWEEN 4 AND 15 THEN 'PASS' ELSE 'FAIL' END
FROM answer_key.line_fulfilment lf;
