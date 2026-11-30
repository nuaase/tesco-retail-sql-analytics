/* =====================================================================================
   05_cohort_retention_matrix.sql
   -------------------------------------------------------------------------------------
   Business Question : Of the customers we acquire each month, how many come back, and
                       how much are they worth over their first 12 months?
   KPI Definition    : Cohort month       = DATE(MIN(first Sale date), 'start of month')
                                            (SQLite equivalent of DATE_TRUNC('month', ...))
                       Month offset k     = months between cohort month and activity month
                       Active retention % = customers with >= 1 Sale invoice in month k
                                            / cohort size
                       Cumulative LTV     = cumulative net revenue of the cohort to month k
                                            / cohort size (GBP per acquired customer)
                       A cell is NULL when month k is not fully observed (data ends 9 Dec 2011,
                       so Nov-2011 is the last complete month).
   Decision Lever    : Where the drop-off happens (M1 vs M3) tells CRM when to trigger the
                       second-order incentive; cohort LTV caps what acquisition may cost.
   Caveat            : The Dec-2009 cohort contains customers who were already buying before
                       the data starts (left-censored), so it is excluded from averages.
   ===================================================================================== */

DROP TABLE IF EXISTS cohort_activity;
CREATE TABLE cohort_activity AS
WITH first_buy AS (
    SELECT f.customer_key, DATE(MIN(d.calendar_date), 'start of month') AS cohort_month
    FROM fact_sales f
    JOIN dim_date d ON d.date_key = f.date_key
    WHERE f.customer_key <> 0 AND f.transaction_type = 'Sale'
    GROUP BY f.customer_key
),
monthly AS (
    SELECT f.customer_key, d.month_start,
           MAX(f.transaction_type = 'Sale') AS was_active,
           SUM(f.line_revenue)              AS net_revenue
    FROM fact_sales f
    JOIN dim_date d ON d.date_key = f.date_key
    WHERE f.customer_key <> 0
    GROUP BY f.customer_key, d.month_start
)
SELECT
    fb.cohort_month,
    m.month_start                                                           AS activity_month,
    (CAST(strftime('%Y', m.month_start) AS INTEGER) - CAST(strftime('%Y', fb.cohort_month) AS INTEGER)) * 12
  + (CAST(strftime('%m', m.month_start) AS INTEGER) - CAST(strftime('%m', fb.cohort_month) AS INTEGER))
                                                                            AS month_offset,
    m.customer_key,
    m.was_active,
    m.net_revenue
FROM monthly m
JOIN first_buy fb ON fb.customer_key = m.customer_key
WHERE m.month_start >= fb.cohort_month;   -- cancellations of pre-cohort orders are ignored

DROP TABLE IF EXISTS cohort_retention_long;
CREATE TABLE cohort_retention_long AS
WITH sizes AS (
    SELECT cohort_month, COUNT(DISTINCT customer_key) AS cohort_size
    FROM cohort_activity WHERE month_offset = 0 AND was_active = 1
    GROUP BY cohort_month
),
offsets (k) AS (
    VALUES (0),(1),(2),(3),(4),(5),(6),(7),(8),(9),(10),(11),(12)
),
grid AS (
    SELECT s.cohort_month, s.cohort_size, o.k AS month_offset,
           DATE(s.cohort_month, '+' || o.k || ' months') AS activity_month
    FROM sizes s CROSS JOIN offsets o
    WHERE DATE(s.cohort_month, '+' || o.k || ' months') <= '2011-11-01'
),
agg AS (
    SELECT cohort_month, month_offset,
           COUNT(DISTINCT CASE WHEN was_active = 1 THEN customer_key END) AS active_customers,
           SUM(net_revenue)                                               AS net_revenue
    FROM cohort_activity
    WHERE month_offset <= 12
    GROUP BY cohort_month, month_offset
)
SELECT
    g.cohort_month,
    g.cohort_size,
    g.month_offset,
    COALESCE(a.active_customers, 0)                                         AS active_customers,
    ROUND(100.0 * COALESCE(a.active_customers, 0) / g.cohort_size, 1)       AS retention_pct,
    ROUND(SUM(COALESCE(a.net_revenue, 0)) OVER (PARTITION BY g.cohort_month ORDER BY g.month_offset)
          / g.cohort_size, 2)                                               AS cumulative_ltv
