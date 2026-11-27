-- ============================================================
-- Stage 8d: Staging of the seven transaction tables
-- Run while connected to the "solar_retail_analytics" database,
-- after Stage 8c. Safe to run more than once.
--
-- Tables: opening_stock, purchase_orders, purchase_order_lines,
--         sales_orders, sales_order_lines, returns, stock_movements.
--
-- Scope (as agreed): convert text to proper types and validate. Nothing
-- is invented, merged away or recalculated here.
--   * Product codes are joined through staging.product_map and customer
--     codes through staging.customer_map, so every row points at its
--     master record. The original (raw) code is kept in a raw_* column
--     as lineage.
--   * A row that fails validation is written to staging.rejects with a
--     reason and is not loaded.
--   * Each table has one view that holds the typing and validation logic
--     once (column reject_reason is NULL when the row is valid). The
--     reject insert and the load both read that view.
-- The answer key is not read here.
--
-- Data window: sales orders, returns and stock movements must fall
-- between 2024-11-01 and 2026-10-31 (the window the data was built for).
-- Purchase orders are not date-limited, because the first order is
-- placed in the week before the window opens.
-- Percentages (discount, freight, duty) are stored as percent, 0 to 100.
-- ============================================================

-- ------------------------------------------------------------
-- 1. Rules
-- ------------------------------------------------------------
INSERT INTO staging.cleaning_rules (rule_id, raw_table, rule_type, description) VALUES
('OPS-01', 'opening_stock',        'convert', 'Convert opening stock text to dates, whole numbers and amounts; point the product code at its master record'),
('OPS-02', 'opening_stock',        'reject',  'Reject rows with an unknown product, unreadable date, negative or unreadable quantity, or non-positive cost'),
('PO-01',  'purchase_orders',      'convert', 'Convert purchase order header text to dates and a rate; map the currency'),
('PO-02',  'purchase_orders',      'reject',  'Reject orders with an unstaged supplier, unreadable date, unknown currency, non-positive rate, or receipt before order'),
('POL-01', 'purchase_order_lines', 'convert', 'Convert purchase order line text to numbers; point the product code at its master record'),
('POL-02', 'purchase_order_lines', 'reject',  'Reject lines with no staged order, unknown product, or unreadable or out-of-range quantity, cost, freight or duty'),
('SO-01',  'sales_orders',         'convert', 'Convert the order timestamp; map channel and payment labels to codes; point the customer at its master record'),
('SO-02',  'sales_orders',         'reject',  'Reject orders with an unreadable timestamp, date outside the window, unknown channel, payment or customer, or a cash payment on an online order'),
('SOL-01', 'sales_order_lines',    'convert', 'Convert sales line text to numbers; point the product code at its master record'),
('SOL-02', 'sales_order_lines',    'reject',  'Reject lines with no staged order, unknown product or promotion, unreadable numbers, or a net price that does not equal list price less discount'),
('RET-01', 'returns',              'convert', 'Convert return text to a date, quantity and amount'),
('RET-02', 'returns',              'reject',  'Reject returns with no staged sales line, date outside the window or before the sale, quantity above the quantity sold, or a refund that is not quantity times net price'),
('STM-01', 'stock_movements',      'convert', 'Convert movement text to a date and signed quantity; map the reason to its code; point the product at its master record'),
('STM-02', 'stock_movements',      'reject',  'Reject movements with an unknown product or reason, date outside the window, zero quantity, or a quantity sign that does not match the reason')
ON CONFLICT (rule_id) DO NOTHING;

-- ------------------------------------------------------------
-- 2. Timestamp reader (the date reader from 8a handles dates).
--    Reads yyyy-mm-dd hh24:mi:ss; a date on its own is read as midnight.
--    Unreadable text gives NULL.
-- ------------------------------------------------------------
CREATE OR REPLACE FUNCTION staging.parse_timestamp(t TEXT)
RETURNS TIMESTAMP
LANGUAGE plpgsql
STABLE
AS $$
BEGIN
    IF t IS NULL THEN
        RETURN NULL;
    END IF;
    IF t ~ '^[0-9]{4}-[0-9]{2}-[0-9]{2} [0-9]{2}:[0-9]{2}:[0-9]{2}$' THEN
        RETURN to_timestamp(t, 'YYYY-MM-DD HH24:MI:SS')::TIMESTAMP;
    END IF;
    IF staging.parse_date(t) IS NOT NULL THEN
        RETURN staging.parse_date(t)::TIMESTAMP;
    END IF;
    RETURN NULL;
EXCEPTION WHEN others THEN
    RETURN NULL;
END;
$$;

-- ------------------------------------------------------------
-- 3. Staging tables
-- ------------------------------------------------------------
CREATE TABLE IF NOT EXISTS staging.stg_opening_stock (
    raw_row_id        BIGINT PRIMARY KEY,
    product_code      TEXT NOT NULL REFERENCES staging.stg_products (product_code),
    raw_product_code  TEXT NOT NULL,
    as_of_date        DATE NOT NULL,
    quantity          INTEGER NOT NULL CHECK (quantity >= 0),
    unit_cost_kes     NUMERIC NOT NULL CHECK (unit_cost_kes > 0),
    UNIQUE (product_code, as_of_date)
);

CREATE TABLE IF NOT EXISTS staging.stg_purchase_orders (
    po_number      TEXT PRIMARY KEY,
    supplier_code  TEXT NOT NULL REFERENCES staging.stg_suppliers (supplier_code),
    order_date     DATE NOT NULL,
    received_date  DATE,
    currency_code  TEXT NOT NULL REFERENCES core.currencies (currency_code),
    fx_rate        NUMERIC NOT NULL CHECK (fx_rate > 0),
    raw_row_id     BIGINT NOT NULL,
    CHECK (received_date IS NULL OR received_date >= order_date)
);

