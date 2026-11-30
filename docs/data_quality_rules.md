# Data quality rules

The rules live in [`sql/02_data_cleaning_audit.sql`](../sql/02_data_cleaning_audit.sql) (row classification) and
[`sql/02b_load_star_schema.sql`](../sql/02b_load_star_schema.sql) (post-load checks). They run on every load, before
anything reaches the reporting tables. Each staged row gets exactly one class (first matching rule wins).

**Severity**
- `BLOCKER`: the pipeline stops and no reports are published (exit code 2 or 3).
- `WARN`: rows are quarantined and logged. The rule is flagged **FAIL** when more than **0.5 %** of staged rows break it
  (`WARN_THRESHOLD` in `automation/run_pipeline.py`), which tells the source-system owner to investigate.
- `INFO`: a known characteristic of the source that is handled by design (e.g. the overlapping sheets).

| ID | Dimension | Rule | Logic | Treatment | Root cause found in this dataset |
|---|---|---|---|---|---|
| DQ00 | Volume | Load not empty | `COUNT(*) > 0` | **Stop pipeline** | Upstream extract failed |
| DQ01 | Completeness / validity | Mandatory fields present and parseable | invoice, stock code, ISO date, numeric quantity and price | Quarantine | None found (0 rows) |
| DQ02 | Uniqueness | No overlap between source sheets | sheet `Year 2009-2010` rows dated ≥ 2010-12-01 | Quarantine (sheet `Year 2010-2011` copy kept) | The two Excel sheets both contain 1–9 Dec 2010 (22,523 identical rows, £377k) |
| DQ03 | Uniqueness | No exact duplicate lines | `ROW_NUMBER()` over all columns within a sheet > 1 | Keep first, quarantine copies | Same line keyed twice on an invoice |
| DQ04 | Consistency | Accounting adjustments out of trading | invoice starts with `A` | Quarantine | Bad-debt write-offs (stock code `B`) |
| DQ05 | Consistency | Non-merchandise out of trading | code in `ref_non_merch_codes` or `GIFT_%` | Quarantine | Postage, carriage, fees, manual adjustments, discounts, samples, vouchers, test items |
| DQ06 | Validity | No negative quantity outside cancellations | `quantity <= 0` and invoice not `C%` | Quarantine | Stock write-offs / adjustments with £0 price |
| DQ07 | Validity | Unit price > 0 | `price <= 0` | Quarantine | Free-of-charge or adjustment lines |
| DQ08 | Consistency | Cancellations carry negative quantity | `C%` invoice with `quantity >= 0` | Quarantine | None found (0 rows) |
| DQ09 | Reconciliation | Staged = loaded + quarantined | row count **and** £ value tie out exactly | **Stop pipeline** | — |
| DQ10 | Integrity | Every fact row joins to its dimensions | `NOT EXISTS` on date, customer, product | **Stop pipeline** | — |

Rows that are **loaded** are also classified so their impact is visible:

| Class | Meaning |
|---|---|
| `LOADED_SALE` | Sale with a Customer ID |
| `LOADED_SALE_GUEST` | Sale with no Customer ID → `customer_key = 0`; counted in revenue, excluded from RFM and cohorts |
| `LOADED_CANCELLATION` | `C` invoice → `transaction_type = 'Cancellation'`, negative revenue (the leakage measure) |

## Reconciliation
After the star schema is built, `v_load_reconciliation` must show 0 unexplained rows and £0.00 unexplained value:

```
staged rows   = rows in fact_sales + quarantined rows
staged £      = £ in fact_sales    + quarantined £
```

## Audit trail
- `audit_row_classification`: every staged row with its class, so any quarantined row can be traced back to its sheet and Excel row number via `stg_online_retail`.
- `dq_check_results`: one row per rule per run (run id, timestamp, rows, status).

## Changing a rule
1. Edit the `CASE` in `02_data_cleaning_audit.sql` (and the `rules` list under `-- @query dq_checks`).
2. Add or adjust the planted row in `tests/test_sql_logic.py` (`ROWS`, last column = expected class).
3. Update this table.
