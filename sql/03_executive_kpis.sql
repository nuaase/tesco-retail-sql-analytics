/* =====================================================================================
   03_executive_kpis.sql
   -------------------------------------------------------------------------------------
   Business Question : Is the business growing, and is growth coming from more orders,
                       bigger baskets or fewer cancellations?
   KPI Definition    : Gross Sales        = SUM(line_revenue) of Sale lines
                       Cancellations      = -SUM(line_revenue) of Cancellation lines (positive £)
                       Net Revenue        = Gross Sales - Cancellations
                       Orders             = COUNT(DISTINCT invoice_no) of Sale lines
                       ABV (avg basket)   = Gross Sales / Orders            (ratio of sums)
                       UPT (units/order)  = SUM(Sale quantity) / Orders     (ratio of sums)
                       Cancellation Rate  = Cancellations / Gross Sales
                       MoM % = vs LAG(1) month; YoY % = vs LAG(12) month / LAG(4) quarter
   Decision Lever    : Monthly trading review: where to push volume (orders) vs value (ABV),
                       and whether cancellation leakage is rising enough to act on.
   Notes             : Dec-2011 holds only 1-9 Dec and is flagged is_partial = 1.
                       Trading year = Dec..Nov, so TY2010 and TY2011 are both 12 full months.
                       SQLite has no DATE_TRUNC: DATE(x, 'start of month') is used instead.
   ===================================================================================== */

DROP VIEW IF EXISTS v_monthly_kpis;
CREATE VIEW v_monthly_kpis AS
WITH m AS (
    SELECT
        d.month_start,
        d.month_label,
        MAX(d.trading_year)                                                         AS trading_year,
        MAX(d.is_partial_month)                                                     AS is_partial,
        SUM(CASE WHEN f.transaction_type = 'Sale' THEN f.line_revenue ELSE 0 END)   AS gross_sales,
        -SUM(CASE WHEN f.transaction_type = 'Cancellation' THEN f.line_revenue ELSE 0 END) AS cancellations,
        SUM(f.line_revenue)                                                         AS net_revenue,
        COUNT(DISTINCT CASE WHEN f.transaction_type = 'Sale' THEN f.invoice_no END) AS orders,
        COUNT(DISTINCT CASE WHEN f.transaction_type = 'Cancellation' THEN f.invoice_no END) AS cancelled_invoices,
        SUM(CASE WHEN f.transaction_type = 'Sale' THEN f.quantity ELSE 0 END)       AS units,
        COUNT(DISTINCT CASE WHEN f.transaction_type = 'Sale' AND f.customer_key <> 0
                            THEN f.customer_key END)                                AS active_customers
    FROM fact_sales f
    JOIN dim_date d ON d.date_key = f.date_key
    GROUP BY d.month_start, d.month_label
)
SELECT
    month_start, month_label, trading_year, is_partial,
    ROUND(gross_sales, 2)                              AS gross_sales,
    ROUND(cancellations, 2)                            AS cancellations,
    ROUND(net_revenue, 2)                              AS net_revenue,
    orders, cancelled_invoices, units, active_customers,
    ROUND(gross_sales / orders, 2)                     AS abv,
    ROUND(1.0 * units / orders, 1)                     AS upt,
    ROUND(100.0 * cancellations / gross_sales, 2)      AS cancellation_rate_pct,
    ROUND(100.0 * (net_revenue - LAG(net_revenue, 1) OVER w) / LAG(net_revenue, 1) OVER w, 1)   AS net_revenue_mom_pct,
    ROUND(100.0 * (net_revenue - LAG(net_revenue, 12) OVER w) / LAG(net_revenue, 12) OVER w, 1) AS net_revenue_yoy_pct,
    ROUND(100.0 * (orders - LAG(orders, 12) OVER w) / LAG(orders, 12) OVER w, 1)               AS orders_yoy_pct,
    ROUND(AVG(net_revenue) OVER (ORDER BY month_start ROWS BETWEEN 2 PRECEDING AND CURRENT ROW), 2)
                                                       AS net_revenue_3m_avg
FROM m
WINDOW w AS (ORDER BY month_start);

