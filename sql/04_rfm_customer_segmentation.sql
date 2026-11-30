/* =====================================================================================
   04_rfm_customer_segmentation.sql
   -------------------------------------------------------------------------------------
   Business Question : Which identified customers carry the revenue, and which valuable
                       customers are drifting away?
   KPI Definition    : Snapshot date = 2011-12-10 (day after the last invoice).
                       Recency   = days from last Sale invoice to snapshot (lower = better)
                       Frequency = COUNT(DISTINCT Sale invoices)
                       Monetary  = net revenue (sales minus cancellations), GBP
                       R, F, M scores = NTILE(5) over all identified customers (5 = best);
                       ties broken by customer_key so scores are reproducible.
                       Tiers (first match wins):
                         Champions           R >= 4 AND F >= 4
                         Loyal Core          R >= 3 AND F >= 3
                         At-Risk High Value  R <= 2 AND (F >= 3 OR M >= 4)
                         Hibernating         R <= 2
                         Emerging            everything else (recent, low frequency)
                       Annualised value = Monetary x 365.25 / days from first order to snapshot
   Decision Lever    : CRM budget: retain Champions, grow Loyal Core, run a win-back
                       programme for At-Risk High Value, and stop spending on Hibernating.
                       Guest checkouts (customer_key 0) cannot be scored and are excluded.
   ===================================================================================== */

DROP TABLE IF EXISTS rfm_customer_scores;
CREATE TABLE rfm_customer_scores AS
WITH base AS (
    SELECT
        f.customer_key,
        MAX(CASE WHEN f.transaction_type = 'Sale' THEN d.calendar_date END)          AS last_order_date,
        MIN(CASE WHEN f.transaction_type = 'Sale' THEN d.calendar_date END)          AS first_order_date,
        COUNT(DISTINCT CASE WHEN f.transaction_type = 'Sale' THEN f.invoice_no END)  AS frequency,
        SUM(f.line_revenue)                                                          AS monetary
    FROM fact_sales f
    JOIN dim_date d ON d.date_key = f.date_key
    WHERE f.customer_key <> 0
    GROUP BY f.customer_key
    HAVING frequency > 0
),
scored AS (
    SELECT
        b.*,
        CAST(julianday('2011-12-10') - julianday(last_order_date) AS INTEGER)  AS recency_days,
        NTILE(5) OVER (ORDER BY julianday('2011-12-10') - julianday(last_order_date) DESC, customer_key) AS r_score,
        NTILE(5) OVER (ORDER BY frequency, customer_key)                       AS f_score,
        NTILE(5) OVER (ORDER BY monetary, customer_key)                        AS m_score
    FROM base b
)
SELECT
    customer_key, first_order_date, last_order_date, recency_days, frequency,
    ROUND(monetary, 2)                                                         AS monetary,
    r_score, f_score, m_score,
    CASE
        WHEN r_score >= 4 AND f_score >= 4                    THEN 'Champions'
        WHEN r_score >= 3 AND f_score >= 3                    THEN 'Loyal Core'
        WHEN r_score <= 2 AND (f_score >= 3 OR m_score >= 4)  THEN 'At-Risk High Value'
        WHEN r_score <= 2                                     THEN 'Hibernating'
        ELSE                                                       'Emerging'
    END                                                                        AS rfm_tier,
    ROUND(monetary * 365.25 / MAX(1, julianday('2011-12-10') - julianday(first_order_date)), 2)
                                                                               AS annualised_value
FROM scored;

CREATE INDEX ix_rfm_tier ON rfm_customer_scores (rfm_tier);

DROP VIEW IF EXISTS v_exec_rfm_tiers;
CREATE VIEW v_exec_rfm_tiers AS
SELECT
    rfm_tier,
    COUNT(*)                                                                   AS customers,
    ROUND(100.0 * COUNT(*) / SUM(COUNT(*)) OVER (), 1)                         AS pct_customers,
    ROUND(SUM(monetary), 2)                                                    AS net_revenue,
    ROUND(100.0 * SUM(monetary) / SUM(SUM(monetary)) OVER (), 1)               AS pct_revenue,
    ROUND(AVG(recency_days), 0)                                                AS avg_recency_days,
    ROUND(AVG(frequency), 1)                                                   AS avg_orders,
    ROUND(SUM(monetary) / COUNT(*), 2)                                         AS revenue_per_customer
