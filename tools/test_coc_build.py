#!/usr/bin/env python3
"""Checks for tools/coc_build.py.

  python tools/test_coc_build.py

Runs on made-up API responses (no network). If the real responses saved under private/
are present, also builds from them and checks the result against the schema; those files
hold customer data and are git-ignored, so that part is skipped elsewhere.
"""
from __future__ import annotations

import json
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(Path(__file__).resolve().parent))
import coc_build  # noqa: E402

CONFIG = json.loads((ROOT / "config" / "ma.json").read_text(encoding="utf-8"))
SCHEMA = json.loads((ROOT / "coc-app" / "coc-schema.json").read_text(encoding="utf-8"))
FAILURES: list[str] = []


def check(cond: bool, msg: str) -> None:
    print(("  ok   " if cond else "  FAIL ") + msg)
    if not cond:
        FAILURES.append(msg)


# ---------------------------------------------------------------- minimal schema check
# Enough of JSON Schema for this contract: $ref, type, const, enum, required,
# properties, additionalProperties, items.

def schema_errors(value, schema, path="$") -> list[str]:
    while "$ref" in schema:
        schema = SCHEMA["$defs"][schema["$ref"].split("/")[-1]]
    errs = []
    types = schema.get("type")
    if types:
        types = types if isinstance(types, list) else [types]
        py = {"string": str, "integer": int, "number": (int, float), "boolean": bool,
              "object": dict, "array": list, "null": type(None)}
        ok = any(isinstance(value, py[t]) and not (t in ("integer", "number") and isinstance(value, bool))
                 for t in types)
        if not ok:
            return [f"{path}: expected {types}, got {type(value).__name__}"]
    if "const" in schema and value != schema["const"]:
        errs.append(f"{path}: expected {schema['const']!r}")
    if "enum" in schema and value not in schema["enum"]:
        errs.append(f"{path}: {value!r} not in {schema['enum']}")
    if isinstance(value, dict):
        props = schema.get("properties", {})
        for req in schema.get("required", []):
            if req not in value:
                errs.append(f"{path}: missing {req}")
        for k, v in value.items():
            if k in props:
                errs += schema_errors(v, props[k], f"{path}.{k}")
            elif schema.get("additionalProperties") is False:
                errs.append(f"{path}: unexpected key {k!r}")
            elif isinstance(schema.get("additionalProperties"), dict):
                errs += schema_errors(v, schema["additionalProperties"], f"{path}.{k}")
    if isinstance(value, list) and "items" in schema:
        for i, v in enumerate(value):
            errs += schema_errors(v, schema["items"], f"{path}[{i}]")
    return errs


# ---------------------------------------------------------------- fixtures (made up)

def fake_order(with_tests: bool = True) -> dict:
    def test(aid, abbr):
        return {"assay_id": aid, "assay": {"id": aid, "abbreviation": abbr, "title": abbr}}
    samples = [
        {"id": 9001, "custom_formatted_id": "TST9001", "metrc_sample_id": "1A4000000000000000000001",
         "metrc_batch_id": "B-1", "metrc_source_id": "1A4000000000000000000501", "metrc_sample_type": "Flower",
         "sample_name": "Lemon \"Haze\" O'Brien <Indoor> & co. é", "storage_conditions": None,
         "required_sample_g": None, "net_weight_g": "4.3", "customer_sample_weight": 5.0,
         "ingestion_only": True, "serving_size": "", "extraction_solvent": ["Ethanol", "Butane"],
         "tests": [test(24, "TAC-PLA"), test(1, "CN"), test(20, "COL-PLA"), test(7, "MST")] if with_tests else []},
        {"id": 9002, "custom_formatted_id": "TST9002", "metrc_sample_id": "1A4000000000000000000002",
         "metrc_batch_id": "B-2", "metrc_source_id": None, "metrc_sample_type": "Concentrate",
         "sample_name": "Example Item 2", "net_weight_g": "1.0", "ingestion_only": False,
         "extraction_solvent": [], "tests": [test(4, "PG"), test(4, "PG")] if with_tests else []},
    ]
    return {"id": 4242, "custom_formatted_id": "TST4242", "customer_account_id": 77,
            "metrc_manifest_id": "0001234567", "date_cust_requested": "12/03/2026",
            "date_received": "12/04/2026 09:00 AM", "preparers_name": "Pat Example",
            "agent1_name": "Sam Driver", "agent2_name": None, "special_instructions": "Rush",
            "customer_intake_notes": "", "client_pickup": "Client Delivery",
            "last_updated": "1796070632", "samples": samples}


FAKE_CUSTOMER = {"_self": "/qbench/api/v2/customers/77", "_type": "CUSTOMER",
                 "data": {"id": 77, "customer_name": "Example Cultivation Co.", "license_number": "MC000000",
                          "address": "1 Example Way\nSpringfield, MA 01100\n", "phone": "555-0100"}}
FAKE_CONTACTS = {"data": [{"id": 5, "first_name": "Pat", "last_name": "Example", "phone": None,
                           "mobile": "555-0101", "email_address": "pat@example.com"},
                          {"id": 6, "first_name": "Second", "last_name": "Contact"}],
                 "page_number": 1, "total_count": 2, "total_pages": 1}