DROP VIEW IF EXISTS v_exec_trading_years;
CREATE VIEW v_exec_trading_years AS
WITH y AS (
    SELECT
        d.trading_year,
        SUM(CASE WHEN f.transaction_type = 'Sale' THEN f.line_revenue ELSE 0 END)   AS gross_sales,
        -SUM(CASE WHEN f.transaction_type = 'Cancellation' THEN f.line_revenue ELSE 0 END) AS cancellations,
        SUM(f.line_revenue)                                                         AS net_revenue,
        COUNT(DISTINCT CASE WHEN f.transaction_type = 'Sale' THEN f.invoice_no END) AS orders,
        SUM(CASE WHEN f.transaction_type = 'Sale' THEN f.quantity ELSE 0 END)       AS units,
        COUNT(DISTINCT CASE WHEN f.transaction_type = 'Sale' AND f.customer_key <> 0
                            THEN f.customer_key END)                                AS active_customers
    FROM fact_sales f
    JOIN dim_date d ON d.date_key = f.date_key
    WHERE d.trading_year IN ('TY2010', 'TY2011')
    GROUP BY d.trading_year
)
SELECT
    trading_year,
    ROUND(net_revenue, 2)                                 AS net_revenue,
    orders,
    active_customers,
    ROUND(gross_sales / orders, 2)                        AS abv,
    ROUND(1.0 * units / orders, 1)                        AS upt,
    ROUND(100.0 * cancellations / gross_sales, 2)         AS cancellation_rate_pct,
    ROUND(100.0 * (net_revenue - LAG(net_revenue) OVER (ORDER BY trading_year))
          / LAG(net_revenue) OVER (ORDER BY trading_year), 1)              AS net_revenue_yoy_pct,
    ROUND(100.0 * (orders - LAG(orders) OVER (ORDER BY trading_year))
          / LAG(orders) OVER (ORDER BY trading_year), 1)                   AS orders_yoy_pct,
    ROUND(100.0 * (gross_sales / orders - LAG(gross_sales / orders) OVER (ORDER BY trading_year))
          / LAG(gross_sales / orders) OVER (ORDER BY trading_year), 1)     AS abv_yoy_pct
FROM y;

DROP VIEW IF EXISTS v_exec_headline;
CREATE VIEW v_exec_headline AS
WITH a AS (SELECT * FROM audit_cleaning_summary),
f AS (
    SELECT
        SUM(CASE WHEN transaction_type = 'Sale' THEN line_revenue ELSE 0 END)          AS gross_sales,
        -SUM(CASE WHEN transaction_type = 'Cancellation' THEN line_revenue ELSE 0 END) AS cancellations,
        SUM(line_revenue)                                                              AS net_revenue,
        SUM(CASE WHEN customer_key = 0 THEN line_revenue ELSE 0 END)                   AS guest_net_revenue
    FROM fact_sales
),
s AS (SELECT SUM(rows_affected) AS staged FROM a)
SELECT 1 AS ord, 'Staged source rows' AS metric, (SELECT staged FROM s) AS value, NULL AS pct
UNION ALL SELECT 2, 'Rows loaded to fact_sales', (SELECT SUM(rows_affected) FROM a WHERE check_id LIKE 'L%'),
       ROUND(100.0 * (SELECT SUM(rows_affected) FROM a WHERE check_id LIKE 'L%') / (SELECT staged FROM s), 2)
UNION ALL SELECT 3, 'Rows quarantined (DQ01-DQ08)', (SELECT SUM(rows_affected) FROM a WHERE check_id LIKE 'DQ%'),
       ROUND(100.0 * (SELECT SUM(rows_affected) FROM a WHERE check_id LIKE 'DQ%') / (SELECT staged FROM s), 2)
UNION ALL SELECT 4, 'Duplicate value removed £ (DQ02 overlap + DQ03 duplicates)',
       ROUND((SELECT SUM(value_gbp) FROM a WHERE check_id IN ('DQ02', 'DQ03')), 2),
       ROUND(100.0 * (SELECT SUM(value_gbp) FROM a WHERE check_id IN ('DQ02', 'DQ03')) / f.gross_sales, 2) FROM f
