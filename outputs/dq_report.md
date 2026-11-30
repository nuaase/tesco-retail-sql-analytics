# Data quality report

Run `20261130_052634_07e023` at 2026-11-30 05:26

Severity: **BLOCKER** stops the run; **WARN** is flagged FAIL above 0.5% of staged rows (source owner to investigate) but the rows are quarantined and the run continues; **INFO** is a known source characteristic that is handled by design.

| Check | Rule | Severity | Rows | Rate | Status |
|---|---|---|---:|---:|---|
| DQ00 | Load is not empty | BLOCKER | 0 | 0.000% | ✅ PASS |
| DQ01 | Mandatory fields present and parseable | WARN | 0 | 0.000% | ✅ PASS |
| DQ02 | No overlap between source sheets (known: 1-9 Dec 2010) | INFO | 22,523 | 2.110% | ℹ️ INFO |
| DQ03 | No exact duplicate lines within a sheet | WARN | 11,812 | 1.107% | ❌ FAIL |
| DQ04 | Accounting adjustments kept out of trading | INFO | 6 | 0.001% | ℹ️ INFO |
| DQ05 | Non-merchandise codes kept out of trading | INFO | 5,794 | 0.543% | ℹ️ INFO |
| DQ06 | No negative quantity outside cancellations | WARN | 3,392 | 0.318% | ⚠️ WARN |
| DQ07 | Unit price > 0 | WARN | 2,572 | 0.241% | ⚠️ WARN |
| DQ08 | Cancellation lines carry negative quantity | WARN | 0 | 0.000% | ✅ PASS |
| DQ09 | Row and value reconciliation (staged = loaded + quarantined) | BLOCKER | 0 | 0.000% | ✅ PASS |
| DQ10 | Every fact row joins to date, customer and product dimensions | BLOCKER | 0 | 0.000% | ✅ PASS |

## Cleaning audit (row and £ impact)

| ID | Class | Treatment | Rows | % rows | Value £ | % of gross sales £ |
|---|---|---|---:|---:|---:|---:|
| DQ02 | DQ02_SHEET_OVERLAP | Quarantined | 22,523 | 2.11% | 377,488.45 | 1.92% |
| DQ03 | DQ03_EXACT_DUPLICATE | Quarantined (first copy kept) | 11,812 | 1.11% | 54,228.42 | 0.28% |
| DQ04 | DQ04_ACCOUNTING_ADJUSTMENT | Quarantined | 6 | 0.00% | -147,614.08 | -0.75% |
| DQ05 | DQ05_NON_MERCHANDISE | Quarantined | 5,794 | 0.54% | 75,748.71 | 0.39% |
| DQ06 | DQ06_STOCK_ADJUSTMENT | Quarantined | 3,392 | 0.32% | 0.00 | 0.00% |
| DQ07 | DQ07_ZERO_PRICE | Quarantined | 2,572 | 0.24% | 0.00 | 0.00% |
| L1 | LOADED_CANCELLATION | Loaded as Cancellation (negative revenue) | 17,915 | 1.68% | -716,462.57 | -3.65% |
| L2 | LOADED_SALE_GUEST | Loaded as Sale, customer_key 0 (unattributed) | 226,761 | 21.25% | 2,575,278.90 | 13.11% |
| L3 | LOADED_SALE | Loaded as Sale | 776,596 | 72.76% | 17,068,582.74 | 86.89% |

## Load reconciliation

| | Staged | Loaded to fact_sales | Quarantined | Unexplained |
|---|---:|---:|---:|---:|
| Rows | 1,067,371 | 1,021,272 | 46,099 | 0 |
| Value £ | 19,287,250.57 | 18,927,399.07 | 359,851.50 | 0.00 |

Quarantined rows stay traceable: `audit_row_classification.stg_row_id` links each one to its staged source row (sheet + Excel row number).