FROM grid g
LEFT JOIN agg a ON a.cohort_month = g.cohort_month AND a.month_offset = g.month_offset;

DROP VIEW IF EXISTS v_exec_retention;
CREATE VIEW v_exec_retention AS
WITH c AS (
    SELECT * FROM cohort_retention_long WHERE cohort_month > '2009-12-01'
),
m AS (
    SELECT
        -- cohorts observable through month 3: Jan-2010 .. Aug-2011
        ROUND(100.0 * SUM(CASE WHEN month_offset = 1 THEN active_customers END)
              / SUM(CASE WHEN month_offset = 1 THEN cohort_size END), 1)           AS m1_retention_pct,
        ROUND(100.0 * SUM(CASE WHEN month_offset = 3 THEN active_customers END)
              / SUM(CASE WHEN month_offset = 3 THEN cohort_size END), 1)           AS m3_retention_pct
    FROM c
    WHERE cohort_month <= '2011-08-01'
),
y AS (
    SELECT
        COUNT(DISTINCT cohort_month)                                              AS cohorts_with_12m,
        ROUND(100.0 * SUM(CASE WHEN month_offset = 12 THEN active_customers END)
              / SUM(CASE WHEN month_offset = 12 THEN cohort_size END), 1)          AS m12_retention_pct,
        ROUND(SUM(CASE WHEN month_offset = 12 THEN cumulative_ltv * cohort_size END)
              / SUM(CASE WHEN month_offset = 12 THEN cohort_size END), 2)          AS avg_12m_ltv
    FROM c
    WHERE cohort_month <= '2010-11-01'
)
SELECT ROUND(100.0 - m.m1_retention_pct, 1)                                      AS pct_lost_before_m1,
       m.m1_retention_pct, m.m3_retention_pct,
       ROUND(m.m1_retention_pct - m.m3_retention_pct, 1)                           AS m1_to_m3_drop_pts,
       y.cohorts_with_12m, y.m12_retention_pct, y.avg_12m_ltv
FROM m CROSS JOIN y;

-- @report r05a_cohort_retention_matrix
SELECT
    cohort_month,
    MAX(cohort_size)                                              AS cohort_size,
    MAX(CASE WHEN month_offset = 1  THEN retention_pct END)       AS m1,
    MAX(CASE WHEN month_offset = 2  THEN retention_pct END)       AS m2,
    MAX(CASE WHEN month_offset = 3  THEN retention_pct END)       AS m3,
    MAX(CASE WHEN month_offset = 4  THEN retention_pct END)       AS m4,
    MAX(CASE WHEN month_offset = 5  THEN retention_pct END)       AS m5,
    MAX(CASE WHEN month_offset = 6  THEN retention_pct END)       AS m6,
    MAX(CASE WHEN month_offset = 7  THEN retention_pct END)       AS m7,
    MAX(CASE WHEN month_offset = 8  THEN retention_pct END)       AS m8,
    MAX(CASE WHEN month_offset = 9  THEN retention_pct END)       AS m9,
    MAX(CASE WHEN month_offset = 10 THEN retention_pct END)       AS m10,
    MAX(CASE WHEN month_offset = 11 THEN retention_pct END)       AS m11,
    MAX(CASE WHEN month_offset = 12 THEN retention_pct END)       AS m12,
    MAX(CASE WHEN month_offset = 12 THEN cumulative_ltv END)      AS ltv_12m
FROM cohort_retention_long
GROUP BY cohort_month
ORDER BY cohort_month;

-- @report r05b_cohort_retention_long
SELECT * FROM cohort_retention_long ORDER BY cohort_month, month_offset;

-- @report r05c_retention_dropoff
SELECT * FROM v_exec_retention;
