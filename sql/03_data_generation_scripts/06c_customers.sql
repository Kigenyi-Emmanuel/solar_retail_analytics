-- ============================================================
-- Stage 6c: Customers
-- Run while connected to the "solar_retail_analytics" database,
-- after Stage 6b. Safe to run more than once.
--
-- 1. Builds 3000 fictional customers in answer_key.customers_truth.
-- 2. Copies them into raw.customers.
-- 3. Plants 90 duplicate customer records (3 percent of 3000).
-- 4. Plants date-format errors in 5 percent of raw created dates.
--
-- All names are fictional. Phone numbers use the invalid pattern
-- "+254 000 nnnnnn", which no real number can match.
-- ============================================================

-- ------------------------------------------------------------
-- 1. Truth table
-- ------------------------------------------------------------
CREATE TABLE IF NOT EXISTS answer_key.customers_truth (
    customer_code       TEXT PRIMARY KEY,
    customer_name       TEXT NOT NULL UNIQUE,
    customer_type_code  TEXT NOT NULL REFERENCES core.customer_types (customer_type_code),
    phone_text          TEXT NOT NULL,
    created_date        DATE NOT NULL
);

INSERT INTO answer_key.customers_truth
    (customer_code, customer_name, customer_type_code, phone_text, created_date)
WITH ranked AS (
    SELECT i, ROW_NUMBER() OVER (ORDER BY answer_key.pr('CTYPE-' || i), i) AS r
    FROM generate_series(1, 3000) AS i
),
typed AS (
    SELECT i,
           CASE WHEN r <= 1350 THEN 'WALKIN'
                WHEN r <= 1950 THEN 'REGIND'
                WHEN r <= 2700 THEN 'INSTALLER'
                ELSE 'BUSINESS' END AS ctype
    FROM ranked
),
numbered AS (
    SELECT i, ctype,
           ROW_NUMBER() OVER (PARTITION BY ctype ORDER BY i) AS k
    FROM typed
),
named AS (
    SELECT n.i, n.ctype, n.k,
           (CASE n.ctype
               WHEN 'WALKIN'    THEN ((n.k * 7919) % 41600)
               WHEN 'REGIND'    THEN (((1350 + n.k) * 7919) % 41600)
               WHEN 'INSTALLER' THEN ((n.k * 1009) % 5200)
               ELSE                  ((n.k * 1009) % 10400)
           END)::INT AS j
    FROM numbered n
)
SELECT 'C-' || LPAD(x.i::TEXT, 5, '0'),
       CASE x.ctype
           WHEN 'WALKIN' THEN
               (ARRAY['Grace','Peter','Mary','John','Faith','James','Esther','Joseph','Lucy','Samuel',
                      'Mercy','David','Joyce','Daniel','Ann','Paul','Rose','Francis','Jane','George',
                      'Beatrice','Stephen','Alice','Michael','Susan','Patrick','Caroline','Kevin','Nancy','Brian',
                      'Irene','Dennis','Purity','Victor','Christine','Martin','Winnie','Collins','Hellen','Eric'])[1 + (x.j % 40)]
               || ' ' || CHR(65 + (x.j / 1600)) || '. ' ||
               (ARRAY['Mwangi','Otieno','Kamau','Wanjiru','Odhiambo','Njoroge','Achieng','Kiplagat','Mutua','Wafula',
                      'Njeri','Kariuki','Omondi','Chebet','Maina','Akinyi','Kimani','Rotich','Muthoni','Ochieng',
                      'Barasa','Wambui','Karanja','Kiprop','Nyambura','Mukami','Ouma','Cheruiyot','Gitau','Atieno',
                      'Macharia','Waweru','Koech','Naliaka','Mburu','Langat','Wekesa','Jepkemboi','Kibet','Anyango'])[1 + ((x.j / 40) % 40)]
           WHEN 'REGIND' THEN
               (ARRAY['Grace','Peter','Mary','John','Faith','James','Esther','Joseph','Lucy','Samuel',
                      'Mercy','David','Joyce','Daniel','Ann','Paul','Rose','Francis','Jane','George',
                      'Beatrice','Stephen','Alice','Michael','Susan','Patrick','Caroline','Kevin','Nancy','Brian',
                      'Irene','Dennis','Purity','Victor','Christine','Martin','Winnie','Collins','Hellen','Eric'])[1 + (x.j % 40)]
               || ' ' || CHR(65 + (x.j / 1600)) || '. ' ||
               (ARRAY['Mwangi','Otieno','Kamau','Wanjiru','Odhiambo','Njoroge','Achieng','Kiplagat','Mutua','Wafula',
                      'Njeri','Kariuki','Omondi','Chebet','Maina','Akinyi','Kimani','Rotich','Muthoni','Ochieng',
                      'Barasa','Wambui','Karanja','Kiprop','Nyambura','Mukami','Ouma','Cheruiyot','Gitau','Atieno',
                      'Macharia','Waweru','Koech','Naliaka','Mburu','Langat','Wekesa','Jepkemboi','Kibet','Anyango'])[1 + ((x.j / 40) % 40)]
           WHEN 'INSTALLER' THEN
               CHR(65 + (x.j / 200)) || '. ' ||
               (ARRAY['Mwangi','Otieno','Kamau','Wanjiru','Odhiambo','Njoroge','Achieng','Kiplagat','Mutua','Wafula',
                      'Njeri','Kariuki','Omondi','Chebet','Maina','Akinyi','Kimani','Rotich','Muthoni','Ochieng',
                      'Barasa','Wambui','Karanja','Kiprop','Nyambura','Mukami','Ouma','Cheruiyot','Gitau','Atieno',
                      'Macharia','Waweru','Koech','Naliaka','Mburu','Langat','Wekesa','Jepkemboi','Kibet','Anyango'])[1 + ((x.j / 5) % 40)]
               || ' ' ||
               (ARRAY['Solar Installers','Electrical Works','Power Solutions','Energy Services','Solar Systems'])[1 + (x.j % 5)]
           ELSE
               CHR(65 + (x.j / 400)) || '. ' ||
               (ARRAY['Mwangi','Otieno','Kamau','Wanjiru','Odhiambo','Njoroge','Achieng','Kiplagat','Mutua','Wafula',
                      'Njeri','Kariuki','Omondi','Chebet','Maina','Akinyi','Kimani','Rotich','Muthoni','Ochieng',
                      'Barasa','Wambui','Karanja','Kiprop','Nyambura','Mukami','Ouma','Cheruiyot','Gitau','Atieno',
                      'Macharia','Waweru','Koech','Naliaka','Mburu','Langat','Wekesa','Jepkemboi','Kibet','Anyango'])[1 + ((x.j / 10) % 40)]
               || ' ' ||
               (ARRAY['Hardware','Lodge','Dairy','Farm','Clinic','Supermarket','Workshop','School','Hotel','Cooperative'])[1 + (x.j % 10)]
       END AS customer_name,
       x.ctype,
       '+254 000 ' || LPAD(FLOOR(answer_key.pr('PHONE-' || x.i) * 1000000)::INT::TEXT, 6, '0'),
       CASE WHEN answer_key.pr('CRE-A-' || x.i) < 0.4
            THEN DATE '2022-01-01' + FLOOR(answer_key.pr('CRE-B-' || x.i) * 1035)::INT
            ELSE DATE '2024-11-01' + FLOOR(answer_key.pr('CRE-C-' || x.i) * 730)::INT
       END
