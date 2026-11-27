-- ============================================================
-- Stage 11a: Analysis views (the three hypothesis pages)
-- Run while connected to the "solar_retail_analytics" database,
-- after Stage 10b. Safe to run more than once. Views only; no data
-- is changed.
--
-- Revision (after the Page 1 review): v_stock_position_latest gained one
-- column at the end, product_age_group. A product with fewer than 3 month-end
-- stock rows is 'New (under 3 months)'; every other product is
-- 'Established'. Cover figures for a product with little history are less
-- reliable, so a report can now separate the two. No existing column, band
-- or number changes.
--
-- Hypothesis (untested, on synthetic data): item-level profitability and
-- capital tied up in stock are not visible without item-level analytics.
--   Page 1  Cash trapped in stock   -> analysis.v_stock_position_latest
--   Page 2  Where margin leaks      -> analysis.v_margin_by_product
--   Page 3  Trend and stock risk    -> analysis.v_monthly_trend
-- Because the data is synthetic, these views demonstrate a method. They
-- do not report facts about the real retailer.
--
-- Rules written into the views (change them here, in one place):
--   * Cover band: out of stock; no recent sales; under 1 month; 1 to 3;
--     3 to 6; 6 and over.
--   * Stock-out risk: the item has recent sales, its on-hand stock would
--     last fewer days than the supplier's typical lead time, and nothing
--     is on order. (Months are taken as 30 days.)
--   * Value above 6 months: the cost of units held beyond six months of
--     recent sales. Six months is an illustrative threshold, not a
--     recommendation.
-- ============================================================

-- ------------------------------------------------------------
-- 1. Stock position at the latest month end
-- ------------------------------------------------------------
CREATE OR REPLACE VIEW analysis.v_stock_position_latest AS
SELECT s.product_code,
       p.product_name,
       p.category_name,
       p.brand_name,
       p.supplier_name,
       p.supplier_origin,
       p.supplier_lead_days,
       s.on_hand_units,
       s.unit_cost_kes,
       s.stock_value_kes,
       s.avg_units_3m,
       s.months_of_cover,
       CASE WHEN s.on_hand_units = 0 THEN 'Out of stock'
            WHEN s.avg_units_3m = 0 THEN 'No recent sales'
            WHEN s.months_of_cover < 1 THEN 'Under 1 month'
            WHEN s.months_of_cover < 3 THEN '1 to 3 months'
            WHEN s.months_of_cover < 6 THEN '3 to 6 months'
            ELSE '6 months and over'
       END AS cover_band,
       COALESCE(o.on_order_units, 0)::INT AS on_order_units,
       CASE WHEN s.avg_units_3m > 0
            THEN ROUND((s.on_hand_units + COALESCE(o.on_order_units, 0)) / s.avg_units_3m, 2)
       END AS months_of_cover_incl_on_order,
       (s.avg_units_3m > 0
        AND s.months_of_cover * 30 < p.supplier_lead_days
        AND COALESCE(o.on_order_units, 0) = 0) AS stock_out_risk,
       ROUND(GREATEST(s.on_hand_units - 6 * s.avg_units_3m, 0) * COALESCE(s.unit_cost_kes, 0), 2)
           AS value_above_6_months_kes,
       CASE WHEN (SELECT COUNT(*) FROM mart.fact_stock_month h
                  WHERE h.product_code = s.product_code) < 3
            THEN 'New (under 3 months)' ELSE 'Established'
       END AS product_age_group
FROM mart.fact_stock_month s
JOIN mart.dim_product p ON p.product_code = s.product_code
LEFT JOIN (SELECT product_code, SUM(quantity) AS on_order_units
           FROM mart.fact_purchase_line
           WHERE is_open
           GROUP BY product_code) o ON o.product_code = s.product_code
WHERE s.month_end_key = (SELECT MAX(month_end_key) FROM mart.fact_stock_month);