CREATE TABLE IF NOT EXISTS staging.stg_purchase_order_lines (
    po_number         TEXT NOT NULL REFERENCES staging.stg_purchase_orders (po_number),
    line_no           INTEGER NOT NULL CHECK (line_no > 0),
    product_code      TEXT NOT NULL REFERENCES staging.stg_products (product_code),
    raw_product_code  TEXT NOT NULL,
    quantity          INTEGER NOT NULL CHECK (quantity > 0),
    unit_cost_native  NUMERIC NOT NULL CHECK (unit_cost_native > 0),
    freight_pct       NUMERIC NOT NULL CHECK (freight_pct BETWEEN 0 AND 100),
    duty_pct          NUMERIC NOT NULL CHECK (duty_pct BETWEEN 0 AND 100),
    raw_row_id        BIGINT NOT NULL,
    PRIMARY KEY (po_number, line_no)
);

CREATE TABLE IF NOT EXISTS staging.stg_sales_orders (
    order_number          TEXT PRIMARY KEY,
    order_ts              TIMESTAMP NOT NULL,
    order_date            DATE NOT NULL,
    channel_code          TEXT NOT NULL REFERENCES core.channels (channel_code),
    customer_code         TEXT NOT NULL REFERENCES staging.stg_customers (customer_code),
    raw_customer_code     TEXT NOT NULL,
    payment_method_code   TEXT NOT NULL REFERENCES core.payment_methods (payment_method_code),
    raw_row_id            BIGINT NOT NULL
);

CREATE TABLE IF NOT EXISTS staging.stg_sales_order_lines (
    order_number         TEXT NOT NULL REFERENCES staging.stg_sales_orders (order_number),
    line_no              INTEGER NOT NULL CHECK (line_no > 0),
    product_code         TEXT NOT NULL REFERENCES staging.stg_products (product_code),
    raw_product_code     TEXT NOT NULL,
    quantity             INTEGER NOT NULL CHECK (quantity > 0),
    list_price_kes       NUMERIC NOT NULL CHECK (list_price_kes > 0),
    discount_pct         NUMERIC NOT NULL CHECK (discount_pct BETWEEN 0 AND 90),
    net_unit_price_kes   NUMERIC NOT NULL CHECK (net_unit_price_kes > 0),
    promo_code           TEXT REFERENCES staging.stg_promotions (promo_code),
    raw_row_id           BIGINT NOT NULL,
    PRIMARY KEY (order_number, line_no)
);

CREATE TABLE IF NOT EXISTS staging.stg_returns (
    return_number       TEXT PRIMARY KEY,
    order_number        TEXT NOT NULL,
    line_no             INTEGER NOT NULL,
    return_date         DATE NOT NULL,
    quantity            INTEGER NOT NULL CHECK (quantity > 0),
    claim_type          TEXT NOT NULL,
    refund_amount_kes   NUMERIC NOT NULL CHECK (refund_amount_kes >= 0),
    raw_row_id          BIGINT NOT NULL,
    FOREIGN KEY (order_number, line_no)
        REFERENCES staging.stg_sales_order_lines (order_number, line_no)
);

CREATE TABLE IF NOT EXISTS staging.stg_stock_movements (
    movement_number   TEXT PRIMARY KEY,
    movement_date     DATE NOT NULL,
    product_code      TEXT NOT NULL REFERENCES staging.stg_products (product_code),
    raw_product_code  TEXT NOT NULL,
    reason_code       TEXT NOT NULL REFERENCES core.stock_movement_reasons (reason_code),
    quantity          INTEGER NOT NULL CHECK (quantity <> 0),
    reference_text    TEXT,
    raw_row_id        BIGINT NOT NULL
);

-- ------------------------------------------------------------
-- 4a. Opening stock
-- ------------------------------------------------------------
CREATE OR REPLACE VIEW staging.v_opening_stock_typed AS
SELECT t.*,
       CASE WHEN t.product_code IS NULL THEN 'Product code not in the product map'
            WHEN t.as_of_date IS NULL THEN 'Unreadable date'
            WHEN t.quantity IS NULL THEN 'Unreadable or negative quantity'
            WHEN t.unit_cost_kes IS NULL OR t.unit_cost_kes <= 0 THEN 'Unreadable or non-positive unit cost'
       END AS reject_reason
FROM (
    SELECT r.raw_row_id,
           m.master_product_code AS product_code,
           BTRIM(r.product_code) AS raw_product_code,
           staging.parse_date(r.as_of_date_text) AS as_of_date,
           CASE WHEN r.quantity_text ~ '^[0-9]{1,9}$' THEN r.quantity_text::INT END AS quantity,
           CASE WHEN r.unit_cost_kes_text ~ '^[0-9]+(\.[0-9]+)?$' THEN r.unit_cost_kes_text::NUMERIC END AS unit_cost_kes
    FROM raw.opening_stock r
    LEFT JOIN staging.product_map m ON m.raw_product_code = BTRIM(r.product_code)
) t;

INSERT INTO staging.rejects (raw_table, raw_row_id, rule_id, reason, raw_value)
SELECT 'opening_stock', v.raw_row_id, 'OPS-02', v.reject_reason, v.raw_product_code
FROM staging.v_opening_stock_typed v
WHERE v.reject_reason IS NOT NULL
  AND NOT EXISTS (SELECT 1 FROM staging.rejects x
                  WHERE x.raw_table = 'opening_stock' AND x.raw_row_id = v.raw_row_id AND x.rule_id = 'OPS-02');

INSERT INTO staging.stg_opening_stock
    (raw_row_id, product_code, raw_product_code, as_of_date, quantity, unit_cost_kes)
