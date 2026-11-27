-- ============================================================
-- Stage 7a: Product parameters for demand, margin, cost and buying
-- Run while connected to the "solar_retail_analytics" database,
-- after Stages 6a to 6d. Safe to run more than once.
--
-- 1. Corrects one register row: the share of sales lines sold under a
--    promotion is an outcome of the promotion schedule, not a fixed
--    target. A 12 percent target cannot be reached with the schedule.
-- 2. Adds 19 proposed register rows for the transaction rules.
-- 3. Fills margin ranges for the four categories that had none.
-- 4. Builds answer_key.product_params, one row per product.
-- ============================================================

-- ------------------------------------------------------------
-- 1. Correct the promotion share row (target: one row)
-- ------------------------------------------------------------
UPDATE core.assumptions_register
SET proposed_value = 'Outcome of the promotion schedule and uplift; no fixed target',
    source_note    = 'Corrected: the earlier 12 percent target cannot be reached because promotions cover only a small part of the window'
WHERE area = 'promotions'
  AND assumption = 'Share of sales lines sold under a promotion';

-- ------------------------------------------------------------
-- 2. Register rows (proposed)
-- ------------------------------------------------------------
INSERT INTO core.assumptions_register
    (area, assumption, proposed_value, basis, source_note)
VALUES
('demand','Demand model',
 'Sales lines per product per day = base demand x day-of-week factor x monthly factor x promotion uplift, turned into whole lines by stochastic rounding; a product sells only after its introduction date',
 'assumption','Generation rule'),
('demand','Day-of-week factors',
 'Monday to Friday 1.00, Saturday 0.35, Sunday 0.15',
 'assumption','Not verified'),
('demand','Promotion volume uplift',
 '1.5 times base demand for the promoted category during the promotion',
 'assumption','Not verified'),
('demand','Category share of sales lines (percent)',
 'panels 12, batteries 8, inverters 18, accessories 38, lights 4, mounting parts 6, cables 3, heaters 4, controllers 7',
 'assumption','Not verified; real mix unknown'),
('demand','Within-category weights',
 'The item at rank r in its category has weight 1 divided by r to the power 0.9; ranks are assigned by a fixed hash',
 'assumption','Long-tail shape; findings that follow from it are method demonstrations'),
('volume','Sales lines target',
 'About 17600 lines (8000 orders x 2.2 lines), set before stock-outs remove some',
 'assumption','Matches the orders and lines-per-order rows'),
('volume','Order basket rule',
 'Lines on the same day are grouped at random into orders averaging 2.2 lines',
 'assumption','Generation rule'),
('volume','Line quantity by category (units)',
 'panels 1-10, batteries 1-4, inverters 1-2, accessories 1-6, lights 1-10, mounting parts 4-40, cables 1-3, heaters 1-2, controllers 1-3',
 'assumption','Not verified'),
('channels','Channel rule',
 'Shop orders on weekdays only; weekend orders are online; about 23 percent of weekday orders are online, giving about 30 percent online overall',
 'assumption','Consistent with the shop hours and the channel mix rows'),
('customers','Customer choice',
 'Each order picks uniformly among the customers who already exist on that date',
 'assumption','Simplification'),
('margin','Margin ranges for categories without one',
 'mounting parts 25-40, cables 15-25, heaters 20-30, controllers 18-28 (percent of list price)',
 'assumption','Not verified'),
('margin','Product margin',
 'Each product draws one margin at random inside its category range and keeps it',
 'assumption','Generation rule'),
('margin','List prices stay constant over the window',
 'no repricing; cost changes therefore move margin',
 'assumption','Simplification; real businesses reprice'),
('purchasing','Cost drift',
 'Each month an import cost changes by a random amount within plus or minus 2 percent; the cumulative index is kept between 0.85 and 1.15',
 'assumption','Direction accepted by the project owner because exchange rates barely moved; size is assumed'),
('purchasing','Reorder policy',
 'Weekly review of each product; order up to demand over (lead time + 7 days) times a per-item buying factor between 0.6 and 2.2',
 'assumption','The buying factor creates both overstock and stock-outs by design; findings are method demonstrations'),
('purchasing','Purchase orders',
 'One purchase order per supplier per review week, holding all items due for reorder',
 'assumption','Generation rule'),
('purchasing','Landed cost for import lines',
 'US dollar invoice cost x exchange rate on the order date x (1 + freight share + duty and clearing share)',
 'assumption','Freight 4 to 8 percent and duty and clearing 8 to 20 percent are drawn per product'),
('stock','Stock-out handling',
 'Sales lines that cannot be filled are removed and logged as lost sales in the answer key',
 'assumption','Generation rule'),
('returns','Return timing',
 'Returns and warranty claims occur 3 to 30 days after the sale, for 1 up to the sold quantity',
 'assumption','Not verified')
ON CONFLICT (area, assumption) DO NOTHING;

-- ------------------------------------------------------------
-- 3. Margin ranges for the four categories that had none
-- ------------------------------------------------------------
UPDATE core.product_categories pc
SET margin_low_pct  = v.lo,
    margin_high_pct = v.hi
