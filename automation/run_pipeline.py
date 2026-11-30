"""
End-to-end automated reporting pipeline on UCI Online Retail II.

    raw CSV -> staging -> cleaning audit (DQ01-DQ08) -> star schema -> reconciliation
            -> KPI / RFM / cohort / basket reports -> CSV + Excel pack + executive summary

Outputs (in ./outputs):
    reports/*.csv               one file per `-- @report` query in sql/
    monthly_report_pack.xlsx    every report on its own formatted, filterable sheet
    dq_report.md                data-quality scorecard and reconciliation for this run
    executive_summary.md        headline numbers, generated from the warehouse
    run_log.txt                 timings and row counts

SQL file convention: statements before the first `-- @query` / `-- @report` marker are
run as a script (DDL, inserts, views). Each marker starts one named SELECT.
`@report` results are exported; `@query` results are used internally (DQ checks).

Usage:
    python scripts/download_data.py               # once: fetch + validate the dataset
    python automation/run_pipeline.py             # full rebuild
    python automation/run_pipeline.py --reports-only
"""
from __future__ import annotations

import argparse
import csv
import re
import sqlite3
import sys
import time
import uuid
from datetime import datetime
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
SQL = ROOT / "sql"
RAW_CSV = ROOT / "data" / "raw" / "online_retail_ii.csv"
DB = ROOT / "data" / "warehouse.db"
OUT = ROOT / "outputs"

# Share of staged rows a WARN rule may fail before it is flagged FAIL for the source owner
WARN_THRESHOLD = 0.005
REPORT_FILES = ["03_executive_kpis.sql", "04_rfm_customer_segmentation.sql",
                "05_cohort_retention_matrix.sql", "06_market_basket_affinity.sql"]
MARKER = re.compile(r"^--\s*@(query|report)\s+(\w+)\s*$", re.MULTILINE)

log_lines: list[str] = []


def log(msg: str) -> None:
    line = f"[{datetime.now():%H:%M:%S}] {msg}"
    print(line)
    log_lines.append(line)


def parse_sql(path: Path) -> tuple[str, list[tuple[str, str, str]]]:
    """Split a SQL file into (setup script, [(kind, name, select_sql), ...])."""
    text = path.read_text(encoding="utf-8")
    parts = MARKER.split(text)
    setup, named = parts[0], []
    for i in range(1, len(parts), 3):
        named.append((parts[i], parts[i + 1], parts[i + 2].strip().rstrip(";")))
    return setup, named


def run_file(con: sqlite3.Connection, path: Path) -> dict[str, tuple[str, list[str], list[tuple]]]:
    setup, named = parse_sql(path)
    if setup.strip():
        con.executescript(setup)
    results = {}
    for kind, name, select in named:
        t = time.time()
        cur = con.execute(select)
        cols = [c[0] for c in cur.description]
        rows = cur.fetchall()
        results[name] = (kind, cols, rows)
        if kind == "report":
            log(f"  {name:<40} {len(rows):>6} rows  {time.time() - t:5.1f}s")
    return results


def load_staging(con: sqlite3.Connection, run_id: str) -> int:
    cols = ["invoice", "stock_code", "description", "quantity", "invoice_date", "price",
            "customer_id", "country", "source_sheet", "source_row", "load_batch_id"]
    sql = f"INSERT INTO stg_online_retail ({','.join(cols)}) VALUES ({','.join('?' * len(cols))})"
    n = 0
    with RAW_CSV.open(encoding="utf-8", newline="") as f:
        reader = csv.reader(f)
        header = next(reader)
        expected = ["Invoice", "StockCode", "Description", "Quantity", "InvoiceDate", "Price",
                    "Customer ID", "Country", "source_sheet", "source_row"]
        if header != expected:
            raise SystemExit(f"unexpected CSV header: {header}")
        batch = []
        for row in reader:
            batch.append(row + [run_id])
            if len(batch) == 100_000:
                con.executemany(sql, batch); n += len(batch); batch.clear()
        if batch:
            con.executemany(sql, batch); n += len(batch)
    con.commit()
    return n


