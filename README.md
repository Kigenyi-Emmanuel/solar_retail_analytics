# Solar Retail Analytics

An end-to-end analytics pipeline for a solar-equipment retailer, built on **synthetic data**: raw data with deliberate quality errors is cleaned in a staging layer, validated in a core layer, reshaped into a star schema, analysed in SQL views and presented in Power BI.

> **This is a case study, not a report about a real company.** The retailer is modelled on publicly visible features of a solar-equipment business. It is not affiliated with, endorsed by or based on data from any company. All business data (products, customers, sales, stock, purchases) is synthetic. Results show a method, not facts about any real business.

## Business question

Which items earn money after discounts and landed cost, and which tie up cash in stock?

This is a hypothesis built from public information about the sector. It has not been validated with any retailer.

## What the pipeline demonstrates

| Layer (schema) | Purpose |
|---|---|
| `raw` | Source-style tables. Every business column is text, so errors can be stored as they arrive. |
| `staging` | Cleaning rules, a log of what each rule changed, rejects, and typed, de-duplicated tables. |
| `core` | Validated business tables with enforced keys, lookups and the assumptions register. |
| `mart` | Star schema (7 dimensions, 4 fact tables) for Power BI. |
| `analysis` | Business-question views and the cleaning scorecard. |
| `answer_key` | The clean truth and a log of every planted error. Cleaning code never reads it; it is used only to score the cleaning. |

**Data cleaning.** Errors are planted in the master data only (customers, products, suppliers, promotions): duplicate records, mixed date formats, name case variants and mixed units. The staging layer fixes them with logged rules. A separate stage scores the result against the answer key: every planted error is compared with what staging produced, and changes made to data that was already correct are counted too.

**Honest limits of the scoring.** The same author wrote the errors and the cleaning rules, so a full score shows the rules work on these error patterns, not on patterns nobody planted. Five of the ten catalogued error types were not planted (the transaction tables were generated clean) and are reported as "not tested", not as passed. During development the scoring caught a real defect in the name rule (7 of 15 planted name errors restored incorrectly); the fix is script `08c2`, kept as a separate file so the history stays visible.

**Analysis.** Four report pages: cash trapped in stock (cover bands, stock-out risk), promotion results (discount cost against the extra volume needed to break even), the monthly trend, and the cleaning scorecard. Promotions priced at or above their margin are flagged "priced below cost". Each stock product is also tagged `product_age_group` ("New (under 3 months)" or "Established"), because products launched in the latest month carry launch stock that would otherwise inflate the "slow stock" figure; the Page 1 slicer separates them. Because the data is synthetic and several drivers are built in, the numbers are illustrative.

## Repository layout

```
.
├── README.md
├── sql/        Numbered scripts, run in order
├── docs/       Power BI build spec, as-built note, assumptions register export
└── powerbi/    Report page images
```

## How to run

Prerequisite: PostgreSQL and a SQL client such as pgAdmin or psql.

1. Run `sql/01a_create_database.sql` while connected to the default `postgres` database.
2. Connect to the new `solar_retail_analytics` database.
3. Run the remaining scripts in numeric order (`01b`, `02a`, `02b`, ... `12b`). Where a number has more than one script, run them in suffix order. One trap: file sorting puts `08c2` before `08c_`, but `08c_staging_products.sql` must run first, then `08c2_fix_product_names.sql`, then `08d`, then `08e`.
4. `07c0_reset_simulation.sql` is a reset script for the stock simulation and is only run if you need to rebuild it. It is not part of a normal run.

Each script ends with checks that return PASS, FAIL or INFO. A script is complete when all of its checks pass; INFO rows report a number and are not tested.

Re-running: the scripts do not duplicate or overwrite data (inserts skip rows that already exist), but they do not refresh rows already loaded, so rebuild from `01a` after changing an upstream layer. Checks that count the whole assumptions register (in `01b`, `02a`, `04a`, `05a` and the `06` and `07` scripts) are correct only at the point in the sequence where the script first runs. Re-running an early script on a finished database will show FAIL on those counts even though nothing is wrong. Run the scripts once, in order, on a fresh database.

## Data sources and privacy

- **Business data is synthetic.** Customer records are fictional and carry placeholder phone numbers. The customer dimension in the mart carries no names or phone numbers (data minimisation). The project is designed with the Kenya Data Protection Act, 2019 in mind.
- **Exchange rates** are the only real data: a public daily USD/KES series from the Central Bank of Kenya, loaded as supplied (`source_batch = 'cbk_file_v1'`). The author has **not verified the bank's reuse terms**; check them before reusing or redistributing the series.
- **Every invented number** is recorded in `core.assumptions_register` with its basis: `verified_public`, `user_provided`, `inference`, `assumption` or `unknown`. Figures read from public pages are given as rounded values and the source is not named. A CSV export is in `docs/`.

## Power BI

`docs/powerbi_build_spec.md` specifies the model, the DAX measures, four report pages and a table that reconciles every measure to a SQL number. `docs/powerbi_as_built.md` records what was actually built: the model and its traps, the business rules, the reconciled headline figures and the limits. Page images are in `powerbi/`. The `.pbix` file itself is not published.

## Progress

- [x] Stages 1 to 5: database, schemas, assumptions register, lookups, answer-key schema, raw tables, product master
- [x] Stages 6 and 7: exchange rates, suppliers, customers, promotions, products; demand, stock simulation, sales, returns
- [x] Stage 8: staging (customers, products, transactions) and scoring against the answer key
- [x] Stage 9: core layer
- [x] Stage 10: star-schema mart
- [x] Stage 11: analysis views
- [x] Stage 12: register generalised for publication, register export
- [x] Power BI report built from the spec and reconciled (4 pages)
- [x] As-built note written
- [ ] Assumptions register CSV added to `docs/`
- [ ] Page images added to `powerbi/`

## Tools

PostgreSQL, SQL, Power BI, Git and GitHub, AI assistance.
