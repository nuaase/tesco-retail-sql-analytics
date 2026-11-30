/* =====================================================================================
   06_market_basket_affinity.sql
   -------------------------------------------------------------------------------------
   Business Question : Which products are bought together far more often than chance,
                       so they can be bundled, placed together or recommended online?
   KPI Definition    : Basket         = one Sale invoice (distinct products only)
                       Support(A,B)   = baskets containing A and B / all baskets
                       Confidence A→B = baskets with A and B / baskets with A
                       Lift(A,B)      = Support(A,B) / (Support(A) x Support(B))
                       Only products in >= 1% of baskets are paired (keeps the self-join
                       tractable and the rules statistically meaningful). Pairs are kept
                       when Lift > 1.5 and they co-occur in >= 0.5% of baskets.
   Decision Lever    : Top pairs feed "frequently bought together" online, bundle offers
                       and end-cap / adjacent placement. High lift + high support = test first.
   ===================================================================================== */

DROP TABLE IF EXISTS basket_items;
CREATE TABLE basket_items AS
SELECT DISTINCT invoice_no, product_key
FROM fact_sales
WHERE transaction_type = 'Sale';
CREATE INDEX ix_basket_items ON basket_items (invoice_no, product_key);

DROP TABLE IF EXISTS basket_pairs;
CREATE TABLE basket_pairs AS
WITH n AS (SELECT COUNT(DISTINCT invoice_no) AS baskets FROM basket_items),
item AS (
    SELECT product_key, COUNT(*) AS item_baskets
    FROM basket_items
    GROUP BY product_key
    HAVING COUNT(*) >= 0.01 * (SELECT baskets FROM n)
),
frequent AS (
    SELECT b.invoice_no, b.product_key
    FROM basket_items b JOIN item i ON i.product_key = b.product_key
),
pairs AS (
    SELECT a.product_key AS product_a, b.product_key AS product_b, COUNT(*) AS pair_baskets
    FROM frequent a
    JOIN frequent b ON b.invoice_no = a.invoice_no AND b.product_key > a.product_key
    GROUP BY a.product_key, b.product_key
)
SELECT
    p.product_a, p.product_b,
    p.pair_baskets,
    ia.item_baskets                                                       AS baskets_a,
    ib.item_baskets                                                       AS baskets_b,
    n.baskets                                                             AS total_baskets,
    ROUND(100.0 * p.pair_baskets / n.baskets, 3)                          AS support_pct,
    ROUND(100.0 * p.pair_baskets / ia.item_baskets, 1)                    AS confidence_a_to_b_pct,
    ROUND(100.0 * p.pair_baskets / ib.item_baskets, 1)                    AS confidence_b_to_a_pct,
    ROUND(1.0 * p.pair_baskets * n.baskets / (1.0 * ia.item_baskets * ib.item_baskets), 2) AS lift
FROM pairs p
JOIN item ia ON ia.product_key = p.product_a
JOIN item ib ON ib.product_key = p.product_b
CROSS JOIN n
WHERE 1.0 * p.pair_baskets * n.baskets / (1.0 * ia.item_baskets * ib.item_baskets) > 1.5
  AND p.pair_baskets >= 0.005 * n.baskets;

DROP VIEW IF EXISTS v_basket_rules;
CREATE VIEW v_basket_rules AS
SELECT
    pa.stock_code AS stock_code_a, pa.description AS product_a,
    pb.stock_code AS stock_code_b, pb.description AS product_b,
    bp.pair_baskets, bp.support_pct, bp.confidence_a_to_b_pct, bp.confidence_b_to_a_pct, bp.lift
FROM basket_pairs bp
JOIN dim_products pa ON pa.product_key = bp.product_a
JOIN dim_products pb ON pb.product_key = bp.product_b;

-- Top 5 for the executive summary: highest lift among pairs bought together in >= 1% of baskets
DROP VIEW IF EXISTS v_exec_top_bundles;
CREATE VIEW v_exec_top_bundles AS
SELECT product_a, product_b, pair_baskets, support_pct,
       MAX(confidence_a_to_b_pct, confidence_b_to_a_pct) AS best_confidence_pct, lift
FROM v_basket_rules
WHERE pair_baskets >= 0.01 * (SELECT COUNT(DISTINCT invoice_no) FROM basket_items)   -- unrounded 1% support
ORDER BY lift DESC, pair_baskets DESC
LIMIT 5;

-- @report r06a_basket_affinity_rules
SELECT * FROM v_basket_rules ORDER BY lift DESC, pair_baskets DESC;

-- @report r06b_top_bundles
SELECT * FROM v_exec_top_bundles;