def score_checks(con: sqlite3.Connection, run_id: str, rows: list[tuple]) -> list[dict]:
    ts = datetime.now().isoformat(timespec="seconds")
    out = []
    for check_id, name, severity, failed, total in rows:
        rate = failed / total if total else 0
        if severity == "INFO":
            status = "INFO"
        elif failed == 0:
            status = "PASS"
        elif severity == "BLOCKER" or rate > WARN_THRESHOLD:
            status = "FAIL"
        else:
            status = "WARN"
        out.append(dict(check_id=check_id, check_name=name, severity=severity,
                        failed_rows=failed, total_rows=total, rate=rate, status=status))
        con.execute("INSERT INTO dq_check_results VALUES (?,?,?,?,?,?,?,?)",
                    (run_id, ts, check_id, name, severity, failed, total, status))
        log(f"  {check_id} {status:<4} {failed:>8,} rows ({rate:7.3%})  {name}")
    con.commit()
    return out


def write_dq_report(checks: list[dict], audit: tuple, recon: tuple, run_id: str) -> None:
    icon = {"PASS": "✅ PASS", "WARN": "⚠️ WARN", "FAIL": "❌ FAIL", "INFO": "ℹ️ INFO"}
    lines = ["# Data quality report", "", f"Run `{run_id}` at {datetime.now():%Y-%m-%d %H:%M}", "",
             "Severity: **BLOCKER** stops the run; **WARN** is flagged FAIL above "
             f"{WARN_THRESHOLD:.1%} of staged rows (source owner to investigate) but the rows are "
             "quarantined and the run continues; **INFO** is a known source characteristic that is "
             "handled by design.", "",
             "| Check | Rule | Severity | Rows | Rate | Status |", "|---|---|---|---:|---:|---|"]
    for c in checks:
        lines.append(f"| {c['check_id']} | {c['check_name']} | {c['severity']} | {c['failed_rows']:,} | "
                     f"{c['rate']:.3%} | {icon[c['status']]} |")
    cols, rows = audit
    lines += ["", "## Cleaning audit (row and £ impact)", "",
              "| ID | Class | Treatment | Rows | % rows | Value £ | % of gross sales £ |",
              "|---|---|---|---:|---:|---:|---:|"]
    for r in rows:
        lines.append(f"| {r[0]} | {r[1]} | {r[2]} | {r[3]:,} | {r[4]:.2f}% | {r[5]:,.2f} | {r[6]:.2f}% |")
    cols, rows = recon
    r = rows[0]
    lines += ["", "## Load reconciliation", "",
              "| | Staged | Loaded to fact_sales | Quarantined | Unexplained |", "|---|---:|---:|---:|---:|",
              f"| Rows | {r[0]:,} | {r[1]:,} | {r[2]:,} | {r[3]:,} |",
              f"| Value £ | {r[4]:,.2f} | {r[5]:,.2f} | {r[6]:,.2f} | {r[7]:,.2f} |", "",
              "Quarantined rows stay traceable: `audit_row_classification.stg_row_id` links each one "
              "to its staged source row (sheet + Excel row number)."]
    (OUT / "dq_report.md").write_text("\n".join(lines) + "\n", encoding="utf-8")


def export_reports(results: dict) -> dict:
    (OUT / "reports").mkdir(parents=True, exist_ok=True)
    reports = {k: (c, r) for k, (kind, c, r) in results.items() if kind == "report"}
    for name, (cols, rows) in reports.items():
        with (OUT / "reports" / f"{name}.csv").open("w", newline="", encoding="utf-8") as f:
            w = csv.writer(f); w.writerow(cols); w.writerows(rows)
    return reports


def write_excel_pack(reports: dict) -> None:
    try:
        from openpyxl import Workbook
        from openpyxl.styles import Alignment, Font, PatternFill
        from openpyxl.utils import get_column_letter
    except ImportError:
        log("openpyxl not installed - skipping Excel pack")
        return
    wb = Workbook()
    wb.remove(wb.active)
    head_fill = PatternFill("solid", fgColor="1E293B")
    for name, (cols, rows) in reports.items():
        ws = wb.create_sheet(name[:31])
        ws.append(cols)
        for r in rows[:20000]:
            ws.append(list(r))
        for c in ws[1]:
            c.font = Font(bold=True, color="FFFFFF"); c.fill = head_fill
            c.alignment = Alignment(wrap_text=True, vertical="center")
        for i, col in enumerate(cols, start=1):
            sample = [len(str(r[i - 1])) for r in rows[:200]] or [0]
            ws.column_dimensions[get_column_letter(i)].width = min(max(10, len(str(col)), *sample) + 2, 45)
        ws.freeze_panes = "A2"
        ws.auto_filter.ref = ws.dimensions
    wb.save(OUT / "monthly_report_pack.xlsx")
    log("Excel report pack written -> outputs/monthly_report_pack.xlsx")


