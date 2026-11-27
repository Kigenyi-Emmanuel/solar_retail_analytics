-- ============================================================
-- Stage 11b: Promotion results (Page 2: did the promotions pay off?)
-- Run while connected to the "solar_retail_analytics" database,
-- after Stage 11a. Safe to run more than once. View only; no data
-- is changed.
--
-- For each promotion:
--   * discount_kes        what the discounts cost (list value less price paid)
--   * uplift_pct          units per day of the promoted category during the
--                         promotion, against units per day in the 28 days
--                         before it started
--   * breakeven_uplift_pct  the uplift needed to earn the same total gross
--                         margin as without the discount. For a discount d
--                         (share of list price) from a margin m (share of
--                         list price), the volume must grow by d / (m - d).
--   * pays_for_itself     uplift_pct >= breakeven_uplift_pct
--
-- Limits, stated plainly:
--   * The baseline is the 28 days before the promotion. It does not adjust
--     for seasonality or trend, so uplift is an indication, not proof of
--     cause.
--   * Uplift counts all units sold in the promoted category in the window
--     (promoted lines or not). Margin and discount use only the lines that
--     carried the promotion code.
--   * A promotion starting within 28 days of 2024-11-01 has no complete
--     baseline; its uplift and verdict are left empty, not guessed.
--   * The data is synthetic. This view demonstrates a method.
-- ============================================================
CREATE OR REPLACE VIEW analysis.v_promotion_results AS
WITH cat_units AS (
    SELECT p.category_name, dd.full_date, SUM(f.quantity) AS units
    FROM mart.fact_sales_line f
    JOIN mart.dim_product p ON p.product_code = f.product_code
    JOIN mart.dim_date dd ON dd.date_key = f.date_key
    GROUP BY p.category_name, dd.full_date
),
promo_lines AS (
    SELECT f.promo_code,
           COUNT(*)::INT AS discounted_lines,
           SUM(f.discount_kes) AS discount_kes,
           SUM(f.quantity * f.list_price_kes) AS list_value_kes,
           SUM(f.cogs_kes) AS cogs_kes
    FROM mart.fact_sales_line f
    WHERE f.promo_code <> 'NONE'
    GROUP BY f.promo_code
),
base AS (
    SELECT pr.promo_code, pr.promo_name, pr.category_name, pr.discount_pct,
           pr.start_date, pr.end_date,
           (pr.end_date - pr.start_date + 1) AS promo_days,
           COALESCE(pl.discounted_lines, 0) AS discounted_lines,
           COALESCE(pl.discount_kes, 0) AS discount_kes,
           pl.list_value_kes, pl.cogs_kes,
           (SELECT COALESCE(SUM(c.units), 0) FROM cat_units c
            WHERE c.category_name = pr.category_name
              AND c.full_date BETWEEN pr.start_date AND pr.end_date) AS units_in_window,
           (SELECT COALESCE(SUM(c.units), 0) FROM cat_units c
            WHERE c.category_name = pr.category_name
              AND c.full_date BETWEEN pr.start_date - 28 AND pr.start_date - 1) AS units_baseline_28d,
           (pr.start_date - 28 >= DATE '2024-11-01') AS baseline_complete
    FROM mart.dim_promotion pr
    LEFT JOIN promo_lines pl ON pl.promo_code = pr.promo_code
    WHERE pr.promo_code <> 'NONE'
),
calc AS (
    SELECT b.*,
           CASE WHEN b.list_value_kes > 0
                THEN (b.list_value_kes - b.cogs_kes) / b.list_value_kes END AS m,
           b.discount_pct / 100.0 AS d,
           CASE WHEN b.baseline_complete AND b.units_baseline_28d > 0
                THEN (b.units_in_window::NUMERIC / b.promo_days) / (b.units_baseline_28d / 28.0) - 1
           END AS uplift
    FROM base b
)
SELECT c.promo_code, c.promo_name, c.category_name, c.discount_pct, c.start_date, c.end_date,
       c.promo_days, c.discounted_lines,
       ROUND(c.discount_kes, 2) AS discount_kes,
       c.units_in_window::INT AS category_units_in_window,
       c.units_baseline_28d::INT AS category_units_prior_28_days,
       c.baseline_complete,
       ROUND(100.0 * c.uplift, 1) AS uplift_pct,
       ROUND(100.0 * c.m, 1) AS margin_pct_at_list,
       CASE WHEN c.m > c.d THEN ROUND(100.0 * c.d / (c.m - c.d), 1) END AS breakeven_uplift_pct,
       CASE WHEN c.uplift IS NULL OR NOT (c.m > c.d) THEN NULL
            ELSE (c.uplift >= c.d / (c.m - c.d)) END AS pays_for_itself
FROM calc c;

-- ------------------------------------------------------------
-- Stage 11b checks (expected: 7 rows; 3 PASS and 4 INFO)
--   To read the view itself, run on its own:
--     SELECT * FROM analysis.v_promotion_results ORDER BY start_date;
-- ------------------------------------------------------------
SELECT 'promotion results view created' AS check_name, COUNT(*)::NUMERIC AS result,
       CASE WHEN COUNT(*) = 1 THEN 'PASS' ELSE 'FAIL' END AS status
FROM information_schema.views
WHERE table_schema = 'analysis' AND table_name = 'v_promotion_results'
UNION ALL
SELECT 'promotions in the view (10 expected)', COUNT(*),
       CASE WHEN COUNT(*) = 10 THEN 'PASS' ELSE 'FAIL' END
FROM analysis.v_promotion_results
UNION ALL
SELECT 'discount in sales lines not tied to a promotion (KES)',
       ROUND(ABS((SELECT SUM(discount_kes) FROM mart.fact_sales_line)
               - (SELECT SUM(discount_kes) FROM analysis.v_promotion_results)), 2),
       CASE WHEN ABS((SELECT SUM(discount_kes) FROM mart.fact_sales_line)
                   - (SELECT SUM(discount_kes) FROM analysis.v_promotion_results)) < 0.005
            THEN 'PASS' ELSE 'FAIL' END
UNION ALL
SELECT 'total cost of discounts across all promotions (KES)',
       ROUND(SUM(discount_kes)), 'INFO'
FROM analysis.v_promotion_results
UNION ALL
SELECT 'promotions with a complete 28-day baseline', COUNT(*) FILTER (WHERE baseline_complete), 'INFO'
FROM analysis.v_promotion_results
UNION ALL
SELECT 'promotions that reached break-even uplift', COUNT(*) FILTER (WHERE pays_for_itself), 'INFO'
FROM analysis.v_promotion_results
UNION ALL
SELECT 'promotions that missed break-even uplift', COUNT(*) FILTER (WHERE pays_for_itself = FALSE), 'INFO'
FROM analysis.v_promotion_results;
