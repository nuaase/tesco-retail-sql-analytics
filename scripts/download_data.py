"""
Download, verify and profile the UCI Online Retail II dataset.

Source  : UCI Machine Learning Repository, "Online Retail II" (Chen, 2019)
DOI     : https://doi.org/10.24432/C5CG6D      Licence: CC BY 4.0
File    : https://archive.ics.uci.edu/static/public/502/online+retail+ii.zip

Steps
    1. download the zip over HTTPS from archive.ics.uci.edu (skipped if already present)
    2. verify the SHA-256 checksum of the zip
    3. read both Excel sheets as plain text/number columns (no macros, no code)
    4. validate row count, date range and null rates, and print them in plain text
    5. write data/raw/online_retail_ii.csv (+ source_sheet, source_row) and outputs/source_profile.md

Usage:
    python scripts/download_data.py
"""
from __future__ import annotations

import hashlib
import sys
import urllib.request
import zipfile
from pathlib import Path

import pandas as pd

ROOT = Path(__file__).resolve().parents[1]
RAW = ROOT / "data" / "raw"
OUT = ROOT / "outputs"

URL = "https://archive.ics.uci.edu/static/public/502/online+retail+ii.zip"
ZIP = RAW / "online_retail_ii.zip"
XLSX_NAME = "online_retail_II.xlsx"
CSV = RAW / "online_retail_ii.csv"

EXPECTED_SHA256 = "572e36277c2390fbfde10664750731e0a86f55e33470d91919085f0408e67bfb"
EXPECTED_ROWS = 1_067_371          # published row count (both sheets)
EXPECTED_MIN_DATE = "2009-12-01"
EXPECTED_MAX_DATE = "2011-12-09"
EXPECTED_COLUMNS = ["Invoice", "StockCode", "Description", "Quantity",
                    "InvoiceDate", "Price", "Customer ID", "Country"]


def sha256(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


def main() -> int:
    RAW.mkdir(parents=True, exist_ok=True)
    OUT.mkdir(exist_ok=True)

    if not ZIP.exists():
        print(f"downloading {URL}")
        urllib.request.urlretrieve(URL, ZIP)
    digest = sha256(ZIP)
    if digest != EXPECTED_SHA256:
        print(f"checksum mismatch: {digest}")
        return 1
    print(f"sha256 ok  {digest}")

    with zipfile.ZipFile(ZIP) as z:
        names = z.namelist()
        if names != [XLSX_NAME]:
            print(f"unexpected archive contents: {names}")
            return 1
        z.extract(XLSX_NAME, RAW)

    sheets = pd.read_excel(RAW / XLSX_NAME, sheet_name=None, engine="openpyxl",
                           dtype={"Invoice": str, "StockCode": str, "Description": str, "Country": str})
    frames = []
    for name, df in sheets.items():
        if list(df.columns) != EXPECTED_COLUMNS:
            print(f"unexpected columns in sheet {name}: {list(df.columns)}")
            return 1
        df = df.copy()
        df["source_sheet"] = name
        df["source_row"] = range(2, len(df) + 2)       # Excel row number (row 1 = header)
        frames.append(df)
    df = pd.concat(frames, ignore_index=True)
    df["Customer ID"] = df["Customer ID"].astype("Int64").astype(str).replace("<NA>", "")

    rows = len(df)
    dmin, dmax = df["InvoiceDate"].min(), df["InvoiceDate"].max()
    nulls = df[EXPECTED_COLUMNS].replace("", pd.NA).isna().mean()
    checks = [
        ("row count", f"{rows:,}", f"{EXPECTED_ROWS:,}", rows == EXPECTED_ROWS),
        ("min date", f"{dmin:%Y-%m-%d}", EXPECTED_MIN_DATE, f"{dmin:%Y-%m-%d}" == EXPECTED_MIN_DATE),
        ("max date", f"{dmax:%Y-%m-%d}", EXPECTED_MAX_DATE, f"{dmax:%Y-%m-%d}" == EXPECTED_MAX_DATE),
    ]
    lines = ["# Source profile: UCI Online Retail II", "",
             f"File `{XLSX_NAME}` from `{URL}`  ", f"SHA-256 of zip: `{digest}`", "",
             "| Check | Observed | Expected | Result |", "|---|---:|---:|---|"]
    for name, obs, exp, ok in checks:
        print(f"{name:<10} {obs:>12}  expected {exp:>12}  {'OK' if ok else 'MISMATCH'}")
        lines.append(f"| {name} | {obs} | {exp} | {'✅' if ok else '❌'} |")
    lines += ["", "| Sheet | Rows |", "|---|---:|"]
    lines += [f"| {n} | {len(s):,} |" for n, s in sheets.items()]
    lines += ["", "| Column | Null / blank rate |", "|---|---:|"]
    for col, rate in nulls.items():
        print(f"null rate  {col:<12} {rate:7.2%}")
        lines.append(f"| {col} | {rate:.2%} |")
    (OUT / "source_profile.md").write_text("\n".join(lines) + "\n", encoding="utf-8")

    if not all(ok for *_, ok in checks):
        print("source validation failed - not writing CSV")
        return 2
    df.to_csv(CSV, index=False, date_format="%Y-%m-%d %H:%M:%S")
    print(f"wrote {CSV.relative_to(ROOT)}  ({rows:,} rows)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
