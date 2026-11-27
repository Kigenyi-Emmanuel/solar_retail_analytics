# Power BI build spec

This is a specification to build from. It has **not been built or tested in Power BI**: the DAX below is written to be correct, but the first thing to do after pasting each measure is to compare its value with the SQL check it mirrors (listed in section 5).

**All business data in this project is synthetic.** The report demonstrates a method on a made-up retailer. Every page carries that notice.

## 1. Connect

Power BI Desktop > Get data > PostgreSQL database. Mode: **Import**. Database `solar_retail_analytics`.

Load **only** these objects:

| Object | Role |
|---|---|
| `mart.dim_date`, `mart.dim_product`, `mart.dim_customer`, `mart.dim_supplier`, `mart.dim_channel`, `mart.dim_payment_method`, `mart.dim_promotion` | Dimensions |
| `mart.fact_sales_line`, `mart.fact_purchase_line`, `mart.fact_return`, `mart.fact_stock_month` | Facts |
| `analysis.v_stock_position_latest` | Page 1 detail |
| `analysis.v_promotion_results` | Page 2 detail |
| `analysis.v_cleaning_scorecard` | Page 4 (optional) |

**Never load** `raw`, `staging`, `core`, or any table in `answer_key`. The scorecard view returns only counts, and a view runs with its owner's privileges, so a reader needs permission on the view and not on the answer-key tables. Use a read-only database user.

## 2. Model (star schema)

All relationships many-to-one, single direction, from fact (many) to dimension (one).

| From (many) | To (one) | Active |
|---|---|---|
| `fact_sales_line[date_key]` | `dim_date[date_key]` | yes |
| `fact_sales_line[product_code]` | `dim_product[product_code]` | yes |
| `fact_sales_line[customer_code]` | `dim_customer[customer_code]` | yes |
| `fact_sales_line[channel_code]` | `dim_channel[channel_code]` | yes |
| `fact_sales_line[payment_method_code]` | `dim_payment_method[payment_method_code]` | yes |
| `fact_sales_line[promo_code]` | `dim_promotion[promo_code]` | yes |
| `fact_purchase_line[order_date_key]` | `dim_date[date_key]` | yes |
| `fact_purchase_line[received_date_key]` | `dim_date[date_key]` | **no** (use `USERELATIONSHIP`) |
| `fact_purchase_line[product_code]` | `dim_product[product_code]` | yes |
| `fact_purchase_line[supplier_code]` | `dim_supplier[supplier_code]` | yes |
| `fact_return[date_key]` | `dim_date[date_key]` | yes |
| `fact_return[product_code]` | `dim_product[product_code]` | yes |
| `fact_stock_month[month_end_key]` | `dim_date[date_key]` | yes |
| `fact_stock_month[product_code]` | `dim_product[product_code]` | yes |
| `v_stock_position_latest[product_code]` | `dim_product[product_code]` | yes |
| `v_promotion_results[promo_code]` | `dim_promotion[promo_code]` | yes |

Model settings:
- Mark `dim_date` as the date table (column `full_date`).
- Sort `dim_date[month_name]` by `month_num`, and `day_name` by `day_of_week_num`.
- Hide all key columns (`*_key`, `*_code` on facts) from report view.
- Do not create a relationship between `v_stock_position_latest` and `dim_date`; it is a snapshot at the latest month end.

## 3. Measures

Create a table `_Measures` (Enter data, one blank column) and put every measure there.

```dax
Revenue = SUM ( fact_sales_line[revenue_kes] )
COGS = SUM ( fact_sales_line[cogs_kes] )
Gross Margin = [Revenue] - [COGS]
Gross Margin % = DIVIDE ( [Gross Margin], [Revenue] )
Units Sold = SUM ( fact_sales_line[quantity] )
Value at List = SUMX ( fact_sales_line, fact_sales_line[quantity] * fact_sales_line[list_price_kes] )
Discount KES = SUM ( fact_sales_line[discount_kes] )
Discount % of List = DIVIDE ( [Discount KES], [Value at List] )
Refunds KES = SUM ( fact_sales_line[refund_kes] )
Net Margin = SUM ( fact_sales_line[net_margin_kes] )
Lines Below Cost = CALCULATE ( COUNTROWS ( fact_sales_line ), fact_sales_line[gross_margin_kes] < 0 )

-- Stock measures take the LAST month in the current filter, never a sum over months
Stock Value =
VAR d = MAX ( fact_stock_month[month_end_key] )
RETURN CALCULATE ( SUM ( fact_stock_month[stock_value_kes] ), fact_stock_month[month_end_key] = d )

Products Out of Stock =
VAR d = MAX ( fact_stock_month[month_end_key] )
RETURN CALCULATE ( COUNTROWS ( fact_stock_month ),
                   fact_stock_month[month_end_key] = d,
                   fact_stock_month[is_out_of_stock] = TRUE () )

-- BLANK cover (no recent sales) must not count as "under 1 month", so test for blank explicitly
Products Under 1 Month Cover =
VAR d = MAX ( fact_stock_month[month_end_key] )
RETURN COUNTROWS (
    FILTER ( fact_stock_month,
             fact_stock_month[month_end_key] = d
             && NOT ISBLANK ( fact_stock_month[months_of_cover] )
             && fact_stock_month[months_of_cover] < 1 ) )

Value Above 6 Months = SUM ( v_stock_position_latest[value_above_6_months_kes] )
Value Above 6 Months % of Stock =
    DIVIDE ( [Value Above 6 Months], SUM ( v_stock_position_latest[stock_value_kes] ) )
Products at Stock-out Risk =
    CALCULATE ( COUNTROWS ( v_stock_position_latest ), v_stock_position_latest[stock_out_risk] = TRUE () )

Promotion Discount Cost = SUM ( v_promotion_results[discount_kes] )
Promotions Priced Below Cost =
    CALCULATE ( COUNTROWS ( v_promotion_results ), v_promotion_results[priced_below_cost] = TRUE () )

Avg Lead Time (days) =
    AVERAGEX ( FILTER ( fact_purchase_line, NOT ISBLANK ( fact_purchase_line[actual_lead_days] ) ),
               fact_purchase_line[actual_lead_days] )
Open Purchase Lines = CALCULATE ( COUNTROWS ( fact_purchase_line ), fact_purchase_line[is_open] = TRUE () )
```

