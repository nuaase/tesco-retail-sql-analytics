/* =====================================================================================
   02b_load_star_schema.sql
   -------------------------------------------------------------------------------------
   Business Question : Does every staged row end up either in the reporting layer or in
                       quarantine, with no rows or pounds lost in between?
   KPI Definition    : Row reconciliation   staged = loaded + quarantined (unexplained = 0)
                       Value reconciliation SUM(qty x price) staged = loaded + quarantined
                       Referential integrity: fact rows without a dimension match = 0
   Decision Lever    : Reports are only published when both reconciliations tie out
                       (automation/run_pipeline.py exits with code 3 otherwise).
   ===================================================================================== */

-- ---------------------------------------------------------------- dim_date
INSERT INTO dim_date
WITH RECURSIVE d (dt) AS (
    SELECT DATE('2009-12-01')
    UNION ALL
    SELECT DATE(dt, '+1 day') FROM d WHERE dt < '2011-12-31'
)
SELECT
    CAST(strftime('%Y%m%d', dt) AS INTEGER),
    dt,
    CAST(strftime('%Y', dt) AS INTEGER),
    (CAST(strftime('%m', dt) AS INTEGER) + 2) / 3,
    CAST(strftime('%m', dt) AS INTEGER),
    DATE(dt, 'start of month'),
    strftime('%Y-%m', dt),
    CAST(strftime('%w', dt) AS INTEGER),
    CASE WHEN dt >= '2009-12-01' AND dt < '2010-12-01' THEN 'TY2010'
         WHEN dt >= '2010-12-01' AND dt < '2011-12-01' THEN 'TY2011'
         ELSE 'TY2012 (partial)' END,
    CASE WHEN dt >= '2011-12-01' THEN 1 ELSE 0 END
FROM d;

-- ---------------------------------------------------------------- loaded rows (typed)
DROP TABLE IF EXISTS tmp_loaded;
CREATE TEMP TABLE tmp_loaded AS
SELECT
    s.stg_row_id,
    TRIM(s.invoice)                          AS invoice_no,
    CASE WHEN a.audit_class = 'LOADED_CANCELLATION' THEN 'Cancellation' ELSE 'Sale' END
                                             AS transaction_type,
    s.invoice_date                           AS invoice_ts,
    DATE(s.invoice_date)                     AS invoice_date,
    UPPER(TRIM(s.stock_code))                AS stock_code,
    NULLIF(TRIM(s.description), '')          AS description,
    NULLIF(TRIM(s.customer_id), '')          AS customer_id,
    COALESCE(NULLIF(TRIM(s.country), ''), 'Unspecified') AS country,
    CAST(s.quantity AS INTEGER)              AS quantity,
    CAST(s.price AS REAL)                    AS unit_price,
    a.line_value_gbp                         AS line_revenue
FROM stg_online_retail s
JOIN audit_row_classification a ON a.stg_row_id = s.stg_row_id
WHERE a.is_loaded = 1;

-- ---------------------------------------------------------------- dim_products
INSERT INTO dim_products (product_key, stock_code, description, first_sold_date, last_sold_date)
WITH desc_rank AS (
    SELECT stock_code, description,
           ROW_NUMBER() OVER (PARTITION BY stock_code ORDER BY COUNT(*) DESC, description) AS rn
    FROM tmp_loaded
    WHERE description IS NOT NULL
    GROUP BY stock_code, description
),
codes AS (
    SELECT stock_code,
           MIN(CASE WHEN transaction_type = 'Sale' THEN invoice_date END) AS first_sold,
           MAX(CASE WHEN transaction_type = 'Sale' THEN invoice_date END) AS last_sold
    FROM tmp_loaded
    GROUP BY stock_code
)
SELECT ROW_NUMBER() OVER (ORDER BY c.stock_code),
       c.stock_code,
       COALESCE(UPPER(TRIM(d.description)), 'Unknown'),
       c.first_sold, c.last_sold
FROM codes c
LEFT JOIN desc_rank d ON d.stock_code = c.stock_code AND d.rn = 1;