SELECT v.raw_row_id, v.product_code, v.raw_product_code, v.as_of_date, v.quantity, v.unit_cost_kes
FROM staging.v_opening_stock_typed v
WHERE v.reject_reason IS NULL
ON CONFLICT (raw_row_id) DO NOTHING;

-- ------------------------------------------------------------
-- 4b. Purchase orders
-- ------------------------------------------------------------
CREATE OR REPLACE VIEW staging.v_purchase_orders_typed AS
SELECT t.*,
       CASE WHEN t.po_number IS NULL OR t.po_number = '' THEN 'Empty order number'
            WHEN t.supplier_code IS NULL THEN 'Supplier not staged'
            WHEN t.order_date IS NULL THEN 'Unreadable order date'
            WHEN t.received_text IS NOT NULL AND t.received_date IS NULL THEN 'Unreadable received date'
            WHEN t.received_date IS NOT NULL AND t.received_date < t.order_date THEN 'Received before ordered'
            WHEN t.currency_code IS NULL THEN 'Unknown currency'
            WHEN t.fx_rate IS NULL OR t.fx_rate <= 0 THEN 'Unreadable or non-positive rate'
       END AS reject_reason
FROM (
    SELECT r.raw_row_id,
           BTRIM(r.po_number) AS po_number,
           s.supplier_code,
           staging.parse_date(r.order_date_text) AS order_date,
           NULLIF(BTRIM(r.received_date_text), '') AS received_text,
           staging.parse_date(NULLIF(BTRIM(r.received_date_text), '')) AS received_date,
           c.currency_code,
           CASE WHEN r.fx_rate_text ~ '^[0-9]+(\.[0-9]+)?$' THEN r.fx_rate_text::NUMERIC END AS fx_rate
    FROM raw.purchase_orders r
    LEFT JOIN staging.stg_suppliers s ON s.supplier_code = BTRIM(r.supplier_code)
    LEFT JOIN core.currencies c ON c.currency_code = BTRIM(r.currency_label)
) t;

INSERT INTO staging.rejects (raw_table, raw_row_id, rule_id, reason, raw_value)
SELECT 'purchase_orders', v.raw_row_id, 'PO-02', v.reject_reason, v.po_number
FROM staging.v_purchase_orders_typed v
WHERE v.reject_reason IS NOT NULL
  AND NOT EXISTS (SELECT 1 FROM staging.rejects x
                  WHERE x.raw_table = 'purchase_orders' AND x.raw_row_id = v.raw_row_id AND x.rule_id = 'PO-02');

INSERT INTO staging.stg_purchase_orders
    (po_number, supplier_code, order_date, received_date, currency_code, fx_rate, raw_row_id)
SELECT v.po_number, v.supplier_code, v.order_date, v.received_date, v.currency_code, v.fx_rate, v.raw_row_id
FROM staging.v_purchase_orders_typed v
WHERE v.reject_reason IS NULL
ON CONFLICT (po_number) DO NOTHING;

-- ------------------------------------------------------------
-- 4c. Purchase order lines
-- ------------------------------------------------------------
CREATE OR REPLACE VIEW staging.v_purchase_order_lines_typed AS
SELECT t.*,
       CASE WHEN t.parent_po IS NULL THEN 'Parent purchase order not staged'
            WHEN t.product_code IS NULL THEN 'Product code not in the product map'
            WHEN t.line_no IS NULL OR t.line_no <= 0 THEN 'Unreadable line number'
            WHEN t.quantity IS NULL OR t.quantity <= 0 THEN 'Unreadable or non-positive quantity'
            WHEN t.unit_cost_native IS NULL OR t.unit_cost_native <= 0 THEN 'Unreadable or non-positive unit cost'
            WHEN t.freight_pct IS NULL OR t.freight_pct > 100 THEN 'Unreadable or out-of-range freight'
            WHEN t.duty_pct IS NULL OR t.duty_pct > 100 THEN 'Unreadable or out-of-range duty'
       END AS reject_reason
FROM (
    SELECT r.raw_row_id,
           BTRIM(r.po_number) AS po_number,
           po.po_number AS parent_po,
           CASE WHEN r.line_no_text ~ '^[0-9]{1,9}$' THEN r.line_no_text::INT END AS line_no,
           m.master_product_code AS product_code,
           BTRIM(r.product_code) AS raw_product_code,
           CASE WHEN r.quantity_text ~ '^[0-9]{1,9}$' THEN r.quantity_text::INT END AS quantity,
           CASE WHEN r.unit_cost_text ~ '^[0-9]+(\.[0-9]+)?$' THEN r.unit_cost_text::NUMERIC END AS unit_cost_native,
           CASE WHEN r.freight_text ~ '^[0-9]+(\.[0-9]+)?$' THEN r.freight_text::NUMERIC END AS freight_pct,
           CASE WHEN r.duty_clearing_text ~ '^[0-9]+(\.[0-9]+)?$' THEN r.duty_clearing_text::NUMERIC END AS duty_pct
    FROM raw.purchase_order_lines r
    LEFT JOIN staging.stg_purchase_orders po ON po.po_number = BTRIM(r.po_number)
    LEFT JOIN staging.product_map m ON m.raw_product_code = BTRIM(r.product_code)
) t;

INSERT INTO staging.rejects (raw_table, raw_row_id, rule_id, reason, raw_value)
SELECT 'purchase_order_lines', v.raw_row_id, 'POL-02', v.reject_reason, v.po_number || '/' || COALESCE(v.line_no::TEXT, '?')
FROM staging.v_purchase_order_lines_typed v
WHERE v.reject_reason IS NOT NULL
  AND NOT EXISTS (SELECT 1 FROM staging.rejects x
                  WHERE x.raw_table = 'purchase_order_lines' AND x.raw_row_id = v.raw_row_id AND x.rule_id = 'POL-02');

