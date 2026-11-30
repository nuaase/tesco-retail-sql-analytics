# Data dictionary

Built by [`sql/01_ddl_star_schema.sql`](../sql/01_ddl_star_schema.sql) and loaded by
[`sql/02b_load_star_schema.sql`](../sql/02b_load_star_schema.sql). Row counts are from the latest pipeline run.

Source: UCI Online Retail II (DOI [10.24432/C5CG6D](https://doi.org/10.24432/C5CG6D), CC BY 4.0), the transactions
of a UK-based online retailer of giftware, many of whose customers are wholesalers. 1 Dec 2009 to 9 Dec 2011.

```mermaid
erDiagram
    dim_date      ||--o{ fact_sales : date_key
    dim_customers ||--o{ fact_sales : customer_key
    dim_products  ||--o{ fact_sales : product_key
    stg_online_retail ||--|| audit_row_classification : stg_row_id
    audit_row_classification ||--o| fact_sales : "sales_line_key = stg_row_id"
```

## `fact_sales`: one row per audited invoice line  ·  **1,021,272 rows**

| Column | Type | Description |
|---|---|---|
| `sales_line_key` | INTEGER PK | Surrogate key; equals `stg_row_id`, so each line traces back to its source sheet and Excel row |
| `invoice_no` | TEXT | Source `Invoice`; cancellations start with `C` |
| `transaction_type` | TEXT | `Sale` or `Cancellation` |
| `date_key` | INTEGER FK | `yyyymmdd` → `dim_date` |
| `invoice_ts` | TEXT | Invoice timestamp `YYYY-MM-DD HH:MM:SS` |
| `customer_key` | INTEGER FK | → `dim_customers`; `0` = guest checkout (no Customer ID in source) |
| `product_key` | INTEGER FK | → `dim_products` |
| `country` | TEXT | Invoice country (kept on the fact because guests have no customer row) |
| `quantity` | INTEGER | Units; negative on cancellations |
| `unit_price` | REAL | GBP per unit, always > 0 after the audit |
| `line_revenue` | REAL | `quantity × unit_price`, signed GBP. Sum = audited net revenue |

## `dim_customers`  ·  **5,876 rows** (5,875 customers + 1 unknown member)

| Column | Type | Description |
|---|---|---|
| `customer_key` | INTEGER PK | Surrogate key; `0` = `Unknown` (guest checkouts) |
| `customer_id` | TEXT UNIQUE | Natural key from the source `Customer ID` |
| `country` | TEXT | Most frequent invoicing country for the customer |
| `first_order_date` / `last_order_date` | DATE | First and last `Sale` invoice |
| `is_guest` | INTEGER | 1 only for the unknown member |

## `dim_products`  ·  **4,739 rows**

| Column | Type | Description |
|---|---|---|
| `product_key` | INTEGER PK | Surrogate key |
| `stock_code` | TEXT UNIQUE | Natural key, upper-cased and trimmed |
| `description` | TEXT | Most frequent description seen for the code (`Unknown` if never described) |
| `first_sold_date` / `last_sold_date` | DATE | First and last `Sale` line |

## `dim_date`  ·  **761 rows** (2009-12-01 to 2011-12-31, recursive CTE)

| Column | Description |
|---|---|
| `date_key`, `calendar_date` | `yyyymmdd` key and ISO date |
| `year`, `quarter`, `month`, `month_start`, `month_label`, `day_of_week` | Calendar attributes (`day_of_week` 0 = Sunday) |
| `trading_year` | Dec–Nov year: `TY2010` = Dec-2009..Nov-2010, `TY2011` = Dec-2010..Nov-2011, so both comparison years are 12 full months |
| `is_partial_month` | 1 for Dec-2011 (data ends 9 Dec) |

## Audit and analysis tables

| Table | Grain | Built by |
|---|---|---|
| `stg_online_retail` | raw source row, all TEXT (1,067,371) | pipeline loader |
| `ref_non_merch_codes` | stock code that is not merchandise | `01` |
| `audit_row_classification` | staged row → audit class, loaded flag, £ value | `02` |
| `audit_cleaning_summary` | audit class (rows, %, £, % of gross) | `02` |
| `dq_check_results` | rule × run (status history) | pipeline |
| `rfm_customer_scores` | identified customer with ≥ 1 sale (5,852) | `04` |
| `cohort_activity`, `cohort_retention_long` | customer × month / cohort × month offset | `05` |
| `basket_items`, `basket_pairs` | invoice × product / product pair with lift > 1.5 | `06` |