-- ------------------------------------------------------------
-- 2. Margin by product over the whole window
-- ------------------------------------------------------------
CREATE OR REPLACE VIEW analysis.v_margin_by_product AS
SELECT f.product_code,
       p.product_name,
       p.category_name,
       p.brand_name,
       p.supplier_name,
       SUM(f.quantity)::INT AS units_sold,
       SUM(f.revenue_kes) AS revenue_kes,
       SUM(f.quantity * f.list_price_kes) AS value_at_list_kes,
       SUM(f.discount_kes) AS discount_kes,
       SUM(f.cogs_kes) AS cogs_kes,
       SUM(f.gross_margin_kes) AS gross_margin_kes,
       SUM(f.refund_kes) AS refund_kes,
       SUM(f.net_margin_kes) AS net_margin_kes,
       ROUND(100.0 * (SUM(f.quantity * f.list_price_kes) - SUM(f.cogs_kes))
             / NULLIF(SUM(f.quantity * f.list_price_kes), 0), 1) AS margin_pct_at_list,
       ROUND(100.0 * SUM(f.gross_margin_kes) / NULLIF(SUM(f.revenue_kes), 0), 1) AS margin_pct_realised,
       ROUND(100.0 * SUM(f.discount_kes) / NULLIF(SUM(f.quantity * f.list_price_kes), 0), 1) AS discount_pct_of_list,
       COUNT(*) FILTER (WHERE f.gross_margin_kes < 0)::INT AS lines_below_cost
FROM mart.fact_sales_line f
JOIN mart.dim_product p ON p.product_code = f.product_code
GROUP BY f.product_code, p.product_name, p.category_name, p.brand_name, p.supplier_name;

-- ------------------------------------------------------------
-- 3. Monthly trend: sales, margin, and the stock position each month end.
--    Refunds are shown in the month of the original sale.
-- ------------------------------------------------------------
CREATE OR REPLACE VIEW analysis.v_monthly_trend AS
WITH sales AS (
    SELECT dd.year_month,
           SUM(f.quantity)::INT AS units_sold,
           SUM(f.revenue_kes) AS revenue_kes,
           SUM(f.gross_margin_kes) AS gross_margin_kes,
           SUM(f.refund_kes) AS refund_on_month_sales_kes
    FROM mart.fact_sales_line f
    JOIN mart.dim_date dd ON dd.date_key = f.date_key
    GROUP BY dd.year_month
),
stock AS (
    SELECT year_month,
           SUM(stock_value_kes) AS stock_value_kes,
           COUNT(*)::INT AS products_listed,
           COUNT(*) FILTER (WHERE is_out_of_stock)::INT AS products_out_of_stock,
           COUNT(*) FILTER (WHERE months_of_cover < 1)::INT AS products_under_1_month_cover
    FROM mart.fact_stock_month
    GROUP BY year_month
)
SELECT st.year_month, s.units_sold, s.revenue_kes, s.gross_margin_kes,
       ROUND(100.0 * s.gross_margin_kes / NULLIF(s.revenue_kes, 0), 1) AS margin_pct,
       s.refund_on_month_sales_kes,
       st.stock_value_kes, st.products_listed, st.products_out_of_stock,
       st.products_under_1_month_cover
FROM stock st
LEFT JOIN sales s ON s.year_month = st.year_month;

-- ------------------------------------------------------------
-- 4. Stage 11a checks (expected: 15 rows; 8 PASS and 7 INFO)
-- ------------------------------------------------------------
SELECT 'analysis views created' AS check_name, COUNT(*)::NUMERIC AS result,
       CASE WHEN COUNT(*) = 3 THEN 'PASS' ELSE 'FAIL' END AS status
FROM information_schema.views
WHERE table_schema = 'analysis'
  AND table_name IN ('v_stock_position_latest', 'v_margin_by_product', 'v_monthly_trend')
UNION ALL
SELECT 'products in the stock position (190 expected)', COUNT(*),
       CASE WHEN COUNT(*) = 190 THEN 'PASS' ELSE 'FAIL' END