INSERT INTO staging.stg_purchase_order_lines
    (po_number, line_no, product_code, raw_product_code, quantity, unit_cost_native,
     freight_pct, duty_pct, raw_row_id)
SELECT v.po_number, v.line_no, v.product_code, v.raw_product_code, v.quantity, v.unit_cost_native,
       v.freight_pct, v.duty_pct, v.raw_row_id
FROM staging.v_purchase_order_lines_typed v
WHERE v.reject_reason IS NULL
ON CONFLICT (po_number, line_no) DO NOTHING;

-- ------------------------------------------------------------
-- 4d. Sales orders
--     A cash payment is only possible in the shop (core.payment_methods
--     shop_only), so cash on an online order is rejected.
-- ------------------------------------------------------------
CREATE OR REPLACE VIEW staging.v_sales_orders_typed AS
SELECT t.*,
       CASE WHEN t.order_number IS NULL OR t.order_number = '' THEN 'Empty order number'
            WHEN t.order_ts IS NULL THEN 'Unreadable timestamp'
            WHEN t.order_ts::DATE < DATE '2024-11-01' OR t.order_ts::DATE > DATE '2026-10-31'
                 THEN 'Order date outside the data window'
            WHEN t.channel_code IS NULL THEN 'Unknown channel'
            WHEN t.payment_method_code IS NULL THEN 'Unknown payment method'
            WHEN t.customer_code IS NULL THEN 'Customer not in the customer map'
            WHEN t.shop_only AND t.channel_code <> 'SHOP' THEN 'Shop-only payment method used on an online order'
       END AS reject_reason
FROM (
    SELECT r.raw_row_id,
           BTRIM(r.order_number) AS order_number,
           staging.parse_timestamp(BTRIM(r.order_datetime_text)) AS order_ts,
           ch.channel_code,
           cm.master_customer_code AS customer_code,
           BTRIM(r.customer_code) AS raw_customer_code,
           pm.payment_method_code,
           COALESCE(pm.shop_only, FALSE) AS shop_only
    FROM raw.sales_orders r
    LEFT JOIN core.channels ch ON ch.channel_name = BTRIM(r.channel_label)
    LEFT JOIN core.payment_methods pm ON pm.payment_method_name = BTRIM(r.payment_method_label)
    LEFT JOIN staging.customer_map cm ON cm.raw_customer_code = BTRIM(r.customer_code)
) t;

INSERT INTO staging.rejects (raw_table, raw_row_id, rule_id, reason, raw_value)
SELECT 'sales_orders', v.raw_row_id, 'SO-02', v.reject_reason, v.order_number
FROM staging.v_sales_orders_typed v
WHERE v.reject_reason IS NOT NULL
  AND NOT EXISTS (SELECT 1 FROM staging.rejects x
                  WHERE x.raw_table = 'sales_orders' AND x.raw_row_id = v.raw_row_id AND x.rule_id = 'SO-02');

INSERT INTO staging.stg_sales_orders
    (order_number, order_ts, order_date, channel_code, customer_code, raw_customer_code,
     payment_method_code, raw_row_id)
SELECT v.order_number, v.order_ts, v.order_ts::DATE, v.channel_code, v.customer_code,
       v.raw_customer_code, v.payment_method_code, v.raw_row_id
FROM staging.v_sales_orders_typed v
WHERE v.reject_reason IS NULL
ON CONFLICT (order_number) DO NOTHING;

-- ------------------------------------------------------------
-- 4e. Sales order lines
--     Net price must equal list price less the discount, to within one cent.
-- ------------------------------------------------------------
CREATE OR REPLACE VIEW staging.v_sales_order_lines_typed AS
SELECT t.*,
       CASE WHEN t.parent_order IS NULL THEN 'Parent sales order not staged'
            WHEN t.product_code IS NULL THEN 'Product code not in the product map'
            WHEN t.line_no IS NULL OR t.line_no <= 0 THEN 'Unreadable line number'
            WHEN t.quantity IS NULL OR t.quantity <= 0 THEN 'Unreadable or non-positive quantity'
            WHEN t.list_price_kes IS NULL OR t.list_price_kes <= 0 THEN 'Unreadable or non-positive list price'
            WHEN t.discount_pct IS NULL OR t.discount_pct > 90 THEN 'Unreadable or out-of-range discount'
            WHEN t.net_unit_price_kes IS NULL OR t.net_unit_price_kes <= 0 THEN 'Unreadable or non-positive net price'
            WHEN t.promo_text IS NOT NULL AND t.promo_code IS NULL THEN 'Promotion code not staged'
            WHEN ABS(t.net_unit_price_kes - ROUND(t.list_price_kes * (1 - t.discount_pct / 100), 2)) > 0.01
                 THEN 'Net price does not equal list price less discount'
       END AS reject_reason
FROM (
    SELECT r.raw_row_id,
           BTRIM(r.order_number) AS order_number,
           so.order_number AS parent_order,
           CASE WHEN r.line_no_text ~ '^[0-9]{1,9}$' THEN r.line_no_text::INT END AS line_no,
           m.master_product_code AS product_code,
           BTRIM(r.product_code) AS raw_product_code,
           CASE WHEN r.quantity_text ~ '^[0-9]{1,9}$' THEN r.quantity_text::INT END AS quantity,
           CASE WHEN r.list_price_text ~ '^[0-9]+(\.[0-9]+)?$' THEN r.list_price_text::NUMERIC END AS list_price_kes,
           CASE WHEN r.discount_pct_text ~ '^[0-9]+(\.[0-9]+)?$' THEN r.discount_pct_text::NUMERIC END AS discount_pct,
           CASE WHEN r.net_unit_price_text ~ '^[0-9]+(\.[0-9]+)?$' THEN r.net_unit_price_text::NUMERIC END AS net_unit_price_kes,
           NULLIF(BTRIM(r.promo_code), '') AS promo_text,
           pr.promo_code
    FROM raw.sales_order_lines r
    LEFT JOIN staging.stg_sales_orders so ON so.order_number = BTRIM(r.order_number)
    LEFT JOIN staging.product_map m ON m.raw_product_code = BTRIM(r.product_code)
    LEFT JOIN staging.stg_promotions pr ON pr.promo_code = NULLIF(BTRIM(r.promo_code), '')
) t;