def fmt(v) -> str:
    if isinstance(v, float):
        return f"{v:,.2f}"
    if isinstance(v, int):
        return f"{v:,}"
    return "" if v is None else str(v)


def write_executive_summary(con: sqlite3.Connection) -> None:
    """Headline numbers, computed from the warehouse so the README can quote them exactly."""
    lines = ["# Executive summary (generated)", "",
             f"Generated by `automation/run_pipeline.py` at {datetime.now():%Y-%m-%d %H:%M}. "
             "Every figure below is recomputed from `data/warehouse.db` on each run.", ""]
    for name, view in [("Revenue audit and leakage", "(SELECT metric, value, pct FROM v_exec_headline ORDER BY ord)"),
                       ("Trading year comparison (Dec-Nov years)", "v_exec_trading_years"),
                       ("Customer concentration (Pareto)", "v_exec_pareto"),
                       ("RFM tiers", "v_exec_rfm_tiers"),
                       ("At-Risk High Value recovery scenarios", "v_exec_recovery"),
                       ("Month-1 to Month-3 retention drop-off", "v_exec_retention"),
                       ("Top 5 high-lift bundles", "v_exec_top_bundles")]:
        cur = con.execute(f"SELECT * FROM {view}")
        cols = [c[0] for c in cur.description]
        lines += [f"## {name}", "", "| " + " | ".join(cols) + " |", "|" + "---|" * len(cols)]
        lines += ["| " + " | ".join(fmt(v) for v in r) + " |" for r in cur.fetchall()]
        lines.append("")
    (OUT / "executive_summary.md").write_text("\n".join(lines), encoding="utf-8")
    log("executive summary written -> outputs/executive_summary.md")


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--reports-only", action="store_true")
    args = ap.parse_args()
    OUT.mkdir(exist_ok=True)
    run_id = f"{datetime.now():%Y%m%d_%H%M%S}_{uuid.uuid4().hex[:6]}"
    start = time.time()
    log(f"pipeline run {run_id}")
    results: dict = {}

    if not args.reports_only:
        if not RAW_CSV.exists():
            log("raw data missing - run: python scripts/download_data.py")
            return 1
        DB.unlink(missing_ok=True)          # full rebuild: idempotent and re-runnable
    con = sqlite3.connect(DB)
    con.execute("PRAGMA journal_mode = OFF")
    con.execute("PRAGMA synchronous = OFF")

    if not args.reports_only:
        run_file(con, SQL / "01_ddl_star_schema.sql")
        t = time.time()
        n = load_staging(con, run_id)
        log(f"staged {n:,} rows -> stg_online_retail ({time.time() - t:.1f}s)")

        log("cleaning audit")
        res = run_file(con, SQL / "02_data_cleaning_audit.sql")
        con.commit()
        checks = score_checks(con, run_id, res["dq_checks"][2])
        if any(c["status"] == "FAIL" and c["severity"] == "BLOCKER" for c in checks):
            log("BLOCKER check failed - stopping before publishing reports")
            return 2
        results.update(res)

        t = time.time()
        res = run_file(con, SQL / "02b_load_star_schema.sql")
        con.commit()
        post = score_checks(con, run_id, res["dq_post_load"][2])
        recon = res["r02b_load_reconciliation"]
        r = recon[2][0]
        log(f"star schema loaded ({time.time() - t:.1f}s): staged={r[0]:,} loaded={r[1]:,} "
            f"quarantined={r[2]:,} unexplained_rows={r[3]:,} unexplained_gbp={r[7]:,.2f}")
        if any(c["status"] == "FAIL" for c in post):
            log("reconciliation / integrity failed - nothing published")
            return 3
        results.update(res)
        write_dq_report(checks + post, results["r02_cleaning_audit"][1:], recon[1:], run_id)
        con.commit()
    else:
        for f in ["02_data_cleaning_audit.sql", "02b_load_star_schema.sql"]:
            _, named = parse_sql(SQL / f)
            for kind, name, select in named:
                if kind == "report":
                    cur = con.execute(select)
                    results[name] = (kind, [c[0] for c in cur.description], cur.fetchall())

    log("running reports")
    for f in REPORT_FILES:
        results.update(run_file(con, SQL / f))
    con.commit()
    reports = export_reports(results)
    write_excel_pack(reports)
    write_executive_summary(con)
    con.close()
    log(f"done in {time.time() - start:.1f}s")
    (OUT / "run_log.txt").write_text("\n".join(log_lines) + "\n", encoding="utf-8")
    return 0


if __name__ == "__main__":
    sys.exit(main())