FROM rfm_customer_scores
GROUP BY rfm_tier
ORDER BY CASE rfm_tier WHEN 'Champions' THEN 1 WHEN 'Loyal Core' THEN 2
         WHEN 'At-Risk High Value' THEN 3 WHEN 'Emerging' THEN 4 ELSE 5 END;

DROP VIEW IF EXISTS v_exec_pareto;
CREATE VIEW v_exec_pareto AS
WITH ranked AS (
    SELECT monetary,
           ROW_NUMBER() OVER (ORDER BY monetary DESC, customer_key) AS rn,
           COUNT(*) OVER ()                                         AS n,
           SUM(monetary) OVER ()                                    AS total
    FROM rfm_customer_scores
)
SELECT 'Top 1%'  AS customer_band, ROUND(100.0 * SUM(monetary) / MAX(total), 1) AS pct_net_revenue FROM ranked WHERE rn <= 0.01 * n
UNION ALL
SELECT 'Top 10%', ROUND(100.0 * SUM(monetary) / MAX(total), 1) FROM ranked WHERE rn <= 0.10 * n
UNION ALL
SELECT 'Top 20%', ROUND(100.0 * SUM(monetary) / MAX(total), 1) FROM ranked WHERE rn <= 0.20 * n
UNION ALL
SELECT 'Bottom 50%', ROUND(100.0 * SUM(monetary) / MAX(total), 1) FROM ranked WHERE rn > 0.50 * n;

DROP VIEW IF EXISTS v_exec_recovery;
CREATE VIEW v_exec_recovery AS
WITH ar AS (
    SELECT COUNT(*) AS customers, SUM(monetary) AS lifetime_revenue,
           SUM(annualised_value) AS annualised_value, AVG(recency_days) AS avg_recency
    FROM rfm_customer_scores WHERE rfm_tier = 'At-Risk High Value'
),
s (win_back_rate) AS (VALUES (0.10), (0.20), (0.30))
SELECT
    ar.customers                                       AS at_risk_customers,
    ROUND(ar.avg_recency, 0)                           AS avg_days_since_last_order,
    ROUND(ar.annualised_value, 2)                      AS annualised_value_at_risk,
    CAST(ROUND(100 * s.win_back_rate) AS INTEGER) || '%' AS win_back_rate,
    ROUND(ar.annualised_value * s.win_back_rate, 2)    AS est_annual_recovery_gbp
FROM ar CROSS JOIN s;

-- @report r04a_rfm_tier_summary
SELECT * FROM v_exec_rfm_tiers;

-- @report r04b_rfm_score_grid
-- R x F grid (the matrix behind the dashboard heatmap)
SELECT r_score, f_score, COUNT(*) AS customers, ROUND(SUM(monetary), 2) AS net_revenue,
       ROUND(SUM(monetary) / COUNT(*), 2) AS revenue_per_customer
FROM rfm_customer_scores
GROUP BY r_score, f_score
ORDER BY r_score DESC, f_score DESC;

-- @report r04c_customer_pareto
SELECT * FROM v_exec_pareto;

-- @report r04d_at_risk_recovery
SELECT * FROM v_exec_recovery;

-- @report r04e_at_risk_target_list
-- Top 100 At-Risk High Value accounts by annualised value: the win-back call list
SELECT c.customer_id, c.country, r.last_order_date, r.recency_days, r.frequency,
       r.monetary, r.annualised_value
FROM rfm_customer_scores r
JOIN dim_customers c ON c.customer_key = r.customer_key
WHERE r.rfm_tier = 'At-Risk High Value'
ORDER BY r.annualised_value DESC
LIMIT 100;