UNION ALL SELECT 5, 'Gross merchandise sales £', ROUND(gross_sales, 2), 100.0 FROM f
UNION ALL SELECT 6, 'Cancellation leakage £', ROUND(cancellations, 2), ROUND(100.0 * cancellations / gross_sales, 2) FROM f
UNION ALL SELECT 7, 'Audited net revenue £', ROUND(net_revenue, 2), ROUND(100.0 * net_revenue / gross_sales, 2) FROM f
UNION ALL SELECT 8, 'Net revenue from guest (unattributed) checkouts £', ROUND(guest_net_revenue, 2),
       ROUND(100.0 * guest_net_revenue / net_revenue, 2) FROM f;

-- @report r03a_monthly_kpis
SELECT * FROM v_monthly_kpis ORDER BY month_start;

-- @report r03b_quarterly_kpis
WITH q AS (
    SELECT
        d.year || '-Q' || d.quarter                                                 AS quarter_label,
        COUNT(DISTINCT d.month_start)                                               AS months_with_data,
        MAX(d.is_partial_month)                                                     AS has_partial_month,
        SUM(CASE WHEN f.transaction_type = 'Sale' THEN f.line_revenue ELSE 0 END)   AS gross_sales,
        -SUM(CASE WHEN f.transaction_type = 'Cancellation' THEN f.line_revenue ELSE 0 END) AS cancellations,
        SUM(f.line_revenue)                                                         AS net_revenue,
        COUNT(DISTINCT CASE WHEN f.transaction_type = 'Sale' THEN f.invoice_no END) AS orders,
        SUM(CASE WHEN f.transaction_type = 'Sale' THEN f.quantity ELSE 0 END)       AS units
    FROM fact_sales f
    JOIN dim_date d ON d.date_key = f.date_key
    GROUP BY d.year, d.quarter
)
SELECT
    quarter_label,
    is_partial,
    ROUND(net_revenue, 2)                               AS net_revenue,
    orders,
    ROUND(gross_sales / orders, 2)                      AS abv,
    ROUND(1.0 * units / orders, 1)                      AS upt,
    ROUND(100.0 * cancellations / gross_sales, 2)       AS cancellation_rate_pct,
    -- growth is left NULL when either side of the comparison is a partial quarter
    CASE WHEN is_partial = 0 AND LAG(is_partial, 1) OVER w = 0 THEN
         ROUND(100.0 * (net_revenue - LAG(net_revenue, 1) OVER w) / LAG(net_revenue, 1) OVER w, 1) END AS net_revenue_qoq_pct,
    CASE WHEN is_partial = 0 AND LAG(is_partial, 4) OVER w = 0 THEN
         ROUND(100.0 * (net_revenue - LAG(net_revenue, 4) OVER w) / LAG(net_revenue, 4) OVER w, 1) END AS net_revenue_yoy_pct
FROM (SELECT q.*, CASE WHEN months_with_data < 3 OR has_partial_month = 1 THEN 1 ELSE 0 END AS is_partial FROM q)
WINDOW w AS (ORDER BY quarter_label)
ORDER BY quarter_label;

-- @report r03c_trading_year_summary
SELECT * FROM v_exec_trading_years ORDER BY trading_year;

-- @report r03d_revenue_audit_headline
SELECT metric, value, pct AS pct_of_reference FROM v_exec_headline ORDER BY ord;

-- @report r03e_country_variance
-- Actual (TY2011) vs prior year (TY2010) by invoice country, sorted by £ impact
SELECT
    f.country,
    ROUND(SUM(CASE WHEN d.trading_year = 'TY2011' THEN f.line_revenue ELSE 0 END), 2) AS net_revenue_ty2011,
    ROUND(SUM(CASE WHEN d.trading_year = 'TY2010' THEN f.line_revenue ELSE 0 END), 2) AS net_revenue_ty2010,
    ROUND(SUM(CASE WHEN d.trading_year = 'TY2011' THEN f.line_revenue ELSE 0 END)
        - SUM(CASE WHEN d.trading_year = 'TY2010' THEN f.line_revenue ELSE 0 END), 2)  AS variance_gbp
FROM fact_sales f
JOIN dim_date d ON d.date_key = f.date_key
WHERE d.trading_year IN ('TY2010', 'TY2011')
GROUP BY f.country
ORDER BY ABS(variance_gbp) DESC;
