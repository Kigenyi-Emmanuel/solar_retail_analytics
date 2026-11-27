-- ============================================================
-- Stage 2a: Assumptions register proposals
-- Run while connected to the "solar_retail_analytics" database,
-- after Stage 1b has passed.
-- Adds 67 proposed rows to core.assumptions_register.
-- Safe to run more than once: duplicates are skipped.
--
-- Basis values:
--   verified_public : observed on the public online catalogue
--   inference       : derived from verified facts
--   assumption      : chosen for the synthetic case study
--   unknown         : not available; no value assumed
-- ============================================================

INSERT INTO core.assumptions_register
    (area, assumption, proposed_value, basis, source_note)
VALUES
-- ---------- Catalogue structure ----------
('catalogue','Total product listings in the public online catalogue','190','verified_public','Shop page product count, November 2026'),
('catalogue','Inverter listings','51','verified_public','Inverters category count'),
('catalogue','Accessory listings','66','verified_public','Accessories category count'),
('catalogue','Solar panel listings','19','verified_public','Solar panels category count'),
('catalogue','Battery listings','9','verified_public','Batteries category count'),
('catalogue','Solar light listings','6','verified_public','Solar lights category count'),
('catalogue','Listings in all other categories (controllers, heaters, mounting, cables, pumps)','39','inference','Total minus the five counted categories; categories may overlap'),
('catalogue','Distinct brand or series names across panels, batteries and inverters','19','verified_public','Panels 4, batteries 4, inverters 11'),
('catalogue','Share of read listings that show an online price','47 percent (47 of 100 listings read)','verified_public','Panels 5 of 19, batteries 4 of 9, inverters 33 of 36, accessories 5 of 36; sample only'),
('catalogue','Products are introduced in batches','4 introduction batches across the history window','inference','Newest listings sorted by date cluster into two visible batches'),

-- ---------- Price bands (KES, list price) ----------
('pricing','Solar panel list price band per panel','18000-25000','verified_public','Five priced panel listings'),
('pricing','Battery list price band','17000-209000','verified_public','Four priced battery listings'),
('pricing','Inverter list price band','32500-432000','verified_public','Thirty-three priced inverter listings'),
('pricing','Priced accessory band (distribution enclosures)','1680-7200','verified_public','Five priced enclosure listings'),
('pricing','Unpriced accessory band (breakers, fuses, surge protectors, combiner boxes)','800-40000','assumption','No public price; range chosen for the case study'),
('pricing','Solar light list price band','6000-8000','verified_public','Priced street and flood light listings'),
('pricing','Small mounting part list price band','250-300','verified_public','Clamps, splice kits and brackets'),
('pricing','PV cable 100 m reel list price','15000','verified_public','PV cable category'),
('pricing','Water heater, charge controller and pump price bands','Not captured','unknown','Pages not read; ranges to be proposed separately'),

-- ---------- Time, channels, payments ----------
('time','History window','1 Nov 2024 to 31 Oct 2026 (24 months)','assumption','Long enough to show two yearly cycles'),
('time','Shop sales occur Monday to Friday, 08:00 to 17:00','weekdays only, within opening hours','verified_public','Opening hours listed on the public site'),
('time','Online sales can occur on any day and time','any day, any time','assumption','Online cart has no stated hours'),
('channels','Share of sales orders by channel','shop 70 percent, online 30 percent','assumption','Real split unknown'),
('payments','Payment method mix (percent of orders)','M-Pesa 55, bank or PesaLink 20, cash 15, Airtel Money 10','assumption','Real mix unknown'),
('payments','Cash payments occur only for shop sales','cash is shop-only','assumption','Design rule'),

-- ---------- Volumes and customers ----------
('volume','Sales orders over the window','8000','assumption','About 15 orders per trading day; adjustable'),
('volume','Average lines per sales order','2.2 (range 1 to 8)','assumption','Typical mixed retail basket'),
('volume','Customers','3000','assumption','Real count unknown'),
('customers','Customer type mix (percent)','walk-in 45, registered individual 20, installer or contractor 25, business or institution 10','assumption','Real mix unknown'),
('customers','Customer records contain only fictional data','fictional names; phone numbers in an invalid, non-routable pattern','assumption','Design rule for data protection'),

-- ---------- Suppliers and purchasing ----------
('suppliers','Number of suppliers','12 (9 import, 3 local)','assumption','Real supplier base unknown'),
('purchasing','Import lead time from order to receipt','30 to 75 days','assumption','Not verified'),
('purchasing','Local supplier lead time','3 to 14 days','assumption','Not verified'),
('purchasing','Cost currency','US dollars for import lines, shillings for local lines','assumption','Industry imports are widely dollar-priced; not verified for this business'),
('purchasing','Freight as a share of invoice value for imports','4 to 8 percent','assumption','Not verified'),
('purchasing','Duty and clearing as a share of invoice value for imports','8 to 20 percent, varies by product','assumption','Not verified; tax treatment varies by product and has changed over time'),
('fx','Exchange rate series','Daily shillings per US dollar from the central bank published history','unknown','Not yet sourced; no values assumed until loaded'),