FROM analysis.v_stock_position_latest
UNION ALL
SELECT 'stock value difference, view vs mart (KES)',
       ROUND(ABS((SELECT SUM(stock_value_kes) FROM analysis.v_stock_position_latest)
               - (SELECT SUM(stock_value_kes) FROM mart.fact_stock_month WHERE month_end_key = 20261031)), 2),
       CASE WHEN ABS((SELECT SUM(stock_value_kes) FROM analysis.v_stock_position_latest)
                   - (SELECT SUM(stock_value_kes) FROM mart.fact_stock_month WHERE month_end_key = 20261031)) < 0.005
            THEN 'PASS' ELSE 'FAIL' END
UNION ALL
SELECT 'revenue difference, margin view vs mart (KES)',
       ROUND(ABS((SELECT SUM(revenue_kes) FROM analysis.v_margin_by_product)
               - (SELECT SUM(revenue_kes) FROM mart.fact_sales_line)), 2),
       CASE WHEN ABS((SELECT SUM(revenue_kes) FROM analysis.v_margin_by_product)
                   - (SELECT SUM(revenue_kes) FROM mart.fact_sales_line)) < 0.005
            THEN 'PASS' ELSE 'FAIL' END
UNION ALL
SELECT 'revenue difference, monthly trend vs mart (KES)',
       ROUND(ABS((SELECT SUM(revenue_kes) FROM analysis.v_monthly_trend)
               - (SELECT SUM(revenue_kes) FROM mart.fact_sales_line)), 2),
       CASE WHEN ABS((SELECT SUM(revenue_kes) FROM analysis.v_monthly_trend)
                   - (SELECT SUM(revenue_kes) FROM mart.fact_sales_line)) < 0.005
            THEN 'PASS' ELSE 'FAIL' END
UNION ALL
SELECT 'months in the trend (24 expected, Nov 2024 to Oct 2026)', COUNT(*),
       CASE WHEN COUNT(*) = 24 THEN 'PASS' ELSE 'FAIL' END
FROM analysis.v_monthly_trend
UNION ALL
SELECT 'products marked new (14 expected)', COUNT(*),
       CASE WHEN COUNT(*) = 14 THEN 'PASS' ELSE 'FAIL' END
FROM analysis.v_stock_position_latest
WHERE product_age_group = 'New (under 3 months)'
UNION ALL
SELECT 'products marked established (176 expected)', COUNT(*),
       CASE WHEN COUNT(*) = 176 THEN 'PASS' ELSE 'FAIL' END
FROM analysis.v_stock_position_latest
WHERE product_age_group = 'Established'
UNION ALL
SELECT 'stock value held at 6 months of cover or more, percent of total',
       ROUND(100.0 * COALESCE(SUM(stock_value_kes) FILTER (WHERE cover_band = '6 months and over'), 0)
             / NULLIF(SUM(stock_value_kes), 0), 1), 'INFO'
FROM analysis.v_stock_position_latest
UNION ALL
SELECT 'value of units held beyond 6 months of sales (KES)',
       ROUND(SUM(value_above_6_months_kes)), 'INFO'
FROM analysis.v_stock_position_latest
UNION ALL
SELECT 'products out of stock at the latest month end',
       COUNT(*) FILTER (WHERE cover_band = 'Out of stock'), 'INFO'
FROM analysis.v_stock_position_latest
UNION ALL
SELECT 'products at stock-out risk (would run out before a new order could arrive, nothing on order)',
       COUNT(*) FILTER (WHERE stock_out_risk), 'INFO'
FROM analysis.v_stock_position_latest
UNION ALL
SELECT 'products with negative net margin over the window (after discounts, cost and returns)',
       COUNT(*) FILTER (WHERE net_margin_kes < 0), 'INFO'
FROM analysis.v_margin_by_product
UNION ALL
SELECT 'discount given, percent of value at list price',
       ROUND(100.0 * SUM(discount_kes) / NULLIF(SUM(value_at_list_kes), 0), 1), 'INFO'
FROM analysis.v_margin_by_product
UNION ALL
SELECT 'value of units beyond 6 months of sales, established products only (KES)',
       ROUND(SUM(value_above_6_months_kes) FILTER (WHERE product_age_group = 'Established')), 'INFO'
FROM analysis.v_stock_position_latest;
