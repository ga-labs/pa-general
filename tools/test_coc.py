#!/usr/bin/env python3
"""Local checks for the print template qbench/ma-coc-fixed.jinja2, using made-up orders.

  python tools/test_coc.py              # run the checks
  python tools/test_coc.py --html out   # also write rendered HTML previews to ./out

Renders the template in a sandboxed Jinja environment (autoescape on and off) and checks the
review fixes: every sample gets a row, assay cells, list fields, the transported-by box.
It can't check QBench's own PDF engine; use QBench's preview for that. Needs jinja2.
"""
from __future__ import annotations

import argparse
import datetime as dt
import sys
from decimal import Decimal
from pathlib import Path

from jinja2.sandbox import SandboxedEnvironment

ROOT = Path(__file__).resolve().parent.parent
TEMPLATE = ROOT / "qbench" / "ma-coc-fixed.jinja2"

KVSTORE = {
    "assay_tested": {
        "Cannabinoids": [101],
        "Terpenes": ["102"],          # string id on purpose: must still match
        "Microbials": [103, 104, 105],
        "Mycotoxins": [106],
        "Heavy Metals": [107],
        "Pesticides": [108],
        "Residual Solvents": [109],
        "Water Activity": [110],
    }
}
ASSAYS = {101: "POT", 102: "TERP", 103: "TYM", 104: "STEC", 105: "SAL", 106: "MYCO",
          107: "HM", 108: "PEST", 109: "RS", 110: "WA"}


def make_order(n_samples: int) -> dict:
    samples = []
    for i in range(1, n_samples + 1):
        ids = [101, 102] if i % 3 else [101, 103, 104, 105, 106, 108]
        if i == 2:
            ids = [101, 101, 107]  # duplicate test: abbreviation must appear once
        samples.append({
            "id": 5000 + i,
            "metrc_sample_id": f"1A40000000000000000{i:05d}",
            "metrc_batch_id": f"BATCH-{i:03d}",
            "metrc_source_id": f"1A40000000000000000{i + 500:05d}",
            "metrc_sample_type": "Flower" if i % 2 else "Concentrate",
            "sample_name": "Lemon \"Haze\" O'Brien <Indoor> & co. é" if i == 1 else f"Example Item {i}",
            "storage_conditions": "Ambient",
            "required_sample_g": Decimal("4.0"),
            "net_weight_g": Decimal("3.52"),
            "customer_sample_weight": 5 if i != 4 else None,
            "ingestion_only": None,
            "serving_size": "",
            # multi-select field: QBench hands the template a list (the old form printed "['Ethanol']")
            "extraction_solvent": ["Ethanol", "Butane"] if i == 2 else ["Ethanol"] if i % 2 == 0 else None,
            "tests": [{"assay": {"id": a, "abbreviation": ASSAYS[a]}} for a in ids],
        })
    return {
        "id": 1234,
        "metrc_manifest_id": "0001234567",
        "date_requested": dt.date(2026, 12, 3),
        "preparers_name": "Pat Example",
        "preparers_contact": "555-0100",
        "agent_number": "AG-77",
        "email_to": "lab-intake@example.com",
        "client_pickup": "Client Delivery",
        "transportation_date": dt.date(2026, 12, 4),
        "vehicle_make": "Ford",
        "vehicle_model": "Transit",
        "agent1_name": "Sam Driver",
        "agent2_name": None,
        "agent1_registration_number": "R-1001",
        # agent2_registration_number deliberately missing (undefined)
        "customer_account": {
            "customer_name": "Example Cultivation Co.",
            "license_number": "MC000000",
            "address": "1 Example Way\nSuite 2\nSpringfield, MA 01100",
            "contacts": [{"first_name": "Pat", "last_name": "Example",
                          "phone": "555-0100", "email_address": "pat@example.com"}],
        },
        "samples": samples,
    }


def render(order: dict, autoescape: bool) -> str:
    source = TEMPLATE.read_text(encoding="utf-8")
    env = SandboxedEnvironment(autoescape=autoescape)
    env.filters["get_kvstore_json"] = lambda _id: KVSTORE
    return env.from_string(source).render(order=order)


FAILURES: list[str] = []


def check(cond: bool, msg: str) -> None:
    print(("  ok   " if cond else "  FAIL ") + msg)
    if not cond:
        FAILURES.append(msg)


def check_html(page: str, order: dict, label: str) -> None:
    n = len(order["samples"])
    rows = page.count('<td class="bottom-border" style="width:12%;">') // 5
    check(rows == n, f"{label}: {n} sample rows in the table (found {rows})")
    check(f"Samples on this form: {n}" in page, f"{label}: sample count line")
    row1 = page.split(">BATCH-001</td>", 1)[1].split("</tr>", 1)[0]
    if n >= 3:
        # sample 2 has POT twice + HM: one 'POT' in the Cannabinoids cell
        row2 = page.split(">BATCH-002</td>", 1)[1].split("</tr>", 1)[0]
        check(row2.count(">POT<") == 1 and ">HM<" in row2, f"{label}: duplicate test shown once")
        # sample 3 has three micro assays: a single MB
        row3 = page.split(">BATCH-003</td>", 1)[1].split("</tr>", 1)[0]
        check(row3.count(">MB<") == 1 and ">TERP<" not in row3, f"{label}: micro column shows MB once")
    check(">TERP<" in row1, f"{label}: string kvstore id matches int assay id")
    check("Client Delivery [X]" in page, f"{label}: transported-by box ticked")
    if n >= 2:
        row2 = page.split(">BATCH-002</td>", 1)[1].split("</tr>", 1)[0]
        check(">Ethanol, Butane<" in row2 and "[&#39;" not in page and "['" not in row2,
              f"{label}: list field shown as text, not a Python list")


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--html", help="folder to write rendered HTML previews into")
    args = ap.parse_args()

    for n in (1, 10, 15, 25):
        order = make_order(n)
        for autoescape in (True, False):
            label = f"{n} samples, autoescape={'on' if autoescape else 'off'}"
            print(label)
            page = render(order, autoescape)
            check_html(page, order, label)
            if args.html and n == 25:
                out = Path(args.html)
                out.mkdir(parents=True, exist_ok=True)
                (out / f"coc-25-autoescape-{'on' if autoescape else 'off'}.html").write_text(page, encoding="utf-8")


    print(f"\n{'ALL CHECKS PASSED' if not FAILURES else f'{len(FAILURES)} FAILED'}")
    return 1 if FAILURES else 0


if __name__ == "__main__":
    sys.exit(main())
