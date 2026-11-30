/* =====================================================================================
   02_data_cleaning_audit.sql
   -------------------------------------------------------------------------------------
   Business Question : How much of the raw till/web feed is genuine merchandise trade,
                       and how much revenue leaks out through cancellations, duplicates,
                       adjustments and unattributed (guest) checkouts?
   KPI Definition    : For every audit class: rows affected, % of staged rows, £ value
                       (quantity x price as received) and % of gross merchandise sales.
                       Gross merchandise sales = SUM(qty x price) of loaded Sale lines.
   Decision Lever    : Finance signs off ONE audited net revenue figure; the source-system
                       owner gets a ranked list of defects (duplicates, zero-price lines)
                       to fix upstream; CRM sees how much revenue it cannot attribute.

   Rules are evaluated in order; the FIRST matching rule classifies a row:
     DQ01  missing / unparseable invoice, stock code, date, quantity or price  -> quarantine
     DQ02  source-sheet overlap: sheet 'Year 2009-2010' repeats 1-9 Dec 2010,
           which is also in sheet 'Year 2010-2011'                              -> quarantine
     DQ03  exact duplicate line within a sheet (all columns identical)         -> keep first
     DQ04  accounting adjustment invoices ('A...', bad-debt write-offs)        -> quarantine
     DQ05  non-merchandise codes (postage, fees, manual, discounts, vouchers)  -> quarantine
     DQ06  negative/zero quantity on a non-cancellation invoice (stock moves)  -> quarantine
     DQ07  zero or negative unit price (free-of-charge / adjustment lines)     -> quarantine
     DQ08  cancellation invoice ('C...') with a non-negative quantity          -> quarantine
     LOADED_CANCELLATION  'C...' invoice, negative quantity -> fact_sales (type Cancellation)
     LOADED_SALE_GUEST    sale with no Customer ID          -> fact_sales, customer_key 0
     LOADED_SALE          sale with a Customer ID           -> fact_sales
   ===================================================================================== */

DELETE FROM audit_row_classification;
DELETE FROM audit_cleaning_summary;