FROM (VALUES ('MOUNT', 25, 40), ('CABLE', 15, 25),
             ('HEATER', 20, 30), ('CONTROLLER', 18, 28)) AS v(code, lo, hi)
WHERE pc.category_code = v.code
  AND pc.margin_low_pct IS NULL;

-- ------------------------------------------------------------
-- 4. Product parameters
-- ------------------------------------------------------------
CREATE TABLE IF NOT EXISTS answer_key.product_params (
    product_code           TEXT PRIMARY KEY REFERENCES answer_key.products_truth (product_code),
    rank_in_category       INTEGER NOT NULL,
    base_daily_lines       NUMERIC(10,6) NOT NULL CHECK (base_daily_lines > 0),
    qty_min                INTEGER NOT NULL,
    qty_max                INTEGER NOT NULL,
    margin_pct             NUMERIC(5,2) NOT NULL,
    buy_factor             NUMERIC(4,2) NOT NULL,
    is_import              BOOLEAN NOT NULL,
    freight_pct            NUMERIC(5,2) NOT NULL,
    duty_pct               NUMERIC(5,2) NOT NULL,
    base_landed_cost_kes   NUMERIC(12,2) NOT NULL,
    base_unit_cost_usd     NUMERIC(12,4),
    lead_time_days         INTEGER NOT NULL,
    CHECK (qty_max >= qty_min)
);

INSERT INTO answer_key.product_params
    (product_code, rank_in_category, base_daily_lines, qty_min, qty_max, margin_pct,
     buy_factor, is_import, freight_pct, duty_pct, base_landed_cost_kes,
     base_unit_cost_usd, lead_time_days)
WITH fx AS (
    SELECT rate_text::NUMERIC AS fx_ref
    FROM raw.fx_rates
    WHERE source_batch = 'cbk_file_v1' AND rate_date_text = '04/11/2024'
    LIMIT 1
),
base AS (
    SELECT t.product_code, t.category_code, t.list_price_kes,
           s.origin_label, s.lead_time_days,
           ROW_NUMBER() OVER (PARTITION BY t.category_code
                              ORDER BY answer_key.pr('RANK-' || t.product_code),
                                       t.product_code) AS rank_in_cat
    FROM answer_key.products_truth t
    JOIN answer_key.suppliers_truth s ON s.supplier_code = t.supplier_code
),
weighted AS (
    SELECT b.*, 1 / POWER(b.rank_in_cat::NUMERIC, 0.9) AS w
    FROM base b
),
shares AS (
    SELECT w.*,
           SUM(w.w) OVER (PARTITION BY w.category_code) AS w_sum,
           CASE w.category_code
               WHEN 'PANEL'      THEN 12
               WHEN 'BATTERY'    THEN 8
               WHEN 'INVERTER'   THEN 18
               WHEN 'ACCESSORY'  THEN 38
               WHEN 'LIGHT'      THEN 4
               WHEN 'MOUNT'      THEN 6
               WHEN 'CABLE'      THEN 3
               WHEN 'HEATER'     THEN 4
               WHEN 'CONTROLLER' THEN 7
           END AS cat_share_pct
    FROM weighted w
),
priced AS (
    SELECT s.*,
           ROUND(pc.margin_low_pct
                 + (pc.margin_high_pct - pc.margin_low_pct)
                   * answer_key.pr('MARGIN-' || s.product_code), 2) AS margin_pct,
           (s.origin_label = 'Import') AS is_import,
           CASE WHEN s.origin_label = 'Import'
                THEN ROUND(4 + 4 * answer_key.pr('FREIGHT-' || s.product_code), 2)
                ELSE 0 END AS freight_pct,
           CASE WHEN s.origin_label = 'Import'
                THEN ROUND(8 + 12 * answer_key.pr('DUTY-' || s.product_code), 2)
                ELSE 0 END AS duty_pct
    FROM shares s
    JOIN core.product_categories pc ON pc.category_code = s.category_code
)
SELECT p.product_code,
       p.rank_in_cat,
       ROUND((17600.0 / 730) * p.cat_share_pct / 100 * p.w / p.w_sum, 6),
       CASE p.category_code
           WHEN 'PANEL' THEN 1 WHEN 'BATTERY' THEN 1 WHEN 'INVERTER' THEN 1
           WHEN 'ACCESSORY' THEN 1 WHEN 'LIGHT' THEN 1 WHEN 'MOUNT' THEN 4
           WHEN 'CABLE' THEN 1 WHEN 'HEATER' THEN 1 WHEN 'CONTROLLER' THEN 1
       END,
       CASE p.category_code
           WHEN 'PANEL' THEN 10 WHEN 'BATTERY' THEN 4 WHEN 'INVERTER' THEN 2
           WHEN 'ACCESSORY' THEN 6 WHEN 'LIGHT' THEN 10 WHEN 'MOUNT' THEN 40
           WHEN 'CABLE' THEN 3 WHEN 'HEATER' THEN 2 WHEN 'CONTROLLER' THEN 3
       END,
       p.margin_pct,
       ROUND(0.6 + 1.6 * answer_key.pr('BUY-' || p.product_code), 2),
       p.is_import,
       p.freight_pct,
       p.duty_pct,
       ROUND(p.list_price_kes * (1 - p.margin_pct / 100), 2),
       CASE WHEN p.is_import
            THEN ROUND((p.list_price_kes * (1 - p.margin_pct / 100))
                       / ((1 + (p.freight_pct + p.duty_pct) / 100) * fx.fx_ref), 4)
       END,
       p.lead_time_days
