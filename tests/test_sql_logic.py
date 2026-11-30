"""
Unit tests for the SQL layer, using small hand-built fixtures in an in-memory SQLite
database. Each fixture row is planted to hit exactly one audit rule, so the tests prove
the cleaning audit, reconciliation, KPI and basket logic behave as documented.

Run:  python -m pytest -q
"""
import sqlite3
import sys
from pathlib import Path

import pytest

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "automation"))
from run_pipeline import parse_sql  # noqa: E402

SQL = ROOT / "sql"
S1, S2 = "Year 2009-2010", "Year 2010-2011"

#   invoice  stock          description        qty   timestamp              price    cust     country          sheet  expected class
ROWS = [
    ("100",  "85123A",       "HEART HOLDER",     "6", "2010-01-05 10:00:00", "2.50",  "12345", "United Kingdom", S1, "LOADED_SALE"),
    ("100",  "85123A",       "HEART HOLDER",     "6", "2010-01-05 10:00:00", "2.50",  "12345", "United Kingdom", S1, "DQ03_EXACT_DUPLICATE"),
    ("100",  "POST",         "POSTAGE",          "1", "2010-01-05 10:00:00", "18.00", "12345", "United Kingdom", S1, "DQ05_NON_MERCHANDISE"),
    ("C101", "85123A",       "HEART HOLDER",    "-2", "2010-01-06 11:00:00", "2.50",  "12345", "United Kingdom", S1, "LOADED_CANCELLATION"),
    ("102",  "22423",        "CAKESTAND",        "1", "2010-01-07 12:00:00", "12.75", "",      "France",         S1, "LOADED_SALE_GUEST"),
    ("103",  "22423",        "",               "-10", "2010-01-08 13:00:00", "0",     "",      "United Kingdom", S1, "DQ06_STOCK_ADJUSTMENT"),
    ("104",  "22423",        "CAKESTAND",        "5", "2010-01-08 14:00:00", "0",     "",      "United Kingdom", S1, "DQ07_ZERO_PRICE"),
    ("A105", "B",            "Adjust bad debt",  "1", "2010-01-09 15:00:00", "-500",  "",      "United Kingdom", S1, "DQ04_ACCOUNTING_ADJUSTMENT"),
    ("200",  "85123A",       "HEART HOLDER",     "3", "2010-12-02 09:00:00", "2.50",  "12345", "United Kingdom", S1, "DQ02_SHEET_OVERLAP"),
    ("200",  "85123A",       "HEART HOLDER",     "3", "2010-12-02 09:00:00", "2.50",  "12345", "United Kingdom", S2, "LOADED_SALE"),
    ("201",  "gift_0001_20", "voucher",          "1", "2010-12-03 10:00:00", "16.67", "12345", "United Kingdom", S2, "DQ05_NON_MERCHANDISE"),
    ("",     "85123A",       "HEART HOLDER",     "1", "2010-12-03 11:00:00", "2.50",  "12345", "United Kingdom", S2, "DQ01_MISSING_OR_INVALID"),
    ("C202", "85123A",       "HEART HOLDER",     "2", "2010-12-04 12:00:00", "2.50",  "12345", "United Kingdom", S2, "DQ08_INVALID_CANCELLATION"),
]


def run(con, name):
    setup, named = parse_sql(SQL / name)
    con.executescript(setup)
    return {n: con.execute(q).fetchall() for _, n, q in named}


@pytest.fixture()
def con():
    c = sqlite3.connect(":memory:")
    run(c, "01_ddl_star_schema.sql")
    c.executemany(
        "INSERT INTO stg_online_retail (invoice, stock_code, description, quantity, invoice_date, price,"
        " customer_id, country, source_sheet, source_row, load_batch_id) VALUES (?,?,?,?,?,?,?,?,?,?,'test')",
        [r[:9] + (str(i + 2),) for i, r in enumerate(ROWS)])
    yield c
    c.close()


def test_each_row_hits_its_planted_rule(con):
    run(con, "02_data_cleaning_audit.sql")
    got = [r[0] for r in con.execute("SELECT audit_class FROM audit_row_classification ORDER BY stg_row_id")]
    assert got == [r[9] for r in ROWS]


