# Power BI report: as built

This note records the report as it was actually built, not as it was planned. All business data is synthetic. Only the USD/KES exchange-rate file (Central Bank of Kenya) is real.

How each statement is labelled:
- **Verified**: reconciled against a SQL result.
- **User-provided**: confirmed by the report builder, not independently seen by the analyst.
- **Inference / Assumption**: stated as such.

---

## 1. Model

| Item | Setting |
|---|---|
| Storage mode | Import |
| Objects loaded | 14 (mart dimensions and facts, plus analysis views) |
| Relationships | 16 total: 15 active, 1 inactive |
| Date table | `dim_date`, marked as date table on `full_date` (822 days, 2024-10-01 to 2026-12-31) |
| Auto date/time | Off |
| Table names | Keep their schema prefix (for example `mart fact_sales_line`), so all DAX uses quoted names |

**Inactive relationship:** `fact_purchase_line[received_date_key]` to `dim_date`. Use it in a measure with `USERELATIONSHIP` when received date is needed.

**One-to-one, both-direction relationships:** `v_stock_position_latest` to `dim_product`, and `v_promotion_results` to `dim_promotion`.

### Traps for anyone extending the report
1. `dim_supplier` connects only to `fact_purchase_line`. A Supplier slicer on a sales or stock page should use `dim_product[supplier_name]`.
2. `v_promotion_results` is not related to `dim_product`. Page 2 therefore has no Category, Brand or Supplier slicers.
3. A calculated column cannot be the sort-by column of a column it is derived from (circular dependency). `Cover Band Order` is built from number columns for this reason.

---

## 2. Business rules the numbers depend on

- **Cost method:** last cost. Each sale uses the landed cost of the latest purchase received on or before the sale date.
- **Net Margin** = revenue − refund − (quantity − returned quantity) × unit cost. Returned units go back into stock at cost. Net Margin is not gross margin minus refunds.
- **Months of cover** = on-hand units ÷ 3-month average units. The average is a window over a product's existing month-end rows only. A product has stock rows only from its introduction month.
- **Cover bands:** Out of stock, No recent sales, Under 1 month, 1 to 3 months, 3 to 6 months, 6 months and over.
- **Value above 6 months** = GREATEST(on-hand − 6 × 3-month average, 0) × unit cost. A product with no recent sales counts its full value.
- **Product age group:** "New (under 3 months)" if the product has fewer than 3 month-end stock rows, otherwise "Established".
- **Promotion break-even uplift** = d / (m − d), where d is the discount and m is the margin. A promotion is "priced below cost" when the discount is at or above the margin.

---

## 3. Measures

All measures sit in the `_Measures` table. The exact DAX is stored in the .pbix file.

**Sales:** Revenue, COGS, Gross Margin, Gross Margin %, Units Sold, Value at List, Discount KES, Discount % of List, Refunds KES, Net Margin, Lines Below Cost.

**Stock and purchasing:** Stock Value, Products Out of Stock, Products Under 1 Month Cover, Value Above 6 Months, Value Above 6 Months % of Stock, Products at Stock-out Risk, Promotion Discount Cost, Promotions Priced Below Cost, Avg Lead Time (days), Open Purchase Lines.

**Display:** Break-even Uplift (display).

Stock measures use `MAX(month_end_key)` in the current filter context, so they read the last month in context.

**Calculated column** (on `analysis v_stock_position_latest`):

```dax
Cover Band Order =
SWITCH ( TRUE (),
    'analysis v_stock_position_latest'[on_hand_units] = 0, 1,
    'analysis v_stock_position_latest'[avg_units_3m] = 0, 2,
    'analysis v_stock_position_latest'[months_of_cover] < 1, 3,
    'analysis v_stock_position_latest'[months_of_cover] < 3, 4,
    'analysis v_stock_position_latest'[months_of_cover] < 6, 5,
    6 )
```

---

## 4. Pages

| Page | Title | Question it answers | Contents |
|---|---|---|---|
| 1 | Cash trapped in stock | How much money is tied up in stock, and in which products? | 5 cards, 2 bar charts, product table, Product age slicer, note box |
| 2 | Did the promotions pay off? | Did any promotion earn back its discount? | 4 cards, 2 line charts, promotion table, note box |
| 3 | Trend and stock risk | How do margin, discount and stock risk move month by month? | 2 cards, 4 charts |
| 4 | How the cleaning was proven | What was fixed, and how was that checked? | Cleaning scorecard table, notes |

**Page 1 note:** the Product age slicer matters. Of the 15.95M KES above 6 months of cover, about 10.4M comes from 14 products launched in the final month, so the headline overstates slow stock. With "Established" selected, the figure is 5.51M KES (4.3% of established stock value).

---

## 5. Reconciliation (verified against SQL)

| Measure | Value |
|---|---|
| Revenue | 1,568,947,185 KES |
| COGS | 1,270,163,287.02 KES |
| Gross Margin | 298,783,897.98 KES (19.0%) |
| Units sold | 74,309 |
| Value at list | 1,583,352,280 KES |
| Discount | 14,405,095 KES (0.9% of list) |
| Refunds | 19,770,025 KES |
| Net Margin | 295,197,281.72 KES |
| Lines below cost | 109 |
| Stock value | 165,765,444.43 KES |
| Products out of stock | 8 |
| Products under 1 month cover | 53 (includes the 8 out of stock) |
| Value above 6 months | 15,951,712 KES (9.6% of stock value) |
| Open purchase lines | 104 |
| Promotions priced below cost | 3 (P01, P06, P10) |
| Average lead time | 39.7 days |

The 24 monthly margin and discount values were each matched to SQL. Pages 2 to 4 in their final form and the saved .pbix are **user-provided**: the analyst did not see the final file.

---

## 6. Limits

1. **Synthetic data.** Findings describe a generated dataset, not a real business.
2. **Self-graded cleaning scorecard.** 5 of 10 error types were never planted (bad quantity, missing cost, orphan product, payment label variant, price typo), so they show as "not planted", not as passed.
3. **Promotion results rest on an assumed 1.5x sales uplift.** Change the assumption and the break-even verdicts can change.
4. **Category margins echo the assumptions used to generate the data.**
5. **Supplier lead times look generator-set** (averages are exact multiples of 7 days). This is an inference.
6. **The stock picture moves by month.** The share of stock at 6+ months was 12.5% in the last month and 5.6% in the month before. Treat any single month as a snapshot.
7. **Privacy.** The mart customer dimension holds no names or phone numbers (data minimisation under the Kenya Data Protection Act, 2019).
