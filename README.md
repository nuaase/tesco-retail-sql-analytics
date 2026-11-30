# Online Retail SQL Analytics: Audited Star Schema, KPIs, RFM, Cohorts & Basket Affinity

An end-to-end, **SQL-first** analytics project on **1,067,371 real transactions** from a UK-based online retailer
([UCI Online Retail II](https://doi.org/10.24432/C5CG6D), Dec 2009 – Dec 2011). One command downloads and validates
the source file, audits every row, builds a Kimball star schema, reconciles it to the penny, and refreshes a pack of
KPI, customer and basket reports in CSV and Excel.

```
UCI zip ─► checksum + row/date/null validation ─► staging (TEXT) ─► cleaning audit DQ00–DQ08 ─► star schema ─► DQ09/DQ10 reconciliation
                                                                        │                                        │
                                                       quarantined rows + £ impact logged          KPIs · RFM · cohorts · basket lift
                                                                                                    ─► CSV + Excel pack + executive summary
```

> **About the data.** The retailer is a UK online giftware business; many customers are wholesalers, which is why
> baskets average ~£500 and ~280 units. It is **not** grocery and **not** Tesco data. The repository name reflects
> the role I built it for. Dataset: Chen, D. (2019). *Online Retail II* [Dataset]. UCI Machine Learning Repository.
> https://doi.org/10.24432/C5CG6D. Licensed under [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/).

---

## Executive summary

All figures come from the committed outputs of the latest run ([`outputs/executive_summary.md`](outputs/executive_summary.md),
[`outputs/dq_report.md`](outputs/dq_report.md)) and are regenerated on every run.
TY = trading year Dec–Nov, so TY2010 (Dec-09..Nov-10) and TY2011 (Dec-10..Nov-11) are both 12 full months.

| Theme | Finding | Number |
|---|---|---|
| **Revenue audit** | Audited net revenue, Dec 2009 – 9 Dec 2011 | **£18,927,399** |
| | Cancellation / return leakage (vs £19.64M gross merchandise sales) | **£716,463 (3.65%)** |
| | Duplicated value removed before reporting: overlapping source sheets (22,523 rows) + exact duplicates (11,812 rows) | **£431,717 (2.20% of gross)** |
| | Rows quarantined / loaded; reconciliation gap | 46,099 (4.32%) / 1,021,272; **0 rows, £0.00 unexplained** |
| | Net revenue from guest checkouts with no Customer ID (cannot be targeted by CRM) | £2,568,806 (13.6%) |
| **Growth** | Net revenue TY2011 vs TY2010 | **+1.9%** (£9.16M → £9.33M) |
| | Growth came from bigger baskets, not more orders | ABV **+6.8%** (£475.95 → £508.14), orders **−4.0%** |
| | The UK was flat; growth was international | UK −£4.5k; Australia +£107.6k, France +£64.3k; EIRE −£91.5k |
| **Concentration** | Share of net revenue from the top 20% of identified customers (Pareto) | **76.8%** (top 1%: 31.1%) |
| | *Champions* tier (R ≥ 4, F ≥ 4) | 25.0% of customers → **70.1% of revenue** |
| **Retention** | New customers who do not order again in month 1 | **79.9%** |
| | Month-1 → Month-3 active retention (cohorts Jan-10..Aug-11) | 20.1% → 21.1%: **no further drop after month 1** |
| | 12-month retention / cumulative LTV per acquired customer (cohorts Jan-10..Nov-10) | 18.4% / £1,506.52 |
| **Win-back** | *At-Risk High Value* accounts (R ≤ 2 and F ≥ 3 or M ≥ 4) | **889 customers**, avg 372 days since last order, £1.58M lifetime revenue |
| | Estimated recovery if 20% are won back at their historical annualised spend (£959.5k/yr in total) | **£191,909 a year** (10%: £95,955 · 30%: £287,864) |

**What this means for the business.** The first repeat order is where customers are won or lost: four in five new
customers never return in month 1, but those who do return keep buying at a stable ~20% rate. A second-order
incentive in the first 30 days is the cheapest growth lever. Revenue is concentrated in a small wholesale base,
so the 889 lapsed high-value accounts ([`r04e_at_risk_target_list.csv`](outputs/reports/r04e_at_risk_target_list.csv))
are worth an account-manager call programme rather than a generic email.

### Top 5 high-lift bundles (pairs in ≥ 1% of 39,516 baskets)

| # | Product A | Product B | Baskets together | Confidence | Lift |
|---|---|---|---:|---:|---:|
| 1 | POPPY'S PLAYHOUSE BEDROOM | POPPY'S PLAYHOUSE LIVINGROOM | 461 | 81.7% | 45.95 |
| 2 | POPPY'S PLAYHOUSE LIVINGROOM | POPPY'S PLAYHOUSE KITCHEN | 474 | 84.0% | 44.76 |
| 3 | POPPY'S PLAYHOUSE BEDROOM | POPPY'S PLAYHOUSE KITCHEN | 557 | 79.2% | 42.20 |
| 4 | WOODEN STAR CHRISTMAS SCANDINAVIAN | WOODEN TREE CHRISTMAS SCANDINAVIAN | 437 | 79.0% | 40.66 |
| 5 | SMALL DOLLY MIX DESIGN ORANGE BOWL | SMALL MARSHMALLOWS PINK BOWL | 457 | 74.4% | 40.13 |

Customers buy these as sets, so they belong together as an online "complete the set" prompt and in bundled
listings. All 4,188 rules with lift > 1.5 and ≥ 0.5% support are in
[`r06a_basket_affinity_rules.csv`](outputs/reports/r06a_basket_affinity_rules.csv).

---

## SQL modules

Every file starts with a **Business Question / KPI Definition / Decision Lever** header.

| File | What it does | Techniques |
|---|---|---|
| [`01_ddl_star_schema.sql`](sql/01_ddl_star_schema.sql) | Staging, reference, audit and star-schema tables | surrogate + natural keys, `NOT NULL`/`CHECK`/`UNIQUE`, analytical indexes |
| [`02_data_cleaning_audit.sql`](sql/02_data_cleaning_audit.sql) | Classifies every staged row (cancellations, negative qty, zero price, guests, duplicates, sheet overlap, non-merch) and logs rows + £ per class | ordered `CASE` rules, `ROW_NUMBER()` de-duplication, typed parsing with `GLOB` |
| [`02b_load_star_schema.sql`](sql/02b_load_star_schema.sql) | Loads dims and fact, reconciles rows **and** £, checks referential integrity | recursive CTE date dimension, mode-based attributes, unknown member (`customer_key 0`) |
| [`03_executive_kpis.sql`](sql/03_executive_kpis.sql) | Monthly/quarterly net revenue, orders, ABV, UPT, cancellation %, MoM/QoQ/YoY, 3-month moving average, country variance | CTEs, `LAG()` over named `WINDOW`, ratio-of-sums KPIs, partial-period guards |
| [`04_rfm_customer_segmentation.sql`](sql/04_rfm_customer_segmentation.sql) | R, F, M scores, five tiers, revenue share, Pareto, win-back value | `NTILE(5)`, `SUM() OVER ()` shares, scenario `VALUES` table |
| [`05_cohort_retention_matrix.sql`](sql/05_cohort_retention_matrix.sql) | First-purchase cohorts × 12 months: active retention % and cumulative LTV | month-offset arithmetic, observation-window guard, running `SUM() OVER` |
| [`06_market_basket_affinity.sql`](sql/06_market_basket_affinity.sql) | Product-pair support, confidence, lift | self-join on invoice, frequent-item pruning |

## Data model

```mermaid
erDiagram
    dim_date      ||--o{ fact_sales : date_key
    dim_customers ||--o{ fact_sales : customer_key
    dim_products  ||--o{ fact_sales : product_key
    fact_sales {
        int sales_line_key PK "= stg_row_id (lineage)"
        text invoice_no
        text transaction_type "Sale | Cancellation"
        int date_key FK
        int customer_key FK "0 = guest checkout"
        int product_key FK
        text country
        int quantity
        real unit_price
        real line_revenue "signed GBP"
    }
```

| Table | Rows |
|---|---:|
| `fact_sales` | 1,021,272 |
| `dim_customers` | 5,876 (incl. unknown member) |
| `dim_products` | 4,739 |
| `dim_date` | 761 |

Full definitions: [`docs/data_dictionary.md`](docs/data_dictionary.md).

## Data validation & governance

1. **Source validation** ([`scripts/download_data.py`](scripts/download_data.py)): HTTPS download from `archive.ics.uci.edu`,
   SHA-256 check, then row count (1,067,371), date range (2009-12-01 → 2011-12-09) and null rates
   (Customer ID 22.77%, Description 0.41%) are checked in plain text before anything is loaded
   ([`outputs/source_profile.md`](outputs/source_profile.md)).
2. **Cleaning audit** (DQ00–DQ08): every row gets exactly one class. Two issues were found in the source itself:
   - the two Excel sheets **both contain 1–9 Dec 2010**, so 22,523 rows (£377,488) would be double-counted by a naive load
   - 11,812 exact duplicate lines (£54,228)
3. **Reconciliation** (DQ09/DQ10): the pipeline only publishes when staged = loaded + quarantined for rows *and* £,
   and every fact row joins to its dimensions. Otherwise it exits with code 3.

| ID | Class | Rows | £ value |
|---|---|---:|---:|
| DQ02 | Sheet overlap | 22,523 | 377,488.45 |
| DQ03 | Exact duplicate | 11,812 | 54,228.42 |
| DQ04 | Bad-debt adjustment | 6 | −147,614.08 |
| DQ05 | Non-merchandise (postage, fees, manual, vouchers) | 5,794 | 75,748.71 |
| DQ06 | Stock adjustment (negative qty, not a cancellation) | 3,392 | 0.00 |
| DQ07 | Zero price | 2,572 | 0.00 |
| L1 | Loaded cancellations | 17,915 | −716,462.57 |
| L2 | Loaded guest sales | 226,761 | 2,575,278.90 |
| L3 | Loaded identified sales | 776,596 | 17,068,582.74 |

Rules, severities and root causes: [`docs/data_quality_rules.md`](docs/data_quality_rules.md). Latest scorecard: [`outputs/dq_report.md`](outputs/dq_report.md).

## How to run

Requires Python 3.10+ (SQLite is built in).

```bash
pip install -r requirements.txt
python scripts/download_data.py        # ~45 MB download, checksum + validation, ~45 s
python automation/run_pipeline.py      # audit + star schema + reports, ~40 s
python -m pytest -q                    # 6 fixture-based unit tests
```

`python automation/run_pipeline.py --reports-only` refreshes the reports without rebuilding the warehouse.
Open `data/warehouse.db` in [DB Browser for SQLite](https://sqlitebrowser.org/) or DBeaver to explore.

**Outputs** (committed for browsing):
- `outputs/reports/*.csv`: one file per `-- @report` query
- `outputs/monthly_report_pack.xlsx`: every report on its own formatted, filterable sheet, ready for Pivot Tables or Power Query
- `outputs/executive_summary.md`, `outputs/dq_report.md`, `outputs/source_profile.md`, `outputs/run_log.txt`

## Porting to PostgreSQL / Snowflake

| SQLite (used here) | PostgreSQL / Snowflake |
|---|---|
| `DATE(x, 'start of month')` | `DATE_TRUNC('month', x)` |
| `strftime('%Y-%m', d)` | `TO_CHAR(d, 'YYYY-MM')` |
| `julianday(a) - julianday(b)` | `a - b` (PG) / `DATEDIFF(day, b, a)` |
| scalar `MAX(a, b)` | `GREATEST(a, b)` |
| `GLOB '[0-9]*'` | `~ '^[0-9]'` (PG) / `REGEXP_LIKE` |

## Project structure

```
├── scripts/download_data.py            fetch, checksum and validate UCI Online Retail II
├── sql/
│   ├── 01_ddl_star_schema.sql          staging, reference, audit, star schema
│   ├── 02_data_cleaning_audit.sql      DQ00–DQ08 row classification + £ impact
│   ├── 02b_load_star_schema.sql        dims/fact load, DQ09–DQ10 reconciliation
│   ├── 03_executive_kpis.sql           monthly / quarterly / trading-year KPIs
│   ├── 04_rfm_customer_segmentation.sql
│   ├── 05_cohort_retention_matrix.sql
│   └── 06_market_basket_affinity.sql
├── automation/run_pipeline.py          orchestration, thresholds, Excel pack, executive summary
├── tests/test_sql_logic.py             fixture tests: one planted row per audit rule
├── docs/                               data dictionary, DQ rules
└── outputs/                            latest run
```