def test_dq_scorecard_counts(con):
    res = run(con, "02_data_cleaning_audit.sql")
    counts = {r[0]: r[3] for r in res["dq_checks"]}
    assert counts == {"DQ00": 0, "DQ01": 1, "DQ02": 1, "DQ03": 1, "DQ04": 1,
                      "DQ05": 2, "DQ06": 1, "DQ07": 1, "DQ08": 1}


def test_star_schema_reconciles_rows_and_value(con):
    run(con, "02_data_cleaning_audit.sql")
    res = run(con, "02b_load_star_schema.sql")
    staged, loaded, quarantined, unexplained, s_gbp, l_gbp, q_gbp, u_gbp = res["r02b_load_reconciliation"][0]
    assert (staged, loaded, quarantined, unexplained) == (13, 4, 9, 0)
    assert u_gbp == 0
    assert all(r[3] == 0 for r in res["dq_post_load"])          # DQ09, DQ10 pass


def test_net_revenue_guest_key_and_dimensions(con):
    run(con, "02_data_cleaning_audit.sql")
    run(con, "02b_load_star_schema.sql")
    # 6 x 2.50 - 2 x 2.50 + 12.75 + 3 x 2.50
    assert con.execute("SELECT ROUND(SUM(line_revenue), 2) FROM fact_sales").fetchone()[0] == 30.25
    assert con.execute("SELECT customer_key FROM fact_sales WHERE invoice_no = '102'").fetchone()[0] == 0
    assert con.execute("SELECT COUNT(*) FROM dim_customers").fetchone()[0] == 2   # Unknown + 12345
    assert con.execute("SELECT description FROM dim_products WHERE stock_code = '85123A'").fetchone()[0] == "HEART HOLDER"


def test_kpis_use_ratio_of_sums(con):
    run(con, "02_data_cleaning_audit.sql")
    run(con, "02b_load_star_schema.sql")
    res = run(con, "03_executive_kpis.sql")
    jan = [r for r in res["r03a_monthly_kpis"] if r[1] == "2010-01"][0]
    gross, cancels, net, orders = jan[4], jan[5], jan[6], jan[7]
    assert (gross, cancels, net, orders) == (27.75, 5.0, 22.75, 2)
    assert jan[11] == round(27.75 / 2, 2)                          # ABV = gross / orders
    assert jan[13] == round(100 * 5.0 / 27.75, 2)                  # cancellation rate


def test_basket_lift_support_confidence():
    c = sqlite3.connect(":memory:")
    run(c, "01_ddl_star_schema.sql")
    c.execute("INSERT INTO dim_date (date_key, calendar_date, year, quarter, month, month_start, month_label,"
              " day_of_week) VALUES (20100105, '2010-01-05', 2010, 1, 1, '2010-01-01', '2010-01', 2)")
    c.execute("INSERT INTO dim_customers VALUES (0, 'Unknown', 'Unknown', NULL, NULL, 1)")
    c.executemany("INSERT INTO dim_products (product_key, stock_code, description) VALUES (?,?,?)",
                  [(1, "A", "ITEM A"), (2, "B", "ITEM B"), (3, "C", "ITEM C")])
    baskets = {"1": [1, 2], "2": [1, 2], "3": [3], "4": [3]}
    rows, k = [], 0
    for inv, items in baskets.items():
        for p in items:
            k += 1
            rows.append((k, inv, "Sale", 20100105, "2010-01-05 10:00:00", 0, p, "UK", 1, 1.0, 1.0))
    c.executemany("INSERT INTO fact_sales VALUES (?,?,?,?,?,?,?,?,?,?,?)", rows)
    res = run(c, "06_market_basket_affinity.sql")
    rules = res["r06a_basket_affinity_rules"]
    assert len(rules) == 1
    _, a, _, b, pair, support, conf_ab, conf_ba, lift = rules[0]
    assert (a, b, pair, support, conf_ab, conf_ba, lift) == ("ITEM A", "ITEM B", 2, 50.0, 100.0, 100.0, 2.0)
