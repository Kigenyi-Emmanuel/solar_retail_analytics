-- ============================================================
-- Stage 8c2: Correct the product name standardiser (patch to Stage 8c)
-- Run while connected to the "solar_retail_analytics" database,
-- after Stage 8c and Stage 8d. Safe to run more than once.
--
-- Why this patch exists: Stage 8e scored the cleaning against the answer
-- key and found 7 of 15 planted name errors were not restored to the
-- correct name. The Stage 8c check only counted names that changed, not
-- names that changed correctly. Two causes:
--   1. A unit written directly after its number ("25kw") was not
--      recognised, because the unit rule only matched a standalone word.
--   2. Acronyms and camel-case words ("DC", "MPPT", "SmartSolar") cannot be
--      rebuilt by title case alone.
-- Fixes:
--   1. Split a token into number and unit, and restore the unit
--      (kw -> kW, kah -> kAh, ah -> Ah, ka -> kA, w -> W, a -> A, l -> L).
--   2. A vocabulary of the exact spellings found in product names that are
--      already mixed case in the raw layer. A fully upper or lower case name
--      is rebuilt token by token from that vocabulary; a token not in the
--      vocabulary falls back to title case.
-- The vocabulary reads raw.products only. It never reads answer_key.
-- Limit: a word that appears only in damaged names (never in a correctly
-- cased name) is not in the vocabulary and is title-cased.
--
-- Only product_name in staging.stg_products changes. Product codes, the
-- product map and every table loaded in Stage 8d are untouched. Matching of
-- near-duplicates compares lower-case words, so it is not affected.
-- ============================================================

-- ------------------------------------------------------------
-- 1. Vocabulary of known spellings, learned from mixed-case names
-- ------------------------------------------------------------
CREATE OR REPLACE VIEW staging.v_name_vocab AS
WITH toks AS (
    SELECT t.tok
    FROM raw.products r
    CROSS JOIN LATERAL unnest(regexp_split_to_array(BTRIM(r.product_name), '[[:space:]]+')) AS t(tok)
    WHERE r.product_name <> UPPER(r.product_name)
      AND r.product_name <> LOWER(r.product_name)
      AND t.tok ~ '[A-Za-z]'
),
counted AS (
    SELECT LOWER(tok) AS lower_token, tok, COUNT(*) AS n
    FROM toks
    GROUP BY LOWER(tok), tok
)
SELECT DISTINCT ON (lower_token) lower_token, tok AS std_token
FROM counted
ORDER BY lower_token, n DESC, tok;

-- ------------------------------------------------------------
-- 2. Corrected name standardiser
-- ------------------------------------------------------------
CREATE OR REPLACE FUNCTION staging.standardize_product_name(p_name TEXT)
RETURNS TEXT
LANGUAGE plpgsql
STABLE
AS $$
DECLARE
    collapsed TEXT;
    toks      TEXT[];
    i         INT;
    lt        TEXT;
    m         TEXT[];
    unit_fix  TEXT;
    std       TEXT;
    working   TEXT := '';
    b         RECORD;
BEGIN
    IF p_name IS NULL THEN
        RETURN NULL;
    END IF;
    collapsed := BTRIM(REGEXP_REPLACE(p_name, '[[:space:]]+', ' ', 'g'));
    IF collapsed = '' OR (collapsed <> UPPER(collapsed) AND collapsed <> LOWER(collapsed)) THEN
        RETURN collapsed;
    END IF;

    toks := string_to_array(collapsed, ' ');
    FOR i IN 1 .. array_length(toks, 1) LOOP
        lt := LOWER(toks[i]);
        std := NULL;
        m := regexp_match(lt, '^([0-9]+(?:\.[0-9]+)?)([a-z]+)$');
        IF m IS NOT NULL THEN
            unit_fix := CASE m[2]
                WHEN 'kah' THEN 'kAh' WHEN 'ah' THEN 'Ah' WHEN 'kw' THEN 'kW'
                WHEN 'ka'  THEN 'kA'  WHEN 'w'  THEN 'W'  WHEN 'a'  THEN 'A'
                WHEN 'l'   THEN 'L'
            END;
            IF unit_fix IS NOT NULL THEN
                std := m[1] || unit_fix;
            END IF;
        ELSE
            std := CASE lt
                WHEN 'kah' THEN 'kAh' WHEN 'ah' THEN 'Ah' WHEN 'kw' THEN 'kW'
                WHEN 'ka'  THEN 'kA'  WHEN 'w'  THEN 'W'  WHEN 'a'  THEN 'A'
                WHEN 'l'   THEN 'L'   WHEN 'mm2' THEN 'mm2'
            END;
        END IF;
        IF std IS NULL THEN
            SELECT v.std_token INTO std FROM staging.v_name_vocab v WHERE v.lower_token = lt;
        END IF;
        IF std IS NULL THEN
            std := INITCAP(lt);
        END IF;
        working := working || CASE WHEN i = 1 THEN '' ELSE ' ' END || std;
    END LOOP;

    -- Brand names are restored as whole phrases (covers multi-word brands)
    FOR b IN SELECT brand_name FROM core.brands ORDER BY LENGTH(brand_name) DESC LOOP
        working := REGEXP_REPLACE(working, '\m' || b.brand_name || '\M', b.brand_name, 'gi');
    END LOOP;
    RETURN working;
END;
$$;

-- ------------------------------------------------------------
-- 3. Re-apply to the staged products (names only)
-- ------------------------------------------------------------
UPDATE staging.stg_products s
SET product_name = staging.standardize_product_name(r.product_name)
FROM raw.products r
WHERE r.raw_row_id = s.raw_row_id
  AND s.product_name IS DISTINCT FROM staging.standardize_product_name(r.product_name);

-- ------------------------------------------------------------
-- 4. Stage 8c2 checks (expected: 4 rows; 3 PASS and 1 INFO)
--    The real test is Stage 8e: run it again, and the name_variant row
--    should now show 0 missed.
-- ------------------------------------------------------------
SELECT 'staged products (unchanged by this patch)' AS check_name, COUNT(*)::NUMERIC AS result,
       CASE WHEN COUNT(*) = 190 THEN 'PASS' ELSE 'FAIL' END AS status
FROM staging.stg_products
UNION ALL
SELECT 'staged names that differ from the standardiser output', COUNT(*),
       CASE WHEN COUNT(*) = 0 THEN 'PASS' ELSE 'FAIL' END
FROM staging.stg_products s
JOIN raw.products r ON r.raw_row_id = s.raw_row_id
WHERE s.product_name IS DISTINCT FROM staging.standardize_product_name(r.product_name)
UNION ALL
SELECT 'staged names with a lower-case unit glued to a number', COUNT(*),
       CASE WHEN COUNT(*) = 0 THEN 'PASS' ELSE 'FAIL' END
FROM staging.stg_products
WHERE product_name ~ '[0-9](kw|kah|ah|ka)( |$)'
UNION ALL
SELECT 'spellings in the vocabulary', COUNT(*), 'INFO'
FROM staging.v_name_vocab;
