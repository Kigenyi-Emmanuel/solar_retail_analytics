# Findings

All business data in this project is synthetic. Only the USD/KES exchange-rate file (Central Bank of Kenya) is real. These findings show what the method can surface. They are not facts about any real business.

Labels: **Verified** = reconciled to a SQL result. **Inference** = reasoned from verified numbers, not proven. **Assumption** = depends on an input I chose.

Period covered: November 2024 to October 2026. 190 products, 12 suppliers (9 import, 3 local), 10 promotions.

---

## 1. Most "slow stock" is launch stock (Verified)

| Measure | Value |
|---|---|
| Stock value, latest month | 165,765,444 KES |
| Value above 6 months of sales cover | 15,951,712 KES (9.6% of stock value) |
| Of which from 14 products launched in the latest month | 10,441,400 KES (about two thirds) |
| Of which from established products | 5,510,312 KES (4.3% of established stock value) |

**What it means:** a new product has stock but no sales history yet, so it looks slow by definition. My first version of the "cash trapped" headline mixed the two. The report now carries a Product age slicer ("New (under 3 months)" or "Established") and a note on Page 1.

**Caveat (Verified):** the picture moves by month. The share of stock at 6+ months of cover was 5.6% in the month before and 12.5% in the latest month.

## 2. Many products are short of stock (Verified)

- 53 of 190 products have under 1 month of cover. This includes 8 that are out of stock.
- 2 products are flagged at stock-out risk by the report's rule.
- 104 purchase lines are still open.

**What it means:** in this dataset the larger exposure is running short, not holding too much.

## 3. No promotion earned back its discount (Verified, with an Assumption)

| Measure | Value |
|---|---|
| Promotions | 10 |
| Total discount cost | 14,405,095 KES (0.9% of list value, 1,583,352,280 KES) |
| Reached break-even | 0 |
| Missed break-even | 7 |
| Priced below cost | 3 (P01, P06, P10) |
| Sales lines sold below cost | 109 (P10 40, P06 38, P01 31), all in those 3 promotions |

**How break-even is worked out:** break-even uplift = d ÷ (m − d), where d is the discount and m is the product margin. When the discount is at or above the margin, no extra volume can recover it. That is what "priced below cost" means here.

**Assumption:** the verdict on the 7 misses uses a 1.5x sales uplift that I set. It is not measured. Change the assumption and those 7 can change. The 3 priced-below-cost verdicts do not depend on it.

## 4. The lowest-margin months are the heaviest-discount months (Verified pattern, Inference on cause)

- Gross margin was 19.0% overall (298,783,898 KES on 1,568,947,185 KES revenue). By month it ranged from 16.1% (August 2025) to 20.7%.
- Discounts ran 1.5% to 4.1% of list value in the months that had them. Ten months had none.
- The six lowest-margin months are the six heaviest-discount months.

**Inference:** discounting pulls margin down. Because I built drivers into the generated data, this may reflect my design and not real behaviour. Net margin after refunds was 295,197,282 KES. Refunds were 19,770,025 KES.

## 5. The cleaning was complete on what was tested (Verified, self-graded)

| Error type | Planted | Fixed correctly |
|---|---|---|
| Text date format | 166 | 100% |
| Duplicate customer | 90 | 100% |
| Mixed units | 19 | 100% |
| Name variant | 15 | 100% |
| Near-duplicate product | 8 | 100% |
| **Total** | **298** | **all fixed** |

- The scoring caught a real defect in the name rule (7 of 15 restored wrongly). It was fixed in script `08c2`, and the history stays visible.
- 5 of the 10 catalogued error types were never planted: bad quantity, missing cost, orphan product, payment label variant and price typo. They show as "not planted", not as passed.

---

## Limits that apply to every finding above

1. **Synthetic data.** Nothing here describes a real business.
2. **Self-graded cleaning.** The same author wrote the errors and the rules, so a full score shows the rules fit the planted patterns, not patterns nobody planted.
3. **Assumption-built results.** Promotion verdicts use the 1.5x uplift. Category margins echo the assumptions used to generate the data.
4. **Supplier lead times look generator-set (Inference).** Supplier averages are exact multiples of 7 days (for example 70, 56, 14, 7).
5. **Costing method.** Costs use last landed cost at the sale date. Another method would change margins.
6. **Report pages 2 to 4 and the saved report file** were checked by the report builder. The analyst did not see the final file.