-- ---------------------------------------------------------------- dim_customers
INSERT INTO dim_customers VALUES (0, 'Unknown', 'Unknown', NULL, NULL, 1);

INSERT INTO dim_customers (customer_key, customer_id, country, first_order_date, last_order_date, is_guest)
WITH country_rank AS (
    SELECT customer_id, country,
           ROW_NUMBER() OVER (PARTITION BY customer_id ORDER BY COUNT(*) DESC, country) AS rn
    FROM tmp_loaded
    WHERE customer_id IS NOT NULL
    GROUP BY customer_id, country
),
cust AS (
    SELECT customer_id,
           MIN(CASE WHEN transaction_type = 'Sale' THEN invoice_date END) AS first_order,
           MAX(CASE WHEN transaction_type = 'Sale' THEN invoice_date END) AS last_order
    FROM tmp_loaded
    WHERE customer_id IS NOT NULL
    GROUP BY customer_id
)
SELECT ROW_NUMBER() OVER (ORDER BY CAST(c.customer_id AS INTEGER), c.customer_id),
       c.customer_id, r.country, c.first_order, c.last_order, 0
FROM cust c
JOIN country_rank r ON r.customer_id = c.customer_id AND r.rn = 1;

-- ---------------------------------------------------------------- fact_sales
INSERT INTO fact_sales
SELECT
    l.stg_row_id,
    l.invoice_no,
    l.transaction_type,
    CAST(strftime('%Y%m%d', l.invoice_date) AS INTEGER),
    l.invoice_ts,
    COALESCE(c.customer_key, 0),
    p.product_key,
    l.country,
    l.quantity,
    l.unit_price,
    l.line_revenue
FROM tmp_loaded l
JOIN dim_products p       ON p.stock_code = l.stock_code
LEFT JOIN dim_customers c ON c.customer_id = l.customer_id;

DROP TABLE tmp_loaded;

-- ---------------------------------------------------------------- reconciliation
DROP VIEW IF EXISTS v_load_reconciliation;
CREATE VIEW v_load_reconciliation AS
WITH s AS (
    SELECT COUNT(*) AS staged_rows, ROUND(SUM(line_value_gbp), 2) AS staged_gbp,
           SUM(is_loaded = 0) AS quarantined_rows,
           ROUND(SUM(CASE WHEN is_loaded = 0 THEN line_value_gbp ELSE 0 END), 2) AS quarantined_gbp
    FROM audit_row_classification
),
f AS (SELECT COUNT(*) AS loaded_rows, ROUND(SUM(line_revenue), 2) AS loaded_gbp FROM fact_sales)
SELECT s.staged_rows, f.loaded_rows, s.quarantined_rows,
       s.staged_rows - f.loaded_rows - s.quarantined_rows               AS unexplained_rows,
       s.staged_gbp, f.loaded_gbp, s.quarantined_gbp,
       ROUND(s.staged_gbp - f.loaded_gbp - s.quarantined_gbp, 2)       AS unexplained_gbp
FROM s CROSS JOIN f;

-- @query dq_post_load
SELECT 'DQ09', 'Row and value reconciliation (staged = loaded + quarantined)', 'BLOCKER',
       CASE WHEN unexplained_rows <> 0 OR ABS(unexplained_gbp) > 0.01 THEN 1 ELSE 0 END,
       staged_rows
FROM v_load_reconciliation
UNION ALL
SELECT 'DQ10', 'Every fact row joins to date, customer and product dimensions', 'BLOCKER',
       (SELECT COUNT(*) FROM fact_sales f
         WHERE NOT EXISTS (SELECT 1 FROM dim_date d WHERE d.date_key = f.date_key)
            OR NOT EXISTS (SELECT 1 FROM dim_customers c WHERE c.customer_key = f.customer_key)
            OR NOT EXISTS (SELECT 1 FROM dim_products p WHERE p.product_key = f.product_key)),
       (SELECT COUNT(*) FROM fact_sales);

-- @report r02b_load_reconciliation
SELECT * FROM v_load_reconciliation;
