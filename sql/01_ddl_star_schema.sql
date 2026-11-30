/* =====================================================================================
   01_ddl_star_schema.sql
   -------------------------------------------------------------------------------------
   Business Question : What structure lets finance, trading and CRM teams all answer
                       their questions from one audited copy of the sales data?
   KPI Definition    : n/a (DDL). Grain of fact_sales = one invoice line that passed the
                       cleaning audit (a sale line or a cancellation line).
   Decision Lever    : A single conformed star schema (Kimball) means Net Revenue, ABV,
                       retention and basket metrics all reconcile to the same audited total.
   Engine            : SQLite 3.25+ (window functions). Types are written ANSI-style so the
                       DDL ports to PostgreSQL / Snowflake with minimal edits.
   ===================================================================================== */

DROP TABLE IF EXISTS fact_sales;
DROP TABLE IF EXISTS dim_customers;
DROP TABLE IF EXISTS dim_products;
DROP TABLE IF EXISTS dim_date;
DROP TABLE IF EXISTS audit_row_classification;
DROP TABLE IF EXISTS audit_cleaning_summary;
DROP TABLE IF EXISTS dq_check_results;
DROP TABLE IF EXISTS dq_load_reconciliation;
DROP TABLE IF EXISTS ref_non_merch_codes;
DROP TABLE IF EXISTS stg_online_retail;

-- ---------------------------------------------------------------- staging (raw, untyped)
-- Loaded 1:1 from data/raw/online_retail_ii.csv. Every column is TEXT so nothing is
-- silently coerced before the audit has looked at it.
CREATE TABLE stg_online_retail (
    stg_row_id     INTEGER PRIMARY KEY,          -- load order, used for audit traceability
    invoice        TEXT,
    stock_code     TEXT,
    description    TEXT,
    quantity       TEXT,
    invoice_date   TEXT,
    price          TEXT,
    customer_id    TEXT,
    country        TEXT,
    source_sheet   TEXT,
    source_row     TEXT,
    load_batch_id  TEXT
);

-- ---------------------------------------------------------------- reference data
-- Stock codes that are fees, postage, manual adjustments or vouchers, not merchandise.
CREATE TABLE ref_non_merch_codes (
    stock_code   TEXT PRIMARY KEY,
    code_type    TEXT NOT NULL
);
INSERT INTO ref_non_merch_codes VALUES
    ('POST','Postage'), ('DOT','Postage'), ('C2','Carriage'),
    ('M','Manual adjustment'), ('ADJUST','Manual adjustment'), ('ADJUST2','Manual adjustment'),
    ('D','Discount'), ('S','Samples'), ('B','Bad debt adjustment'),
    ('BANK CHARGES','Fee'), ('AMAZONFEE','Fee'), ('CRUK','Commission'),
    ('GIFT','Gift voucher'), ('TEST001','Test item'), ('TEST002','Test item');
-- gift_0001_* voucher codes are matched by pattern in 02_data_cleaning_audit.sql

-- ---------------------------------------------------------------- audit / DQ tables
CREATE TABLE audit_row_classification (
    stg_row_id      INTEGER PRIMARY KEY REFERENCES stg_online_retail (stg_row_id),
    audit_class     TEXT    NOT NULL,             -- see 02_data_cleaning_audit.sql
    is_loaded       INTEGER NOT NULL CHECK (is_loaded IN (0, 1)),
    line_value_gbp  REAL    NOT NULL              -- quantity x price as received
);

CREATE TABLE audit_cleaning_summary (
    check_id         TEXT PRIMARY KEY,
    audit_class      TEXT    NOT NULL,
    treatment        TEXT    NOT NULL,
    rows_affected    INTEGER NOT NULL,
    pct_of_rows      REAL    NOT NULL,
    value_gbp        REAL    NOT NULL,
    pct_of_gross_gbp REAL    NOT NULL
);

CREATE TABLE dq_check_results (
    run_id        TEXT    NOT NULL,
    run_ts        TEXT    NOT NULL,
    check_id      TEXT    NOT NULL,
    check_name    TEXT    NOT NULL,
    severity      TEXT    NOT NULL CHECK (severity IN ('BLOCKER', 'WARN', 'INFO')),
    failed_rows   INTEGER NOT NULL,
    total_rows    INTEGER NOT NULL,
    status        TEXT    NOT NULL CHECK (status IN ('PASS', 'WARN', 'FAIL', 'INFO')),
    PRIMARY KEY (run_id, check_id)
);

-- ---------------------------------------------------------------- dimensions
CREATE TABLE dim_date (
    date_key         INTEGER PRIMARY KEY,         -- yyyymmdd surrogate
    calendar_date    DATE    NOT NULL UNIQUE,
    year             INTEGER NOT NULL,
    quarter          INTEGER NOT NULL,
    month            INTEGER NOT NULL,
    month_start      DATE    NOT NULL,
    month_label      TEXT    NOT NULL,            -- e.g. 2010-11
    day_of_week      INTEGER NOT NULL,            -- 0 = Sunday
    trading_year     TEXT,                        -- Dec-Nov year: 'TY2010' = Dec-2009..Nov-2010
    is_partial_month INTEGER NOT NULL DEFAULT 0   -- 1 for Dec-2011 (data ends 9 Dec)
);

CREATE TABLE dim_customers (
    customer_key      INTEGER PRIMARY KEY,        -- surrogate; 0 = unknown / guest checkout
    customer_id       TEXT    NOT NULL UNIQUE,    -- natural key from source ('Unknown' for key 0)
    country           TEXT    NOT NULL,           -- most frequent invoicing country
    first_order_date  DATE,
    last_order_date   DATE,
    is_guest          INTEGER NOT NULL CHECK (is_guest IN (0, 1))
);

CREATE TABLE dim_products (
    product_key       INTEGER PRIMARY KEY,        -- surrogate
    stock_code        TEXT    NOT NULL UNIQUE,    -- natural key (upper-cased, trimmed)
    description       TEXT    NOT NULL,           -- most frequent description for the code
    first_sold_date   DATE,
    last_sold_date    DATE
);

-- ---------------------------------------------------------------- fact
CREATE TABLE fact_sales (
    sales_line_key    INTEGER PRIMARY KEY,        -- = stg_row_id, so every row traces to source
    invoice_no        TEXT    NOT NULL,
    transaction_type  TEXT    NOT NULL CHECK (transaction_type IN ('Sale', 'Cancellation')),
    date_key          INTEGER NOT NULL REFERENCES dim_date (date_key),
    invoice_ts        TEXT    NOT NULL,
    customer_key      INTEGER NOT NULL REFERENCES dim_customers (customer_key),
    product_key       INTEGER NOT NULL REFERENCES dim_products (product_key),
    country           TEXT    NOT NULL,           -- invoice country (guests have no customer row)
    quantity          INTEGER NOT NULL,           -- negative for cancellations
    unit_price        REAL    NOT NULL CHECK (unit_price > 0),
    line_revenue      REAL    NOT NULL            -- quantity x unit_price, signed (GBP)
);

CREATE INDEX ix_fact_date      ON fact_sales (date_key);
CREATE INDEX ix_fact_customer  ON fact_sales (customer_key, date_key);
CREATE INDEX ix_fact_product   ON fact_sales (product_key);
CREATE INDEX ix_fact_invoice   ON fact_sales (invoice_no);
CREATE INDEX ix_fact_type_date ON fact_sales (transaction_type, date_key);
