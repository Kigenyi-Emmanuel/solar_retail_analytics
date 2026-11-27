-- ============================================================
-- Stage 1b: Pipeline schemas and assumptions register
-- Run while connected to the "solar_retail_analytics" database.
-- Safe to run more than once: it creates objects only if missing
-- and does not duplicate seed rows.
-- ============================================================

-- ------------------------------------------------------------
-- 1. Pipeline layers
-- ------------------------------------------------------------
CREATE SCHEMA IF NOT EXISTS raw;       -- synthetic data as loaded, with planted errors
CREATE SCHEMA IF NOT EXISTS staging;   -- cleaning area, rule catalogue and logs
CREATE SCHEMA IF NOT EXISTS core;      -- validated business tables
CREATE SCHEMA IF NOT EXISTS mart;      -- star schema for Power BI
CREATE SCHEMA IF NOT EXISTS analysis;  -- business-question views

-- ------------------------------------------------------------
-- 2. Assumptions register
-- Every invented number or rule is recorded here with its basis.
-- ------------------------------------------------------------
CREATE TABLE IF NOT EXISTS core.assumptions_register (
    assumption_id   SERIAL PRIMARY KEY,
    area            TEXT NOT NULL,
    assumption      TEXT NOT NULL,
    proposed_value  TEXT,
    basis           TEXT NOT NULL
                    CHECK (basis IN ('verified_public', 'user_provided',
                                     'inference', 'assumption', 'unknown')),
    source_note     TEXT,
    status          TEXT NOT NULL DEFAULT 'proposed'
                    CHECK (status IN ('proposed', 'accepted', 'rejected')),
    created_at      TIMESTAMP NOT NULL DEFAULT now(),
    CONSTRAINT uq_assumption UNIQUE (area, assumption)
);

-- ------------------------------------------------------------
-- 3. Seed rows
-- Only facts supported by public information or by project decisions.
-- ------------------------------------------------------------
INSERT INTO core.assumptions_register
    (area, assumption, proposed_value, basis, source_note)
VALUES
    ('company',  'Business is a solar products retailer',
     'Retail and supply of solar equipment', 'verified_public',
     'Company website, homepage'),
    ('company',  'Single physical shop, Monday to Friday, 08:00-17:00',
     '1 shop', 'verified_public', 'Company website'),
    ('channels', 'Sales happen in the shop and online',
     'shop, online', 'verified_public',
     'Website has an online cart and account login'),
    ('payments', 'Payment methods in use',
     'M-Pesa, Airtel Money, bank (KCB), PesaLink, cash', 'inference',
     'First four listed on the website; cash is assumed'),
    ('products', 'Product categories',
     'panels, batteries, inverters, charge controllers, water heaters, lights, accessories',
     'verified_public', 'Company website'),
    ('data',     'All data is synthetic; no real company data is used',
     'synthetic only', 'user_provided', 'Project decision'),
    ('privacy',  'Public project name is anonymised; real name is not published',
     'anonymised name', 'user_provided', 'Project decision')
ON CONFLICT (area, assumption) DO NOTHING;

-- ------------------------------------------------------------
-- 4. Stage 1 checks (expected: 3 rows, all PASS)
-- ------------------------------------------------------------
SELECT 'schemas created' AS check_name,
       COUNT(*)          AS result,
       CASE WHEN COUNT(*) = 5 THEN 'PASS' ELSE 'FAIL' END AS status
FROM information_schema.schemata
WHERE schema_name IN ('raw', 'staging', 'core', 'mart', 'analysis')
UNION ALL
SELECT 'assumptions table exists',
       COUNT(*),
       CASE WHEN COUNT(*) = 1 THEN 'PASS' ELSE 'FAIL' END
FROM information_schema.tables
WHERE table_schema = 'core' AND table_name = 'assumptions_register'
UNION ALL
SELECT 'seed assumption rows',
       COUNT(*),
       CASE WHEN COUNT(*) = 7 THEN 'PASS' ELSE 'FAIL' END
FROM core.assumptions_register;