INSERT INTO staging.rejects (raw_table, raw_row_id, rule_id, reason, raw_value)
SELECT 'sales_order_lines', v.raw_row_id, 'SOL-02', v.reject_reason, v.order_number || '/' || COALESCE(v.line_no::TEXT, '?')
FROM staging.v_sales_order_lines_typed v
WHERE v.reject_reason IS NOT NULL
  AND NOT EXISTS (SELECT 1 FROM staging.rejects x
                  WHERE x.raw_table = 'sales_order_lines' AND x.raw_row_id = v.raw_row_id AND x.rule_id = 'SOL-02');

INSERT INTO staging.stg_sales_order_lines
    (order_number, line_no, product_code, raw_product_code, quantity, list_price_kes,
     discount_pct, net_unit_price_kes, promo_code, raw_row_id)
SELECT v.order_number, v.line_no, v.product_code, v.raw_product_code, v.quantity, v.list_price_kes,
       v.discount_pct, v.net_unit_price_kes, v.promo_code, v.raw_row_id
FROM staging.v_sales_order_lines_typed v
WHERE v.reject_reason IS NULL
ON CONFLICT (order_number, line_no) DO NOTHING;

-- ------------------------------------------------------------
-- 4f. Returns
--     The refund must equal the returned quantity times the net price paid.
-- ------------------------------------------------------------
CREATE OR REPLACE VIEW staging.v_returns_typed AS
SELECT t.*,
       CASE WHEN t.return_number IS NULL OR t.return_number = '' THEN 'Empty return number'
            WHEN t.sold_qty IS NULL THEN 'Sales line not staged'
            WHEN t.return_date IS NULL THEN 'Unreadable date'
            WHEN t.return_date < DATE '2024-11-01' OR t.return_date > DATE '2026-10-31'
                 THEN 'Return date outside the data window'
            WHEN t.return_date < t.order_date THEN 'Return before the sale'
            WHEN t.quantity IS NULL OR t.quantity <= 0 THEN 'Unreadable or non-positive quantity'
            WHEN t.quantity > t.sold_qty THEN 'Return quantity above the quantity sold'
            WHEN t.claim_type IS NULL THEN 'Empty claim type'
            WHEN t.refund_amount_kes IS NULL THEN 'Unreadable refund'
            WHEN ABS(t.refund_amount_kes - ROUND(t.quantity * t.net_price, 2)) > 0.01
                 THEN 'Refund is not quantity times net price'
       END AS reject_reason
FROM (
    SELECT r.raw_row_id,
           BTRIM(r.return_number) AS return_number,
           BTRIM(r.order_number) AS order_number,
           CASE WHEN r.line_no_text ~ '^[0-9]{1,9}$' THEN r.line_no_text::INT END AS line_no,
           staging.parse_date(r.return_date_text) AS return_date,
           CASE WHEN r.quantity_text ~ '^[0-9]{1,9}$' THEN r.quantity_text::INT END AS quantity,
           NULLIF(BTRIM(r.claim_type_label), '') AS claim_type,
           CASE WHEN r.refund_amount_text ~ '^[0-9]+(\.[0-9]+)?$' THEN r.refund_amount_text::NUMERIC END AS refund_amount_kes,
           sl.quantity AS sold_qty,
           sl.net_unit_price_kes AS net_price,
           so.order_date
    FROM raw.returns r
    LEFT JOIN staging.stg_sales_order_lines sl
           ON sl.order_number = BTRIM(r.order_number)
          AND r.line_no_text ~ '^[0-9]{1,9}$'
          AND sl.line_no = r.line_no_text::INT
    LEFT JOIN staging.stg_sales_orders so ON so.order_number = sl.order_number
) t;

INSERT INTO staging.rejects (raw_table, raw_row_id, rule_id, reason, raw_value)
SELECT 'returns', v.raw_row_id, 'RET-02', v.reject_reason, v.return_number
FROM staging.v_returns_typed v
WHERE v.reject_reason IS NOT NULL
  AND NOT EXISTS (SELECT 1 FROM staging.rejects x
                  WHERE x.raw_table = 'returns' AND x.raw_row_id = v.raw_row_id AND x.rule_id = 'RET-02');

INSERT INTO staging.stg_returns
    (return_number, order_number, line_no, return_date, quantity, claim_type, refund_amount_kes, raw_row_id)
SELECT v.return_number, v.order_number, v.line_no, v.return_date, v.quantity, v.claim_type,
       v.refund_amount_kes, v.raw_row_id
FROM staging.v_returns_typed v
WHERE v.reject_reason IS NULL
ON CONFLICT (return_number) DO NOTHING;