FROM named x
ON CONFLICT (customer_code) DO NOTHING;

-- ------------------------------------------------------------
-- 2. Raw copy (clean at this point)
-- ------------------------------------------------------------
INSERT INTO raw.customers
    (customer_code, customer_name, customer_type_label, phone_text, created_date_text)
SELECT t.customer_code, t.customer_name, ct.customer_type_name, t.phone_text, t.created_date::TEXT
FROM answer_key.customers_truth t
JOIN core.customer_types ct ON ct.customer_type_code = t.customer_type_code
WHERE NOT EXISTS (SELECT 1 FROM raw.customers)
ORDER BY t.customer_code;

-- ------------------------------------------------------------
-- 3 and 4. Plant errors (runs once)
-- ------------------------------------------------------------
DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM answer_key.planted_errors
                   WHERE raw_table = 'customers' AND error_type = 'duplicate_customer') THEN

        -- Duplicate customers: 3 percent of 3000 = 90 second records
        WITH chosen AS (
            SELECT t.customer_code AS canon, t.customer_name, t.customer_type_code,
                   t.phone_text, t.created_date,
                   ROW_NUMBER() OVER (ORDER BY answer_key.pr('DUPCUST-' || t.customer_code),
                                      t.customer_code) AS rn
            FROM answer_key.customers_truth t
        ),
        picked AS (
            SELECT * FROM chosen
            WHERE rn <= (SELECT ROUND(0.03 * COUNT(*))::INT FROM answer_key.customers_truth)
        ),
        ins AS (
            INSERT INTO raw.customers
                (customer_code, customer_name, customer_type_label, phone_text, created_date_text)
            SELECT 'C-' || LPAD((3000 + p.rn)::TEXT, 5, '0'),
                   CASE (p.rn % 3)
                       WHEN 0 THEN UPPER(p.customer_name)
                       WHEN 1 THEN REGEXP_REPLACE(p.customer_name, ' ', '  ')
                       ELSE        p.customer_name || ' '
                   END,
                   ct.customer_type_name, p.phone_text, p.created_date::TEXT
            FROM picked p
            JOIN core.customer_types ct ON ct.customer_type_code = p.customer_type_code
            RETURNING raw_row_id, customer_code
        )
        INSERT INTO answer_key.planted_errors
            (raw_table, raw_row_id, column_name, error_type, raw_value, correct_value)
        SELECT 'customers', ins.raw_row_id, 'customer_code', 'duplicate_customer',
               ins.customer_code, p.canon
        FROM ins
        JOIN picked p ON 'C-' || LPAD((3000 + p.rn)::TEXT, 5, '0') = ins.customer_code;

        -- Date-format errors: 5 percent of all raw created dates
        WITH ranked AS (
            SELECT raw_row_id, created_date_text AS correct_text,
                   ROW_NUMBER() OVER (ORDER BY answer_key.pr('DATEERR-customers-' || raw_row_id),
                                      raw_row_id) AS rn
            FROM raw.customers
        ),
        chosen AS (
            SELECT * FROM ranked
            WHERE rn <= (SELECT ROUND(0.05 * COUNT(*))::INT FROM raw.customers)
        ),
        upd AS (
            UPDATE raw.customers c
            SET created_date_text = answer_key.date_error_text(
                    ch.correct_text::DATE, 'DATEFMT-customers-' || c.raw_row_id)
            FROM chosen ch
            WHERE c.raw_row_id = ch.raw_row_id
            RETURNING c.raw_row_id, ch.correct_text, c.created_date_text AS bad_text
        )
        INSERT INTO answer_key.planted_errors
            (raw_table, raw_row_id, column_name, error_type, raw_value, correct_value)
        SELECT 'customers', raw_row_id, 'created_date_text', 'text_date_format',
               bad_text, correct_text
        FROM upd;
    END IF;
