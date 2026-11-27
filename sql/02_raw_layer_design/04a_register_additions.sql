-- ============================================================
-- Stage 4a: Assumptions register additions
-- Run while connected to the "solar_retail_analytics" database.
-- Adds 6 proposed rows: five scope rules and one error rate that the
-- raw-layer design needs. Safe to run more than once.
-- ============================================================

INSERT INTO core.assumptions_register
    (area, assumption, proposed_value, basis, source_note)
VALUES
('quality','Share of sales orders with a non-standard payment label',
 '30 percent of sales orders','assumption',
 'Cleaning demonstration; extends the payment label variant rule'),
('scope','Payment method is recorded on the sales order; there is no separate payments table',
 'payment method on the sales order header','assumption',
 'Design rule; payment timing is outside this case study'),
('scope','Opening stock is recorded in its own table with a unit cost per item',
 'opening stock table with unit cost','assumption',
 'Design rule; needed to calculate margin on opening stock'),
('scope','Returns and warranty claims share one table distinguished by claim type',
 'one returns table','assumption','Design rule'),
('scope','Calendar dimension is generated in the mart and not loaded as raw data',
 'generated in the mart','assumption','Design rule'),
('scope','Planted errors are logged in a separate answer-key schema that cleaning code must not read',
 'answer_key schema','assumption','Design rule; keeps validation honest')
ON CONFLICT (area, assumption) DO NOTHING;

-- The new rows stay 'proposed' until reviewed. After review, they can be
-- accepted with this statement (target: core.assumptions_register only):
--
-- UPDATE core.assumptions_register
-- SET status = 'accepted'
-- WHERE status = 'proposed' AND basis <> 'unknown';

-- ------------------------------------------------------------
-- Stage 4a checks (expected: 3 rows, all PASS)
-- ------------------------------------------------------------
SELECT 'total register rows' AS check_name, COUNT(*) AS result,
       CASE WHEN COUNT(*) = 80 THEN 'PASS' ELSE 'FAIL' END AS status
FROM core.assumptions_register
UNION ALL
SELECT 'assumption rows', COUNT(*),
       CASE WHEN COUNT(*) = 50 THEN 'PASS' ELSE 'FAIL' END
FROM core.assumptions_register WHERE basis = 'assumption'
UNION ALL
SELECT 'scope rows', COUNT(*),
       CASE WHEN COUNT(*) = 5 THEN 'PASS' ELSE 'FAIL' END
FROM core.assumptions_register WHERE area = 'scope';