-- ------------------------------------------------------------
-- 4g. Stock movements
--     A movement reason with direction 'in' needs a positive quantity,
--     'out' a negative one, and 'either' can be either (never zero).
-- ------------------------------------------------------------
CREATE OR REPLACE VIEW staging.v_stock_movements_typed AS
SELECT t.*,
       CASE WHEN t.movement_number IS NULL OR t.movement_number = '' THEN 'Empty movement number'
            WHEN t.movement_date IS NULL THEN 'Unreadable date'
            WHEN t.movement_date < DATE '2024-11-01' OR t.movement_date > DATE '2026-10-31'
                 THEN 'Movement date outside the data window'
            WHEN t.product_code IS NULL THEN 'Product code not in the product map'
            WHEN t.reason_code IS NULL THEN 'Unknown movement reason'
            WHEN t.quantity IS NULL OR t.quantity = 0 THEN 'Unreadable or zero quantity'
            WHEN t.direction = 'in'  AND t.quantity < 0 THEN 'Quantity sign does not match the reason'
            WHEN t.direction = 'out' AND t.quantity > 0 THEN 'Quantity sign does not match the reason'
       END AS reject_reason
FROM (
    SELECT r.raw_row_id,
           BTRIM(r.movement_number) AS movement_number,
           staging.parse_date(r.movement_date_text) AS movement_date,
           m.master_product_code AS product_code,
           BTRIM(r.product_code) AS raw_product_code,
           rs.reason_code,
           rs.direction,
           CASE WHEN r.quantity_text ~ '^-?[0-9]{1,9}$' THEN r.quantity_text::INT END AS quantity,
           NULLIF(BTRIM(r.reference_text), '') AS reference_text
    FROM raw.stock_movements r
    LEFT JOIN staging.product_map m ON m.raw_product_code = BTRIM(r.product_code)
    LEFT JOIN core.stock_movement_reasons rs ON rs.reason_name = BTRIM(r.reason_label)
) t;

INSERT INTO staging.rejects (raw_table, raw_row_id, rule_id, reason, raw_value)
SELECT 'stock_movements', v.raw_row_id, 'STM-02', v.reject_reason, v.movement_number
FROM staging.v_stock_movements_typed v
WHERE v.reject_reason IS NOT NULL
  AND NOT EXISTS (SELECT 1 FROM staging.rejects x
                  WHERE x.raw_table = 'stock_movements' AND x.raw_row_id = v.raw_row_id AND x.rule_id = 'STM-02');

INSERT INTO staging.stg_stock_movements
    (movement_number, movement_date, product_code, raw_product_code, reason_code, quantity,
     reference_text, raw_row_id)
SELECT v.movement_number, v.movement_date, v.product_code, v.raw_product_code, v.reason_code,
       v.quantity, v.reference_text, v.raw_row_id
FROM staging.v_stock_movements_typed v
WHERE v.reject_reason IS NULL
ON CONFLICT (movement_number) DO NOTHING;

-- ------------------------------------------------------------
-- 5. Cleaning log (written once)
--    -01 rows: rows loaded. -02 rows: rows rejected.
-- ------------------------------------------------------------
INSERT INTO staging.cleaning_log (script, rule_id, rows_in, rows_affected, rows_rejected)
SELECT '08d', v.rule_id, v.rows_in, v.rows_affected, v.rows_rejected
FROM (
    SELECT 'OPS-01' AS rule_id, (SELECT COUNT(*) FROM raw.opening_stock)::INT AS rows_in,
           (SELECT COUNT(*) FROM staging.stg_opening_stock)::INT AS rows_affected, 0 AS rows_rejected
    UNION ALL SELECT 'OPS-02', (SELECT COUNT(*) FROM raw.opening_stock)::INT, 0,
           (SELECT COUNT(*) FROM staging.rejects WHERE rule_id = 'OPS-02')::INT
    UNION ALL SELECT 'PO-01', (SELECT COUNT(*) FROM raw.purchase_orders)::INT,
           (SELECT COUNT(*) FROM staging.stg_purchase_orders)::INT, 0
    UNION ALL SELECT 'PO-02', (SELECT COUNT(*) FROM raw.purchase_orders)::INT, 0,
           (SELECT COUNT(*) FROM staging.rejects WHERE rule_id = 'PO-02')::INT
    UNION ALL SELECT 'POL-01', (SELECT COUNT(*) FROM raw.purchase_order_lines)::INT,
           (SELECT COUNT(*) FROM staging.stg_purchase_order_lines)::INT, 0
    UNION ALL SELECT 'POL-02', (SELECT COUNT(*) FROM raw.purchase_order_lines)::INT, 0,
           (SELECT COUNT(*) FROM staging.rejects WHERE rule_id = 'POL-02')::INT
    UNION ALL SELECT 'SO-01', (SELECT COUNT(*) FROM raw.sales_orders)::INT,
           (SELECT COUNT(*) FROM staging.stg_sales_orders)::INT, 0
    UNION ALL SELECT 'SO-02', (SELECT COUNT(*) FROM raw.sales_orders)::INT, 0,
           (SELECT COUNT(*) FROM staging.rejects WHERE rule_id = 'SO-02')::INT
    UNION ALL SELECT 'SOL-01', (SELECT COUNT(*) FROM raw.sales_order_lines)::INT,
           (SELECT COUNT(*) FROM staging.stg_sales_order_lines)::INT, 0
    UNION ALL SELECT 'SOL-02', (SELECT COUNT(*) FROM raw.sales_order_lines)::INT, 0,
           (SELECT COUNT(*) FROM staging.rejects WHERE rule_id = 'SOL-02')::INT
    UNION ALL SELECT 'RET-01', (SELECT COUNT(*) FROM raw.returns)::INT,
           (SELECT COUNT(*) FROM staging.stg_returns)::INT, 0
    UNION ALL SELECT 'RET-02', (SELECT COUNT(*) FROM raw.returns)::INT, 0,
           (SELECT COUNT(*) FROM staging.rejects WHERE rule_id = 'RET-02')::INT
    UNION ALL SELECT 'STM-01', (SELECT COUNT(*) FROM raw.stock_movements)::INT,
           (SELECT COUNT(*) FROM staging.stg_stock_movements)::INT, 0
    UNION ALL SELECT 'STM-02', (SELECT COUNT(*) FROM raw.stock_movements)::INT, 0,
           (SELECT COUNT(*) FROM staging.rejects WHERE rule_id = 'STM-02')::INT
) v
WHERE NOT EXISTS (SELECT 1 FROM staging.cleaning_log WHERE script = '08d');