END $$;

-- ------------------------------------------------------------
-- 5. Stage 6c checks (expected: 12 rows, all PASS)
-- ------------------------------------------------------------
SELECT 'customers' AS check_name, COUNT(*) AS result,
       CASE WHEN COUNT(*) = 3000 THEN 'PASS' ELSE 'FAIL' END AS status
FROM answer_key.customers_truth
UNION ALL
SELECT 'customer types match the register mix', COUNT(*),
       CASE WHEN COUNT(*) = 4 THEN 'PASS' ELSE 'FAIL' END
FROM core.customer_types ct
WHERE (SELECT COUNT(*) FROM answer_key.customers_truth t
       WHERE t.customer_type_code = ct.customer_type_code)
      = ROUND(3000 * ct.default_mix_pct / 100)
UNION ALL
SELECT 'distinct customer names', COUNT(DISTINCT customer_name),
       CASE WHEN COUNT(DISTINCT customer_name) = 3000 THEN 'PASS' ELSE 'FAIL' END
FROM answer_key.customers_truth
UNION ALL
SELECT 'phone numbers outside the invalid pattern', COUNT(*),
       CASE WHEN COUNT(*) = 0 THEN 'PASS' ELSE 'FAIL' END
FROM answer_key.customers_truth WHERE phone_text NOT LIKE '+254 000 %'
UNION ALL
SELECT 'created dates outside 2022-01-01 to 2026-10-31', COUNT(*),
       CASE WHEN COUNT(*) = 0 THEN 'PASS' ELSE 'FAIL' END
FROM answer_key.customers_truth
WHERE created_date < DATE '2022-01-01' OR created_date > DATE '2026-10-31'
UNION ALL
SELECT 'customers created before the window (1050 to 1350)', COUNT(*),
       CASE WHEN COUNT(*) BETWEEN 1050 AND 1350 THEN 'PASS' ELSE 'FAIL' END
FROM answer_key.customers_truth WHERE created_date < DATE '2024-11-01'
UNION ALL
SELECT 'raw customers (3000 plus 90 duplicates)', COUNT(*),
       CASE WHEN COUNT(*) = 3090 THEN 'PASS' ELSE 'FAIL' END
FROM raw.customers
UNION ALL
SELECT 'duplicate customer errors logged', COUNT(*),
       CASE WHEN COUNT(*) = 90 THEN 'PASS' ELSE 'FAIL' END
FROM answer_key.planted_errors
WHERE raw_table = 'customers' AND error_type = 'duplicate_customer'
UNION ALL
SELECT 'duplicate canonical codes missing from truth', COUNT(*),
       CASE WHEN COUNT(*) = 0 THEN 'PASS' ELSE 'FAIL' END
FROM answer_key.planted_errors e
WHERE e.raw_table = 'customers' AND e.error_type = 'duplicate_customer'
  AND NOT EXISTS (SELECT 1 FROM answer_key.customers_truth t
                  WHERE t.customer_code = e.correct_value)
UNION ALL
SELECT 'customer date errors logged (5 percent of 3090)', COUNT(*),
       CASE WHEN COUNT(*) = 155 THEN 'PASS' ELSE 'FAIL' END
FROM answer_key.planted_errors
WHERE raw_table = 'customers' AND error_type = 'text_date_format'
UNION ALL
SELECT 'logged date errors equal to the correct value', COUNT(*),
       CASE WHEN COUNT(*) = 0 THEN 'PASS' ELSE 'FAIL' END
FROM answer_key.planted_errors
WHERE raw_table = 'customers' AND error_type = 'text_date_format'
  AND raw_value = correct_value
UNION ALL
SELECT 'raw dates in standard form', COUNT(*),
       CASE WHEN COUNT(*) = 2935 THEN 'PASS' ELSE 'FAIL' END
FROM raw.customers WHERE created_date_text ~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$';
