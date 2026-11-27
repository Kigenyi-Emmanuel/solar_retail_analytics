-- ============================================================
-- Stage 2b: Accept reviewed assumptions
-- Run while connected to the "solar_retail_analytics" database,
-- only after the proposals from Stage 2a have been reviewed.
--
-- Target:  core.assumptions_register only.
-- Effect:  sets status = 'accepted' for every row that is still
--          'proposed' and whose basis is not 'unknown'.
-- Rows with basis 'unknown' stay 'proposed' because they have no
-- value to accept yet.
-- Reversible: a row can be set back with
--   UPDATE core.assumptions_register SET status = 'proposed'
--   WHERE assumption_id = <id>;
-- ============================================================

-- 1. Preview: rows that will change (expected: 71)
SELECT COUNT(*) AS rows_to_accept
FROM core.assumptions_register
WHERE status = 'proposed'
  AND basis <> 'unknown';

-- 2. Rows that will stay open (expected: 3)
SELECT assumption_id, area, assumption
FROM core.assumptions_register
WHERE status = 'proposed'
  AND basis = 'unknown'
ORDER BY assumption_id;

-- 3. Accept
UPDATE core.assumptions_register
SET status = 'accepted'
WHERE status = 'proposed'
  AND basis <> 'unknown';

-- 4. Checks (expected: 2 rows, both PASS)
SELECT 'accepted rows' AS check_name, COUNT(*) AS result,
       CASE WHEN COUNT(*) = 71 THEN 'PASS' ELSE 'FAIL' END AS status
FROM core.assumptions_register
WHERE status = 'accepted'
UNION ALL
SELECT 'open unknown rows', COUNT(*),
       CASE WHEN COUNT(*) = 3 THEN 'PASS' ELSE 'FAIL' END
FROM core.assumptions_register
WHERE status = 'proposed' AND basis = 'unknown';