-- ---------- Margin ----------
('margin','Gross margin before discount by category (percent of list price)','panels 12-18, batteries 15-25, inverters 14-22, accessories 25-40, lights 20-30','assumption','Drawn at random within range per product; no planted outliers'),
('margin','Cost method used for margin','Average landed cost in shillings at time of sale','assumption','Analytical convention'),

-- ---------- Promotions and discounts ----------
('promotions','Promotion discount rates','10 to 40 percent','verified_public','Homepage banners; item-level application not verified'),
('promotions','Promotion campaigns over the window','10','assumption','Real frequency unknown'),
('promotions','Share of sales lines sold under a promotion','12 percent','assumption','Real share unknown'),
('promotions','Markdown visible through the sale-price field on listings','under 1 percent','verified_public','Four enclosure listings'),

-- ---------- Returns ----------
('returns','Return rate (share of sold lines)','1.5 percent','assumption','Not verified'),
('returns','Warranty claim rate (share of sold lines)','0.8 percent','assumption','Not verified'),

-- ---------- Stock ----------
('stock','Opening stock at the start of the window','Set to cover 60 days of expected demand per item','assumption','Starting point only'),
('stock','Stock movement reasons','received, sold, returned, written off, adjusted','assumption','Standard stock ledger design'),
('stock','Write-offs and adjustments','under 1 percent of units','assumption','Not verified'),

-- ---------- Analytical definitions ----------
('definitions','Days of stock','On-hand units divided by average daily units sold in the prior 90 days','assumption','Analytical convention'),
('definitions','Slow-moving item','Stock on hand and no sale in the last 90 days','assumption','Analytical convention'),
('definitions','Dead stock item','Stock on hand and no sale in the last 180 days','assumption','Analytical convention'),
('definitions','Stock-out','Zero stock on hand for an item that sold in the prior 90 days','assumption','Analytical convention'),
('definitions','Contribution margin','Net sales after discount and returns, minus landed cost of units sold','assumption','Analytical convention'),
('definitions','Payment channel fees','Excluded from margin','unknown','No verified fee data'),

-- ---------- Demand shape ----------
('demand','Monthly demand pattern','Flat trend with a random monthly factor between 0.85 and 1.15; no planted peaks','assumption','Avoids a rigged seasonal story'),
('demand','Item sales concentration','Long-tail pattern: a minority of items carry most units','assumption','Common in retail. Findings that follow from this rule must be described as method demonstrations, not discoveries'),

-- ---------- Planted data-quality errors (raw layer) ----------
('quality','Product name variants (spelling, spacing, case)','8 percent of products','assumption','Cleaning demonstration'),
('quality','Near-duplicate product records','4 percent of products','assumption','Cleaning demonstration'),
('quality','Duplicate customer records','3 percent of customers','assumption','Cleaning demonstration'),
('quality','Missing purchase cost values','2 percent of purchase lines','assumption','Cleaning demonstration'),
('quality','Dates stored as text in mixed formats','5 percent of date values','assumption','Cleaning demonstration'),
('quality','Mixed units in product specifications (W and kW, Ah and kAh)','10 percent of specification values','assumption','Cleaning demonstration'),
('quality','Payment method label variants','Each method has 3 to 4 spellings','assumption','Cleaning demonstration'),
('quality','Sales lines referencing a missing product','0.5 percent of lines','assumption','Cleaning demonstration'),
('quality','Negative or zero quantities in sales lines','0.3 percent of lines','assumption','Cleaning demonstration'),
('quality','Price typos (an extra or missing zero)','0.2 percent of sales lines','assumption','Cleaning demonstration'),

-- ---------- Method ----------
('method','Repeatable generation','Fixed random seed set at the start of each generation script','assumption','Allows the same data to be rebuilt')
ON CONFLICT (area, assumption) DO NOTHING;

-- ------------------------------------------------------------
-- Stage 2a checks (expected: 6 rows, all PASS)
-- ------------------------------------------------------------
SELECT 'total register rows' AS check_name, COUNT(*) AS result,
       CASE WHEN COUNT(*) = 74 THEN 'PASS' ELSE 'FAIL' END AS status
FROM core.assumptions_register
UNION ALL
SELECT 'verified_public rows', COUNT(*),
       CASE WHEN COUNT(*) = 22 THEN 'PASS' ELSE 'FAIL' END
FROM core.assumptions_register WHERE basis = 'verified_public'
UNION ALL
SELECT 'user_provided rows', COUNT(*),
       CASE WHEN COUNT(*) = 2 THEN 'PASS' ELSE 'FAIL' END
FROM core.assumptions_register WHERE basis = 'user_provided'
UNION ALL
SELECT 'inference rows', COUNT(*),
       CASE WHEN COUNT(*) = 3 THEN 'PASS' ELSE 'FAIL' END
FROM core.assumptions_register WHERE basis = 'inference'
UNION ALL
SELECT 'assumption rows', COUNT(*),
       CASE WHEN COUNT(*) = 44 THEN 'PASS' ELSE 'FAIL' END
FROM core.assumptions_register WHERE basis = 'assumption'
UNION ALL
SELECT 'unknown rows', COUNT(*),
       CASE WHEN COUNT(*) = 3 THEN 'PASS' ELSE 'FAIL' END
FROM core.assumptions_register WHERE basis = 'unknown';