-- ------------------------------------------------------------
-- 6. Stage 8d checks (expected: 18 rows; 17 PASS and 1 INFO)
-- ------------------------------------------------------------
SELECT 'rules registered for the seven tables' AS check_name, COUNT(*)::NUMERIC AS result,
       CASE WHEN COUNT(*) = 14 THEN 'PASS' ELSE 'FAIL' END AS status
FROM staging.cleaning_rules
WHERE rule_id IN ('OPS-01','OPS-02','PO-01','PO-02','POL-01','POL-02','SO-01','SO-02',
                  'SOL-01','SOL-02','RET-01','RET-02','STM-01','STM-02')
UNION ALL
SELECT 'opening stock: raw rows not staged or rejected',
       (SELECT COUNT(*) FROM raw.opening_stock) - (SELECT COUNT(*) FROM staging.stg_opening_stock)
       - (SELECT COUNT(*) FROM staging.rejects WHERE raw_table = 'opening_stock'),
       CASE WHEN (SELECT COUNT(*) FROM raw.opening_stock) - (SELECT COUNT(*) FROM staging.stg_opening_stock)
                 - (SELECT COUNT(*) FROM staging.rejects WHERE raw_table = 'opening_stock') = 0
            THEN 'PASS' ELSE 'FAIL' END
UNION ALL
SELECT 'purchase orders: raw rows not staged or rejected',
       (SELECT COUNT(*) FROM raw.purchase_orders) - (SELECT COUNT(*) FROM staging.stg_purchase_orders)
       - (SELECT COUNT(*) FROM staging.rejects WHERE raw_table = 'purchase_orders'),
       CASE WHEN (SELECT COUNT(*) FROM raw.purchase_orders) - (SELECT COUNT(*) FROM staging.stg_purchase_orders)
                 - (SELECT COUNT(*) FROM staging.rejects WHERE raw_table = 'purchase_orders') = 0
            THEN 'PASS' ELSE 'FAIL' END
UNION ALL
SELECT 'purchase order lines: raw rows not staged or rejected',
       (SELECT COUNT(*) FROM raw.purchase_order_lines) - (SELECT COUNT(*) FROM staging.stg_purchase_order_lines)
       - (SELECT COUNT(*) FROM staging.rejects WHERE raw_table = 'purchase_order_lines'),
       CASE WHEN (SELECT COUNT(*) FROM raw.purchase_order_lines) - (SELECT COUNT(*) FROM staging.stg_purchase_order_lines)
                 - (SELECT COUNT(*) FROM staging.rejects WHERE raw_table = 'purchase_order_lines') = 0
            THEN 'PASS' ELSE 'FAIL' END
UNION ALL
SELECT 'sales orders: raw rows not staged or rejected',
       (SELECT COUNT(*) FROM raw.sales_orders) - (SELECT COUNT(*) FROM staging.stg_sales_orders)
       - (SELECT COUNT(*) FROM staging.rejects WHERE raw_table = 'sales_orders'),
       CASE WHEN (SELECT COUNT(*) FROM raw.sales_orders) - (SELECT COUNT(*) FROM staging.stg_sales_orders)
                 - (SELECT COUNT(*) FROM staging.rejects WHERE raw_table = 'sales_orders') = 0
            THEN 'PASS' ELSE 'FAIL' END
UNION ALL
SELECT 'sales order lines: raw rows not staged or rejected',
       (SELECT COUNT(*) FROM raw.sales_order_lines) - (SELECT COUNT(*) FROM staging.stg_sales_order_lines)
       - (SELECT COUNT(*) FROM staging.rejects WHERE raw_table = 'sales_order_lines'),
       CASE WHEN (SELECT COUNT(*) FROM raw.sales_order_lines) - (SELECT COUNT(*) FROM staging.stg_sales_order_lines)
                 - (SELECT COUNT(*) FROM staging.rejects WHERE raw_table = 'sales_order_lines') = 0
            THEN 'PASS' ELSE 'FAIL' END
UNION ALL
SELECT 'returns: raw rows not staged or rejected',
       (SELECT COUNT(*) FROM raw.returns) - (SELECT COUNT(*) FROM staging.stg_returns)
       - (SELECT COUNT(*) FROM staging.rejects WHERE raw_table = 'returns'),
       CASE WHEN (SELECT COUNT(*) FROM raw.returns) - (SELECT COUNT(*) FROM staging.stg_returns)
                 - (SELECT COUNT(*) FROM staging.rejects WHERE raw_table = 'returns') = 0
            THEN 'PASS' ELSE 'FAIL' END
UNION ALL
SELECT 'stock movements: raw rows not staged or rejected',
       (SELECT COUNT(*) FROM raw.stock_movements) - (SELECT COUNT(*) FROM staging.stg_stock_movements)
       - (SELECT COUNT(*) FROM staging.rejects WHERE raw_table = 'stock_movements'),
       CASE WHEN (SELECT COUNT(*) FROM raw.stock_movements) - (SELECT COUNT(*) FROM staging.stg_stock_movements)
                 - (SELECT COUNT(*) FROM staging.rejects WHERE raw_table = 'stock_movements') = 0
            THEN 'PASS' ELSE 'FAIL' END
UNION ALL
SELECT 'rows rejected from the seven tables (raw is clean, so none expected)', COUNT(*),
       CASE WHEN COUNT(*) = 0 THEN 'PASS' ELSE 'FAIL' END