def main() -> int:
    print("value conversion")
    t = coc_build.text
    check(t(["Ethanol", "Butane"]) == "Ethanol, Butane" and t([]) is None, "lists joined, empty list is null")
    check(t(True) == "Yes" and t(False) is None, "checkbox: True -> Yes, False -> null")
    check(t("  ") is None and t(None) is None and t(0) == "0" and t(4.3) == "4.3", "blanks null, numbers as text")

    print("made-up order with tests")
    doc, warnings = coc_build.build_document(
        fake_order(), coc_build._unwrap(FAKE_CUSTOMER), coc_build._unwrap(FAKE_CONTACTS, many=True),
        CONFIG, generated_at="2026-12-03T12:00:00+00:00")
    errs = schema_errors(doc, SCHEMA["$defs"]["CocDocument"])
    check(not errs, "matches CocDocument schema" + (f": {errs[:5]}" if errs else ""))
    o, c = doc["order"], doc["order"]["customer"]
    check(o["id"] == "4242" and o["display_id"] == "TST4242", "order id and display id")
    check(o["date_requested"] == "12/03/2026", "date_requested comes from date_cust_requested")
    check(o["special_instructions"] == "Rush" and o["customer_intake_notes"] is None, "notes fields")
    check(c["name"] == "Example Cultivation Co." and c["license_number"] == "MC000000", "customer name and CCC number")
    check(c["address_lines"] == ["1 Example Way", "Springfield, MA 01100"], "address split, blank line dropped")
    check([x["id"] for x in c["contacts"]] == ["6", "5"], "every contact listed for the dropdown, sorted by last name")
    check(c["contacts"][1] == {"id": "5", "first_name": "Pat", "last_name": "Example", "phone": "555-0101",
                               "email": "pat@example.com"}, "contact fields; mobile used when phone is empty")
    s1, s2 = doc["samples"]
    check(s1["sample_name"] == fake_order()["samples"][0]["sample_name"], "quotes, <, &, accents kept")
    check(s1["extraction_solvent"] == "Ethanol, Butane" and s2["extraction_solvent"] is None, "extraction solvent")
    check(s1["ingestion_only"] == "Yes" and s2["ingestion_only"] is None, "ingestion only")
    check(s1["gross_weight_g"] == "5.0" and s1["serving_size"] is None, "gross weight from customer_sample_weight")
    check(s1["requested_columns"] == ["Potency", "Microbials"], "columns in form order, micro assays grouped")
    check(s2["requested_columns"] == ["Pesticides"], "duplicate tests give one column")
    check([x["key"] for x in doc["assay_columns"]][:3] == ["Potency", "Terpenes", "Microbials"], "column order from config")
    check(any("assay 7" in w for w in warnings), "warns about an assay with no form column")
    check(doc["source"]["location"] == "ma" and doc["source"]["order_last_updated"] == "1796070632", "source info")

    print("made-up order as the app will see it (no tests yet)")
    doc2, warnings2 = coc_build.build_document(fake_order(with_tests=False), coc_build._unwrap(FAKE_CUSTOMER),
                                               [], CONFIG)
    check(all(s["requested_columns"] == [] and s["tests"] == [] for s in doc2["samples"]), "no tests: nothing requested")
    check(doc2["order"]["customer"]["contacts"] == [], "no contacts: empty list")
    check(not schema_errors(doc2, SCHEMA["$defs"]["CocDocument"]), "still matches the schema")
    check(not warnings2, "no warnings")

    print("mismatches are reported")
    bad_customer = dict(coc_build._unwrap(FAKE_CUSTOMER), id=78)
    _, w3 = coc_build.build_document(fake_order(False), bad_customer, [], CONFIG)
    check(any("does not match" in w for w in w3), "customer id that doesn't match the order")
    _, w4 = coc_build.build_document(fake_order(False), None, [], CONFIG)
    check(any("no customer record" in w for w in w4), "missing customer")

    print("config")
    seen = {}
    dupes = [a for col in CONFIG["assay_columns"] for a in col["assay_ids"] if seen.setdefault(a, col["key"]) != col["key"]]
    check(not dupes, "no assay id in two columns")

    private = ROOT / "private"
    order_file, customer_file = private / "order-return.json", private / "customer-return.json"
    if order_file.exists() and customer_file.exists():
        print("real saved responses (private/)")
        order = json.loads(order_file.read_text(encoding="utf-8"))
        customer = coc_build._unwrap(json.loads(customer_file.read_text(encoding="utf-8")))
        doc, warnings = coc_build.build_document(order, customer, None, CONFIG)
        errs = schema_errors(doc, SCHEMA["$defs"]["CocDocument"])
        check(not errs, "real order matches the schema" + (f": {errs[:5]}" if errs else ""))
        check(len(doc["samples"]) == len(order["samples"]), f"all {len(order['samples'])} samples kept")
        size = len(json.dumps(doc))
        check(size < 500_000, f"document is small enough for the app ({size // 1024} KB)")
        for w in warnings:
            print(f"       warning: {w}")
    else:
        print("skip real-data checks (private/ responses not present)")

    print(f"\n{'ALL CHECKS PASSED' if not FAILURES else f'{len(FAILURES)} FAILED'}")
    return 1 if FAILURES else 0


if __name__ == "__main__":
    sys.exit(main())