FROM priced p
CROSS JOIN fx
ON CONFLICT (product_code) DO NOTHING;

-- ------------------------------------------------------------
-- 5. Stage 7a checks (expected: 12 rows, all PASS)
-- ------------------------------------------------------------
SELECT 'total register rows' AS check_name, COUNT(*) AS result,
       CASE WHEN COUNT(*) = 121 THEN 'PASS' ELSE 'FAIL' END AS status
FROM core.assumptions_register
UNION ALL
SELECT 'assumption register rows', COUNT(*),
       CASE WHEN COUNT(*) = 88 THEN 'PASS' ELSE 'FAIL' END
FROM core.assumptions_register WHERE basis = 'assumption'
UNION ALL
SELECT 'promotion share row corrected', COUNT(*),
       CASE WHEN COUNT(*) = 1 THEN 'PASS' ELSE 'FAIL' END
FROM core.assumptions_register
WHERE assumption = 'Share of sales lines sold under a promotion'
  AND proposed_value LIKE 'Outcome%'
UNION ALL
SELECT 'categories with a margin range', COUNT(*),
       CASE WHEN COUNT(*) = 9 THEN 'PASS' ELSE 'FAIL' END
FROM core.product_categories WHERE margin_low_pct IS NOT NULL
UNION ALL
SELECT 'product parameter rows', COUNT(*),
       CASE WHEN COUNT(*) = 190 THEN 'PASS' ELSE 'FAIL' END
FROM answer_key.product_params
UNION ALL
SELECT 'margins outside the category range', COUNT(*),
       CASE WHEN COUNT(*) = 0 THEN 'PASS' ELSE 'FAIL' END
FROM answer_key.product_params pp
JOIN answer_key.products_truth t ON t.product_code = pp.product_code
JOIN core.product_categories pc ON pc.category_code = t.category_code
WHERE pp.margin_pct < pc.margin_low_pct OR pp.margin_pct > pc.margin_high_pct
UNION ALL
SELECT 'buying factors outside 0.6 to 2.2', COUNT(*),
       CASE WHEN COUNT(*) = 0 THEN 'PASS' ELSE 'FAIL' END
FROM answer_key.product_params WHERE buy_factor < 0.6 OR buy_factor > 2.2
UNION ALL
SELECT 'import flag does not match the supplier', COUNT(*),
       CASE WHEN COUNT(*) = 0 THEN 'PASS' ELSE 'FAIL' END
FROM answer_key.product_params pp
JOIN answer_key.products_truth t ON t.product_code = pp.product_code
JOIN answer_key.suppliers_truth s ON s.supplier_code = t.supplier_code
WHERE pp.is_import <> (s.origin_label = 'Import')
UNION ALL
SELECT 'freight or duty outside range', COUNT(*),
       CASE WHEN COUNT(*) = 0 THEN 'PASS' ELSE 'FAIL' END
FROM answer_key.product_params
WHERE (is_import AND (freight_pct NOT BETWEEN 4 AND 8 OR duty_pct NOT BETWEEN 8 AND 20))
   OR (NOT is_import AND (freight_pct <> 0 OR duty_pct <> 0))
UNION ALL
SELECT 'base daily lines total 24.1096 (17600 / 730)', ROUND(SUM(base_daily_lines), 4)::BIGINT,
       CASE WHEN ABS(SUM(base_daily_lines) - 17600.0 / 730) < 0.001 THEN 'PASS' ELSE 'FAIL' END
FROM answer_key.product_params
UNION ALL
SELECT 'landed cost does not rebuild from the US dollar cost', COUNT(*),
       CASE WHEN COUNT(*) = 0 THEN 'PASS' ELSE 'FAIL' END
FROM answer_key.product_params pp
WHERE pp.is_import
  AND (pp.base_unit_cost_usd IS NULL
       OR ABS(pp.base_unit_cost_usd
              * (SELECT rate_text::NUMERIC FROM raw.fx_rates
                 WHERE source_batch = 'cbk_file_v1' AND rate_date_text = '04/11/2024' LIMIT 1)
              * (1 + (pp.freight_pct + pp.duty_pct) / 100)
              - pp.base_landed_cost_kes) > 0.5)
UNION ALL
SELECT 'local products with a US dollar cost', COUNT(*),
       CASE WHEN COUNT(*) = 0 THEN 'PASS' ELSE 'FAIL' END
FROM answer_key.product_params WHERE NOT is_import AND base_unit_cost_usd IS NOT NULL;