INSERT INTO audit_row_classification (stg_row_id, audit_class, is_loaded, line_value_gbp)
WITH typed AS (
    SELECT
        stg_row_id,
        NULLIF(TRIM(invoice), '')               AS inv,
        NULLIF(UPPER(TRIM(stock_code)), '')     AS sc,
        description,
        CASE WHEN TRIM(quantity) GLOB '[0-9]*' OR TRIM(quantity) GLOB '-[0-9]*'
             THEN CAST(quantity AS INTEGER) END AS qty,
        CASE WHEN TRIM(price) GLOB '[0-9]*' OR TRIM(price) GLOB '-[0-9]*'
             THEN CAST(price AS REAL) END       AS unit_price,
        CASE WHEN invoice_date GLOB '[12][0-9][0-9][0-9]-[01][0-9]-[0-3][0-9]*'
             THEN invoice_date END              AS inv_ts,
        NULLIF(TRIM(customer_id), '')           AS cust,
        country,
        source_sheet
    FROM stg_online_retail
),
flagged AS (
    SELECT
        t.*,
        ROW_NUMBER() OVER (
            PARTITION BY source_sheet, inv, sc, description, qty, inv_ts, unit_price, cust, country
            ORDER BY stg_row_id
        ) AS dup_rn,
        (sc IN (SELECT stock_code FROM ref_non_merch_codes)
            OR sc LIKE 'GIFT\_%' ESCAPE '\')     AS is_non_merch
    FROM typed t
)
SELECT
    stg_row_id,
    CASE
        WHEN inv IS NULL OR sc IS NULL OR inv_ts IS NULL
          OR qty IS NULL OR unit_price IS NULL                       THEN 'DQ01_MISSING_OR_INVALID'
        WHEN source_sheet = 'Year 2009-2010' AND inv_ts >= '2010-12-01' THEN 'DQ02_SHEET_OVERLAP'
        WHEN dup_rn > 1                                              THEN 'DQ03_EXACT_DUPLICATE'
        WHEN inv LIKE 'A%'                                           THEN 'DQ04_ACCOUNTING_ADJUSTMENT'
        WHEN is_non_merch                                            THEN 'DQ05_NON_MERCHANDISE'
        WHEN qty <= 0 AND inv NOT LIKE 'C%'                          THEN 'DQ06_STOCK_ADJUSTMENT'
        WHEN unit_price <= 0                                         THEN 'DQ07_ZERO_PRICE'
        WHEN inv LIKE 'C%' AND qty >= 0                              THEN 'DQ08_INVALID_CANCELLATION'
        WHEN inv LIKE 'C%'                                           THEN 'LOADED_CANCELLATION'
        WHEN cust IS NULL                                            THEN 'LOADED_SALE_GUEST'
        ELSE                                                              'LOADED_SALE'
    END,
    0,
    COALESCE(qty, 0) * COALESCE(unit_price, 0)
FROM flagged;

UPDATE audit_row_classification SET is_loaded = 1 WHERE audit_class LIKE 'LOADED%';

-- ---------------------------------------------------------------- audit summary
INSERT INTO audit_cleaning_summary
WITH base AS (
    SELECT
        COUNT(*)                                                                     AS staged_rows,
        SUM(CASE WHEN audit_class IN ('LOADED_SALE', 'LOADED_SALE_GUEST')
                 THEN line_value_gbp ELSE 0 END)                                     AS gross_sales_gbp
    FROM audit_row_classification
),
by_class AS (
    SELECT audit_class, COUNT(*) AS n, SUM(line_value_gbp) AS v
    FROM audit_row_classification
    GROUP BY audit_class
),
labelled AS (
    SELECT
        CASE audit_class
            WHEN 'DQ01_MISSING_OR_INVALID'    THEN 'DQ01'
            WHEN 'DQ02_SHEET_OVERLAP'         THEN 'DQ02'
            WHEN 'DQ03_EXACT_DUPLICATE'       THEN 'DQ03'
            WHEN 'DQ04_ACCOUNTING_ADJUSTMENT' THEN 'DQ04'
            WHEN 'DQ05_NON_MERCHANDISE'       THEN 'DQ05'
            WHEN 'DQ06_STOCK_ADJUSTMENT'      THEN 'DQ06'
            WHEN 'DQ07_ZERO_PRICE'            THEN 'DQ07'
            WHEN 'DQ08_INVALID_CANCELLATION'  THEN 'DQ08'
            WHEN 'LOADED_CANCELLATION'        THEN 'L1'
            WHEN 'LOADED_SALE_GUEST'          THEN 'L2'
            WHEN 'LOADED_SALE'                THEN 'L3'
        END AS check_id,
        audit_class,
        CASE WHEN audit_class LIKE 'LOADED_CANCELLATION' THEN 'Loaded as Cancellation (negative revenue)'
             WHEN audit_class LIKE 'LOADED_SALE_GUEST'   THEN 'Loaded as Sale, customer_key 0 (unattributed)'
             WHEN audit_class LIKE 'LOADED_SALE'         THEN 'Loaded as Sale'
             WHEN audit_class LIKE 'DQ03%'               THEN 'Quarantined (first copy kept)'
             ELSE 'Quarantined' END AS treatment,
        n, v
    FROM by_class
)
SELECT
    l.check_id,
    l.audit_class,
    l.treatment,
    l.n,
    ROUND(100.0 * l.n / b.staged_rows, 3),
    ROUND(l.v, 2),
    ROUND(100.0 * l.v / b.gross_sales_gbp, 3)
FROM labelled l CROSS JOIN base b;

-- @query dq_checks
-- One row per rule for the pipeline scorecard: check_id, name, severity, failed_rows, total_rows
WITH t AS (SELECT COUNT(*) AS total FROM audit_row_classification),
c AS (SELECT audit_class, COUNT(*) AS n FROM audit_row_classification GROUP BY audit_class),
rules (check_id, audit_class, check_name, severity) AS (
    VALUES
    ('DQ01', 'DQ01_MISSING_OR_INVALID',    'Mandatory fields present and parseable',          'WARN'),
    ('DQ02', 'DQ02_SHEET_OVERLAP',         'No overlap between source sheets (known: 1-9 Dec 2010)', 'INFO'),
    ('DQ03', 'DQ03_EXACT_DUPLICATE',       'No exact duplicate lines within a sheet',         'WARN'),
    ('DQ04', 'DQ04_ACCOUNTING_ADJUSTMENT', 'Accounting adjustments kept out of trading',      'INFO'),
    ('DQ05', 'DQ05_NON_MERCHANDISE',       'Non-merchandise codes kept out of trading',       'INFO'),
    ('DQ06', 'DQ06_STOCK_ADJUSTMENT',      'No negative quantity outside cancellations',      'WARN'),
    ('DQ07', 'DQ07_ZERO_PRICE',            'Unit price > 0',                                  'WARN'),
    ('DQ08', 'DQ08_INVALID_CANCELLATION',  'Cancellation lines carry negative quantity',      'WARN')
)
SELECT 'DQ00', 'Load is not empty', 'BLOCKER',
       CASE WHEN (SELECT total FROM t) = 0 THEN 1 ELSE 0 END, (SELECT total FROM t)
UNION ALL
SELECT r.check_id, r.check_name, r.severity, COALESCE(c.n, 0), (SELECT total FROM t)
FROM rules r LEFT JOIN c ON c.audit_class = r.audit_class;

-- @report r02_cleaning_audit
SELECT check_id, audit_class, treatment, rows_affected, pct_of_rows,
       value_gbp, pct_of_gross_gbp
FROM audit_cleaning_summary
ORDER BY check_id;