FROM staging.rejects
WHERE raw_table IN ('opening_stock','purchase_orders','purchase_order_lines','sales_orders',
                    'sales_order_lines','returns','stock_movements')
UNION ALL
SELECT 'staged opening stock rows', COUNT(*),
       CASE WHEN COUNT(*) = 142 THEN 'PASS' ELSE 'FAIL' END
FROM staging.stg_opening_stock
UNION ALL
SELECT 'sales revenue difference, raw vs staged (KES)',
       ROUND(ABS((SELECT SUM(quantity_text::NUMERIC * net_unit_price_text::NUMERIC) FROM raw.sales_order_lines)
               - (SELECT SUM(quantity * net_unit_price_kes) FROM staging.stg_sales_order_lines)), 2),
       CASE WHEN ABS((SELECT SUM(quantity_text::NUMERIC * net_unit_price_text::NUMERIC) FROM raw.sales_order_lines)
                   - (SELECT SUM(quantity * net_unit_price_kes) FROM staging.stg_sales_order_lines)) < 0.005
            THEN 'PASS' ELSE 'FAIL' END
UNION ALL
SELECT 'sales orders with no staged lines', COUNT(*),
       CASE WHEN COUNT(*) = 0 THEN 'PASS' ELSE 'FAIL' END
FROM staging.stg_sales_orders so
WHERE NOT EXISTS (SELECT 1 FROM staging.stg_sales_order_lines l WHERE l.order_number = so.order_number)
UNION ALL
SELECT 'SOLD movements differ from sales lines (units)',
       ABS(COALESCE((SELECT -SUM(quantity) FROM staging.stg_stock_movements WHERE reason_code = 'SOLD'), 0)
         - COALESCE((SELECT SUM(quantity) FROM staging.stg_sales_order_lines), 0)),
       CASE WHEN COALESCE((SELECT -SUM(quantity) FROM staging.stg_stock_movements WHERE reason_code = 'SOLD'), 0)
               = COALESCE((SELECT SUM(quantity) FROM staging.stg_sales_order_lines), 0)
            THEN 'PASS' ELSE 'FAIL' END
UNION ALL
SELECT 'RETURNED movements differ from returns (units)',
       ABS(COALESCE((SELECT SUM(quantity) FROM staging.stg_stock_movements WHERE reason_code = 'RETURNED'), 0)
         - COALESCE((SELECT SUM(quantity) FROM staging.stg_returns), 0)),
       CASE WHEN COALESCE((SELECT SUM(quantity) FROM staging.stg_stock_movements WHERE reason_code = 'RETURNED'), 0)
               = COALESCE((SELECT SUM(quantity) FROM staging.stg_returns), 0)
            THEN 'PASS' ELSE 'FAIL' END
UNION ALL
SELECT 'RECEIVED movements differ from lines on received orders (units)',
       ABS(COALESCE((SELECT SUM(quantity) FROM staging.stg_stock_movements WHERE reason_code = 'RECEIVED'), 0)
         - COALESCE((SELECT SUM(l.quantity) FROM staging.stg_purchase_order_lines l
                     JOIN staging.stg_purchase_orders po ON po.po_number = l.po_number
                     WHERE po.received_date IS NOT NULL), 0)),
       CASE WHEN COALESCE((SELECT SUM(quantity) FROM staging.stg_stock_movements WHERE reason_code = 'RECEIVED'), 0)
               = COALESCE((SELECT SUM(l.quantity) FROM staging.stg_purchase_order_lines l
                           JOIN staging.stg_purchase_orders po ON po.po_number = l.po_number
                           WHERE po.received_date IS NOT NULL), 0)
            THEN 'PASS' ELSE 'FAIL' END
UNION ALL
SELECT 'products whose stock balance goes below zero when replayed in date order', COUNT(*),
       CASE WHEN COUNT(*) = 0 THEN 'PASS' ELSE 'FAIL' END
FROM (
    SELECT DISTINCT z.product_code
    FROM (
        SELECT e.product_code,
               SUM(e.q) OVER (PARTITION BY e.product_code ORDER BY e.d, e.ord, e.mnum) AS bal
        FROM (
            SELECT product_code, as_of_date AS d, 0 AS ord, ''::TEXT AS mnum, quantity AS q
            FROM staging.stg_opening_stock
            UNION ALL
            SELECT product_code, movement_date, 1, movement_number, quantity
            FROM staging.stg_stock_movements
        ) e
    ) z
    WHERE z.bal < 0
) neg
UNION ALL
SELECT 'purchase order USD rates that differ from the CBK rate on or before the order date', COUNT(*),
       CASE WHEN COUNT(*) = 0 THEN 'PASS' ELSE 'FAIL' END
FROM staging.stg_purchase_orders po
WHERE po.currency_code = 'USD'
  AND ABS(po.fx_rate - COALESCE(
        (SELECT f.rate FROM staging.stg_fx_rates f WHERE f.fx_date <= po.order_date
         ORDER BY f.fx_date DESC LIMIT 1),
        (SELECT f.rate FROM staging.stg_fx_rates f ORDER BY f.fx_date LIMIT 1))) > 0.0001
UNION ALL
SELECT 'rows pointed at a different (merged) master product or customer code',
       (SELECT COUNT(*) FROM staging.stg_opening_stock WHERE product_code <> raw_product_code)
     + (SELECT COUNT(*) FROM staging.stg_purchase_order_lines WHERE product_code <> raw_product_code)
     + (SELECT COUNT(*) FROM staging.stg_sales_order_lines WHERE product_code <> raw_product_code)
     + (SELECT COUNT(*) FROM staging.stg_stock_movements WHERE product_code <> raw_product_code)
     + (SELECT COUNT(*) FROM staging.stg_sales_orders WHERE customer_code <> raw_customer_code),
       'INFO';
