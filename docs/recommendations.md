# Recommendations for the business

These recommendations follow from the findings in `findings.md`. The data is synthetic, so treat each one as a **hypothesis to confirm with the retailer's real records**, not as an instruction. Each recommendation says what the data showed, what to do, how to check it, and what would change the advice.

## Summary

| Priority | Recommendation | Rests on |
|---|---|---|
| 1 | Stop selling at or below cost: put a price floor on promotions | 3 of 10 promotions priced at or above margin; 109 lines below cost (verified) |
| 2 | Fix the products that are running short | 53 of 190 products under 1 month of cover, 8 out of stock (verified) |
| 3 | Measure promotion results from real sales before running more | 0 of 10 promotions reached break-even, using an assumed 1.5x uplift (verified result, assumed input) |
| 4 | Watch margin against discount month by month | The six lowest-margin months were the six heaviest-discount months (verified pattern, inferred cause) |
| 5 | Report launch stock apart from slow stock, and review stock cover monthly | About two thirds of stock above 6 months of cover came from 14 new products (verified) |
| 6 | Check supplier lead times against real receipts | Lead-time averages are exact multiples of 7 days, which looks generator-set (inference) |

---

## 1. Put a price floor on promotions

**What the data showed:** 3 of the 10 promotions (P01, P06, P10) had a discount at or above the product margin. One example is a 40% discount on a 26.5% margin. These three account for all 109 sales lines sold below cost. At or below cost, no amount of extra volume recovers the discount.

**Recommendation:** before any promotion launches, compare its discount with the margin of every product in it. Do not approve a discount that reaches the margin. Where a deeper discount is a deliberate choice (clearing old stock, for example), record it as a loss-leader decision with a named approver.

**How to check it:** run the check on the next planned promotion list, and review the products where the discount comes within a few points of the margin.

**What would change this advice:** a clear business reason for selling below cost on specific lines, such as clearance of stock that would otherwise be written off.

## 2. Fix the products that are running short

**What the data showed:** 53 of 190 products have under 1 month of cover, and 8 of those are out of stock. 2 products are flagged at stock-out risk. 104 purchase lines are still open.

**Recommendation:** review the 8 out-of-stock products first, then the rest of the 53. For each, check whether an order is already open and when it should arrive. Where the lead time is longer than the cover, reorder now. Set a reorder point per product from its 3-month average sales and its supplier lead time.

**How to check it:** compare the margin lost on sales that could not be made with the cost of holding extra stock. The data cannot show lost sales, so the retailer would need to supply them.

**What would change this advice:** if the short products are discontinued or seasonal, running short is intended.

## 3. Measure promotion results from real sales before running more

**What the data showed:** none of the 10 promotions earned back its discount. The 10 cost 14,405,095 KES (0.9% of list value). 7 missed break-even and 3 were priced below cost. The 7 misses use an assumed 1.5x sales uplift. The 3 below-cost results do not depend on that assumption.

**Recommendation:** for each promotion, record the dates, products, discount and expected uplift beforehand. Afterwards, compare units sold with a matching period without a promotion, and work out the uplift actually achieved. Compare it with the break-even uplift: discount ÷ (margin − discount).

**How to check it:** a single promotion run this way is enough to test the 1.5x assumption.

**What would change this advice:** if real uplift is well above 1.5x for some product types, those promotions may pay off and the verdict for them would reverse.

## 4. Watch margin against discount month by month

**What the data showed:** gross margin was 19.0% overall and ranged from 16.1% to 20.7% by month. The six lowest-margin months were the six heaviest-discount months. Discounts ran 1.5% to 4.1% of list value in the months that had them, and ten months had none.

**Recommendation:** add gross margin and discount as a share of list value to the monthly management report, side by side. Set a discount ceiling for the month and review any month that breaks it.

**How to check it:** see whether margin recovers in months without discounts after allowing for product mix. The data was generated with discount effects built in, so this is a pattern to confirm, not a proven cause.

**What would change this advice:** if product mix, not discounts, explains the low months, the ceiling would target the wrong thing.

## 5. Report launch stock apart from slow stock, and review stock cover monthly

**What the data showed:** 15,951,712 KES of stock sits above 6 months of sales cover (9.6% of stock value). 10,441,400 KES of that comes from 14 products launched in the latest month. Established products hold 5,510,312 KES above cover (4.3% of their stock value). The share changes by month.

**Recommendation:** separate new products (under 3 months of history) from established ones in every stock report, so launch stock is not mistaken for slow stock. Review months of cover each month, and act on established products first.

**How to check it:** re-run the report after 3 months, when the new products have sales history, and see how much of the 10.4M has moved.

**What would change this advice:** if established products hold much more above-cover stock in the retailer's real data, the focus shifts to clearing them.

## 6. Check supplier lead times against real receipts

**What the data showed:** supplier average lead times are whole weeks (for example 70, 56, 14 and 7 days). That looks generator-set and is an inference.

**Recommendation:** compare order date with received date on the real purchase records and use the observed lead times in the reorder points from recommendation 2.

**How to check it:** calculate lead time per supplier from at least a year of real receipts.

**What would change this advice:** if real lead times are close to what is currently assumed, no change is needed.

---

## What the retailer would need to supply

To confirm any of the above: transaction lines for at least 24 months, purchase and landed-cost history, month-end stock counts, and promotion terms with dates.

## What would make this ongoing

Two reports would carry most of the value: a **monthly stock cover report** (recommendations 2, 5 and 6) and a **promotion scorecard** that compares each promotion's break-even with its actual result (recommendations 1, 3 and 4). Both already exist in this project as report pages and could be refreshed on real data.