## 4. Pages

Every page: a text box at the top, "Synthetic data: demonstrates a method, not facts about a real company." Slicers shared across pages 1 to 3: Category (`dim_product[category_name]`), Brand, Supplier.

### Page 1: Cash trapped in stock
- Cards: `Stock Value`, `Value Above 6 Months`, `Value Above 6 Months % of Stock`, `Products Out of Stock`, `Products Under 1 Month Cover`.
- Bar: `v_stock_position_latest[cover_band]` against count of products, ordered Out of stock, No recent sales, Under 1 month, 1 to 3, 3 to 6, 6 and over.
- Bar: stock value by cover band (same order).
- Table: product, category, on hand, stock value, months of cover, on order, `stock_out_risk`. Sort by value above 6 months, descending.
- Note on page: "6 months is an illustrative threshold." Stock-out risk rule: items with recent sales whose stock would last fewer days than the supplier's typical lead time, with nothing on order.

### Page 2: Did the promotions pay off?
- Cards: `Promotion Discount Cost`, `Discount % of List`, `Promotions Priced Below Cost`, `Lines Below Cost`.
- Line: `Gross Margin %` by `dim_date[year_month]`, with `Discount % of List` on a second axis.
- Table from `v_promotion_results`: promo, category, discount %, margin at list, uplift %, break-even uplift %, `priced_below_cost`. Where `priced_below_cost` is true, show the text "Priced below cost" in place of the empty break-even.
- Note on page: "Uplift is measured against the 28 days before the promotion, with no seasonality adjustment. Small baselines (a few units) give extreme percentages."

### Page 3: Trend and stock risk
- Line: `Revenue` and `Gross Margin` by month.
- Line: `Stock Value` by month.
- Columns: `Products Out of Stock` and `Products Under 1 Month Cover` by month.
- Card: `Avg Lead Time (days)` by supplier (bar), and `Open Purchase Lines`.

### Page 4 (optional): How the cleaning was proven
- Table from `v_cleaning_scorecard`: error type, planted, fixed correctly, missed, status.
- Text: "Planted errors are logged in a separate answer key that the cleaning code never reads. Five of ten error types were not planted and are shown as not tested. The author wrote both the errors and the rules, so a full score shows the rules work on these patterns, not on unseen ones."

## 5. Reconcile every number before you trust the report

Compare each visual or card, with no slicers applied, against the SQL check it should match. A mismatch means the model or a measure is wrong.

| Measure | Should equal | Source |
|---|---|---|
| `Revenue` | total revenue | `SELECT SUM(revenue_kes) FROM mart.fact_sales_line;` (Stage 10b revenue check = core) |
| `Discount KES` | 14,405,095 | Stage 11b INFO row |
| `Discount % of List` | about 0.9% | Stage 11a INFO row |
| `Gross Margin %` | about 19.0% | Stage 10b INFO row |
| `Lines Below Cost` | 109 | Stage 10b INFO row |
| `Stock Value` (no slicers, latest month) | 165,765,444 | Stage 10b INFO row |
| `Products Out of Stock` (latest month) | 8 | Stage 11a INFO row |
| `Products at Stock-out Risk` | 2 | Stage 11a INFO row |
| `Value Above 6 Months` | 15,951,712 | Stage 11a INFO row |
| `Open Purchase Lines` | 104 | Stage 10b INFO row |

If the stock cards show a different number to the SQL when a Month slicer is on, that is expected: they follow the selected month. Compare them only with no date filter.

## 6. Before sharing the file

- The `.pbix` holds a copy of the data. It is synthetic, but still check that it contains no company name, address or phone number: search the file's tables for the words listed in the repo checklist.
- Publish nothing until you have reviewed the file. A shared Power BI report is one link away from anyone.
