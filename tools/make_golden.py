#!/usr/bin/env python3
"""Make the golden files the Swift CocCore tests compare against, from made-up orders.

  python tools/make_golden.py           # write coc-app/CocCore/Tests/CocCoreTests/Golden
  python tools/make_golden.py --check   # only check that the files there are up to date

The outputs come from the reference scripts themselves (coc_build.py and coc_push.py), so a Swift
result that matches them behaves the same. What each file holds: README.md in that folder.
Run it again after a change to config/*.json or a bug fix in the reference scripts, and read the
diff before committing. Everything here is made up: never copy values from private/.
"""
from __future__ import annotations

import argparse
import copy
import json
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(Path(__file__).resolve().parent))
import coc_build  # noqa: E402
import coc_hash  # noqa: E402
import coc_push  # noqa: E402
from coc_config import SCHEMA, schema_errors, strip_notes  # noqa: E402
from test_coc_push import FakeQBench  # noqa: E402

GOLDEN = ROOT / "coc-app" / "CocCore" / "Tests" / "CocCoreTests" / "Golden"
CONFIG_VERSION = "20261224T000000Z"
GENERATED_AT = "2026-12-24T12:00:00+00:00"
FILLED_AT = "2026-12-24T15:30:00+00:00"
SENT_AT = "2026-12-24T16:00:00+00:00"
FIRST_NEW_ID = 200001  # what the fake QBench gives the first sample or test created
PNG = ("data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAA"
       "AABJRU5ErkJggg==")


def load_config(location: str) -> dict:
    """The config as the relay serves it: published, so without notes and with a version."""
    config = json.loads((ROOT / "config" / f"{location}.json").read_text(encoding="utf-8"))
    return {"config_version": CONFIG_VERSION, **strip_notes(config)}


CONFIGS = {name: load_config(name) for name in ("ma", "ny-sandbox")}


# --------------------------------------------------------------------------- made-up QBench data


def test(test_id: int, assay_id: int, abbreviation: str | None, title: str | None = None) -> dict:
    return {"id": test_id, "assay_id": assay_id,
            "assay": {"id": assay_id, "title": title or abbreviation, "abbreviation": abbreviation}}


def ma_sample(sid: int, **fields) -> dict:
    return {"id": sid, "custom_formatted_id": f"TST{sid}", "metrc_sample_id": f"1A400000000000000000{sid}",
            "metrc_batch_id": f"BATCH-{sid}", "metrc_source_id": f"1A400000000000000001{sid}",
            "metrc_sample_type": "Flower", "sample_name": f"Example Item {sid}", "storage_conditions": None,
            "required_sample_g": None, "net_weight_g": None, "customer_sample_weight": None,
            "ingestion_only": False, "serving_size": None, "extraction_solvent": [], "status": "Received",
            "tests": [], **fields}


def ma_order(samples: list[dict], **fields) -> dict:
    return {"id": 4242, "custom_formatted_id": "TST4242", "customer_account_id": 77, "state": "Open",
            "metrc_manifest_id": "0001234567", "date_cust_requested": "12/03/2026",
            "date_received": "12/04/2026 09:00 AM", "preparers_name": None, "preparers_contact": None,
            "agent_number": None, "email_to": "results@example.com", "client_pickup": None,
            "transportation_date": None, "vehicle_make": "Ford", "vehicle_model": None, "agent1_name": None,
            "agent2_name": None, "agent1_registration_number": None, "agent2_registration_number": None,
            "special_instructions": None, "customer_intake_notes": None, "contact_email": None,
            "contact_phone": None, "contact_license": None, "last_updated": "1796070632",
            "samples": samples, **fields}


MA_CUSTOMER = {"id": 77, "customer_name": "Example Cultivation Co.", "license_number": "MC000000",
               "address": "1 Example Way\nSpringfield, MA 01100\n", "phone": "555-0100"}
MA_CONTACTS = [
    {"id": 5, "first_name": "Pat", "last_name": "Example", "phone": None, "mobile": "555-0101",
     "email_address": "pat@example.com"},
    {"id": 6, "first_name": "Lee", "last_name": "Another", "phone": "555-0102", "mobile": "555-0103",
     "email_address": "lee@example.com"},
]


def ny_sample(sid: int, **fields) -> dict:
    return {"id": sid, "custom_formatted_id": str(sid), "sample_name": f"T-Item {sid}", "s_matrix": "Flower",
            "matrix_sub_type": None, "test_type": "Compliance", "usage_type": None,
            "package_id": f"PKG-{sid}", "manifest_id": "MAN-1", "source_id": None, "batch_id": f"B-{sid}",
            "serving_size": None, "location": "Shelf 2", "ny_internal_id": None, "lab_weight_g": None,
            "lab_initials": None, "tests": [], **fields}


def ny_order(samples: list[dict], **fields) -> dict:
    return {"id": 35, "custom_formatted_id": "35", "customer_account_id": 1, "date_received": "12/10/2026",
            "date_required": None, "email_to": None, "special_instructions": None, "requested_by_id": None,
            "last_updated": "1796070999", "samples": samples, **fields}


NY_CUSTOMER = {"id": 1, "customer_name": "Test Client", "license_number": None, "address": None, "phone": None}
NY_CONTACTS = [{"id": 1, "first_name": "Pat", "last_name": "Example", "phone": None, "mobile": None,
                "email_address": "pat@example.com"}]


# --------------------------------------------------------------------------- build cases: order in, document out


def build_cases() -> dict[str, dict]:
    def case(config, order, customer, contacts):
        return {"config": config, "order": order, "customer": customer, "contacts": contacts}

    return {
        # samples that already have tests: grouped into columns, in form order, duplicates counted once
        "ma-with-tests": case("ma", ma_order([
            ma_sample(9001, net_weight_g="4.3", customer_sample_weight=5.0, ingestion_only=True,
                      extraction_solvent=["Ethanol", "Butane"],
                      tests=[test(1, 24, "TAC-PLA"), test(2, 1, "CN"), test(3, 20, "COL-PLA")]),
            ma_sample(9002, metrc_sample_type="Concentrate", metrc_source_id=None,
                      tests=[test(4, 4, "PG"), test(5, 4, "PG"), test(6, 11, "TERP-2")]),
        ], preparers_name="Pat Example", client_pickup="Client Delivery", special_instructions="Rush"),
            MA_CUSTOMER, MA_CONTACTS),
        # the usual download: no tests yet, and a customer without contacts
        "ma-new-order": case("ma", ma_order([ma_sample(9001), ma_sample(9002), ma_sample(9003)]), MA_CUSTOMER, []),
        # values that are easy to convert differently in another language (see the golden README)
        "ma-odd-values": case("ma", ma_order([
            ma_sample(9001, sample_name="Lemon \"Haze\" O'Brien <Indoor> & co. \u00e9 \U0001f34b / 50\\50",
                      required_sample_g=5, net_weight_g=5.0, customer_sample_weight=0.05, serving_size=0,
                      storage_conditions="  Keep cool\u00a0", extraction_solvent=[" Ethanol ", "", None, "CO2"]),
            ma_sample(9002, custom_formatted_id=None, sample_name="   ", net_weight_g="4.30",
                      customer_sample_weight=1234567.5, required_sample_g=0.0, extraction_solvent=None,
                      serving_size="line one\nline two", extra_text_field="not in the config",
                      tests=[test(1, 7, "MST", "Moisture"), test(2, 100, None, None), test(3, 10, None, "VEA")]),
            # a test with its assay id only inside the assay, and a sample missing most fields
            {"id": 9003, "tests": [{"id": 4, "assay": {"id": 1, "title": "Potency", "abbreviation": " CN "}}]},
        ], metrc_manifest_id=1234567, special_instructions="Line one\r\nLine two",
            customer_intake_notes=" \n ", agent_number=True),
            {**MA_CUSTOMER, "id": "77", "address": " 1 Example Way \r\n\r\nSpringfield, MA 01100\r\n", "phone": " "},
            [{"id": 11, "first_name": "bea", "last_name": "smith", "phone": " ", "mobile": "555-0111"},
             {"id": 12, "first_name": "Al", "last_name": "Smith", "phone": "", "mobile": "555-0112"},
             {"id": 13, "first_name": "\u00c9ric", "last_name": "\u00c9vrard", "email_address": "eric@example.com"},
             {"id": 14, "first_name": "Zoe", "last_name": "Zed"},
             {"id": 15, "first_name": "Only First", "last_name": None},
             {"id": 17, "first_name": "Al", "last_name": "SMITH"},
             {"id": None, "first_name": "No", "last_name": "Id"}]),
        "ma-no-customer": case("ma", ma_order([ma_sample(9001)]), None, None),
        "ma-wrong-customer": case("ma", ma_order([ma_sample(9001)]), {**MA_CUSTOMER, "id": 78}, MA_CONTACTS),
        "ny-with-tests": case("ny-sandbox", ny_order([
            ny_sample(198, sample_name="T-Flower", package_id=None),
            ny_sample(199, sample_name="T-Edible", s_matrix="Edible", serving_size="10", lab_weight_g=12.5,
                      lab_initials="PE", tests=[test(1, 1, "CAN"), test(2, 15, "SAL"), test(3, 14, "HM-2")]),
        ], requested_by_id=1, date_required="12/20/2026"), NY_CUSTOMER, NY_CONTACTS),
        "ny-no-samples": case("ny-sandbox", ny_order([]), NY_CUSTOMER, NY_CONTACTS),
    }


# --------------------------------------------------------------------------- push cases: package in, calls out


def package(location: str, order: dict, number: int, with_config: bool = True, **state) -> dict:
    """A finalized package as the app would save it, downloaded from `order`."""
    customer, contacts = (MA_CUSTOMER, MA_CONTACTS) if location == "ma" else (NY_CUSTOMER, NY_CONTACTS)
    doc, _ = coc_build.build_document(order, customer, contacts, CONFIGS[location], generated_at=GENERATED_AT)
    pkg = coc_push.new_package(doc)
    pkg.update(package_id=f"00000000-0000-4000-8000-{number:012d}", created_at=GENERATED_AT)
    if with_config:
        pkg["config"] = CONFIGS[location]
    pkg["state"].update({"status": "finalized", "finalized_at": FILLED_AT, "document_hash": "0" * 64, **state})
    return copy.deepcopy(pkg)


def signature(name: str) -> dict:
    # push_cases fills in the hash once the package is complete
    return {"name": name, "image_png": PNG, "signed_at": FILLED_AT, "tz_offset_min": 300, "section_hash": "0" * 64}


def ma_filled(number: int) -> tuple[dict, dict]:
    """The usual MA form: order fields, a contact, sample edits, ticks and one new sample."""
    order = ma_order([
        ma_sample(9001, net_weight_g="4.3", customer_sample_weight=5.0),
        ma_sample(9002, tests=[test(1, 4, "PG"), test(2, 16, "SAL")]),
        ma_sample(9003),
    ])
    pkg = package(
        "ma", order, number,
        contact_id="5",
        fields={"agent1_name": "Sam Driver", "transported_by": "Client Delivery", "vehicle_make": "Ford",
                "transportation_date": "2026-12-24", "departure_time": "09:15", "departure_mileage": "12345"},
        samples={
            "9001": {"fields": {"net_weight_g": " 4.5 ", "gross_weight_g": "5.0", "ingestion_only": "Yes",
                                "extraction_solvent": "Ethanol, Butane"},
                     "requested_columns": ["Potency", "Microbials"]},
            "9002": {"fields": {}, "requested_columns": ["Microbials", "Pesticides", "Heavy Metals"]},
        },
        new_samples=[{"local_id": "local-1",
                      "fields": {"metrc_sample_id": "1A4000000000000000009901", "metrc_sample_type": "Edible",
                                 "sample_name": "New item \u00e9", "net_weight_g": "2", "ingestion_only": None,
                                 "serving_size": "", "gross_weight_g": ".5"},
                      "requested_columns": ["Potency"]}],
        signatures={"client": signature("Pat Example"), "agent1": signature("Sam Driver"),
                    "verifier1": signature("Lab Person")},
        audit=[{"at": FILLED_AT, "action": "opened"},
               {"at": FILLED_AT, "action": "field_changed", "target": "agent1_name", "from": None, "to": "Sam Driver"},
               {"at": FILLED_AT, "action": "column_ticked", "target": "9001", "to": ["Potency"], "note": "Potency"},
               {"at": FILLED_AT, "action": "finalized"}])
    return pkg, order


def interrupted(number: int, write: int, how: str) -> tuple[dict, dict]:
    """ma_filled after a first send that stopped at this write: (package, order in QBench now)."""
    pkg, order = ma_filled(number)
    fake = FakeQBench(order, fail={write: how})
    first = coc_push.push(pkg, CONFIGS["ma"], fake, lambda p: None, log=lambda *_: None)
    assert first["result"] == "interrupted", first
    return pkg, fake.order


def seal(pkg: dict) -> None:
    """The hashes for the package as it is now."""
    state = pkg["state"]
    for role, s in state["signatures"].items():
        s["section_hash"] = coc_hash.section_hash(pkg, role)
    if state["status"] == "finalized":
        state["document_hash"] = coc_hash.document_hash(pkg)


def push_cases() -> dict[str, dict]:
    cases: dict[str, dict] = {}

    def add(name: str, config: str, pkg: dict, order: dict, valid: bool = True) -> None:
        seal(pkg)
        cases[name] = {"config": config, "package": pkg, "order": copy.deepcopy(order), "valid": valid}

    add("ma-filled", "ma", *ma_filled(1))

    # nothing filled in, and no config in the package, as coc_build.py --package makes them
    order = ma_order([ma_sample(9001, tests=[test(1, 1, "CN")])])
    add("ma-nothing-edited", "ma", package("ma", order, 2, with_config=False), order)

    # values emptied on the iPad, and a column unticked that already has tests (not undone)
    order = ma_order([ma_sample(9001, net_weight_g="4.3", ingestion_only=True, serving_size="10",
                                extraction_solvent=["Ethanol"], tests=[test(1, 1, "CN"), test(2, 9, "MYC")])],
                     special_instructions="Rush", vehicle_model="Transit")
    add("ma-cleared", "ma", package(
        "ma", order, 3, fields={"special_instructions": None, "vehicle_model": "", "agent2_name": None},
        samples={"9001": {"fields": {"net_weight_g": None, "ingestion_only": None, "serving_size": "",
                                     "extraction_solvent": None, "storage_conditions": None},
                          "requested_columns": ["Potency", "Water Activity"]}}), order)

    # changed in QBench after the download: kept and reported, unless it now matches the iPad
    pkg, order = ma_filled(4)
    order.update(agent1_name="Someone Else", client_pickup="Client Delivery", contact_email="desk@example.com")
    order["samples"][0].update(net_weight_g=9.9, extraction_solvent=["Ethanol", "Butane"])
    order["samples"][1]["tests"].append(test(3, 8, "HM"))
    add("ma-conflicts", "ma", pkg, order)

    # a sample taken off the order after the download: its changes can't be sent, the rest is
    pkg, order = ma_filled(5)
    order["samples"].pop(0)
    add("ma-sample-gone", "ma", pkg, order)

    # second send after the connection dropped, and after a "created" answer was lost
    add("ma-resend-after-drop", "ma", *interrupted(6, 6, "down"))
    add("ma-resend-after-lost-create", "ma", *interrupted(7, 3, "lost"))

    # refused before any call
    pkg, order = ma_filled(8)
    pkg["state"].update(status="draft", finalized_at=None, document_hash=None)
    add("ma-refused-draft", "ma", pkg, order)
    order = ma_order([ma_sample(9001)])
    add("ma-refused-problems", "ma", package(
        "ma", order, 9, contact_id="99",
        samples={"9001": {"fields": {"net_weight_g": "four", "gross_weight_g": "4,5", "color": "green"},
                          "requested_columns": ["Moisture"]}},
        new_samples=[
            {"local_id": "a", "fields": {"metrc_sample_id": "TAG-1", "metrc_sample_type": "Flower",
                                         "sample_name": "One"}},
            {"local_id": "b", "fields": {"metrc_sample_id": "TAG-1", "metrc_sample_type": "Flower",
                                         "sample_name": "Same tag"}},
            {"local_id": "c", "fields": {"metrc_sample_id": " ", "metrc_sample_type": "Flower", "sample_name": ""}},
        ]), order)

    # NY: the contact's id goes to requested_by_id as a number; new samples are found by package_id
    order = ny_order([ny_sample(198), ny_sample(199, s_matrix="Edible", tests=[test(1, 1, "CAN"), test(2, 15, "SAL")])])
    ny_state = dict(
        contact_id="1", fields={"special_instructions": "Call first", "email_to": "pat@example.com"},
        samples={"198": {"fields": {"lab_weight_g": "12.5", "lab_initials": "PE"},
                         "requested_columns": ["Moisture", "Foreign Material"]},
                 "199": {"fields": {"batch_id": "B-2"},
                         "requested_columns": ["Cannabinoids", "Microbials", "Heavy Metals"]}},
        new_samples=[{"local_id": "n1", "fields": {"package_id": "PKG-9", "s_matrix": "Flower", "sample_name": "New"},
                      "requested_columns": ["Cannabinoids", "Terpenes"]}],
        signatures={"client": signature("Pat Example")})
    add("ny-filled", "ny-sandbox", package("ny-sandbox", order, 10, **ny_state), order)

    # the same, saved by a newer app: keys this version doesn't know must survive being saved again
    pkg = package("ny-sandbox", order, 11, **ny_state)
    new = {"text": "from a newer app", "number": 1.0, "whole": 1, "flag": True, "nothing": None, "list": [1, "a", {}]}
    doc, state = pkg["document"], pkg["state"]
    for part in (pkg, pkg["config"], pkg["config"]["form"], pkg["config"]["form"]["sections"][0],
                 pkg["config"]["form"]["sample_fields"][0], pkg["config"]["writeback"], doc, doc["source"], doc["lab"],
                 doc["assay_columns"][0], doc["order"]["customer"], doc["order"]["customer"]["contacts"][0],
                 doc["samples"][1]["tests"][0], state, state["samples"]["198"], state["new_samples"][0],
                 state["signatures"]["client"], pkg["sync"]):
        part["zz_new"] = copy.deepcopy(new)
    # these hold text or null only, so a new entry is text
    doc["order"]["zz_new"] = doc["samples"][0]["zz_new"] = "from a newer app"
    state["audit"].append({"at": FILLED_AT, "action": "opened", "zz_new": copy.deepcopy(new)})
    add("ny-newer-app", "ny-sandbox", pkg, order, valid=False)
    return cases


# --------------------------------------------------------------------------- running the reference scripts


def call_record(entry: tuple) -> dict:
    kind = entry[0]
    if kind == "update_order":
        return {"call": kind, "body": entry[1]}
    if kind == "update_sample":
        return {"call": kind, "sample_id": entry[1], "body": entry[2]}
    if kind == "create_sample":
        return {"call": kind, "body": entry[2], "returns": entry[1]}
    return {"call": kind, "sample_id": entry[1], "assay_id": entry[2]}


def expected_push(case: dict) -> dict:
    config = CONFIGS[case["config"]]

    def run(dry_run: bool) -> tuple[dict, dict, FakeQBench]:
        pkg = copy.deepcopy(case["package"])
        fake = FakeQBench(case["order"])
        fake.next_id = FIRST_NEW_ID - 1
        attempt = coc_push.push(pkg, config, fake, lambda p: None, dry_run=dry_run, log=lambda *_: None)
        return attempt, pkg, fake

    def outcome(attempt: dict) -> dict:
        return {k: attempt.get(k, []) for k in ("result", "done", "problems", "conflicts", "errors", "notes")}

    dry, untouched, fake = run(dry_run=True)
    # coc_push.py quirk: a dry run that finds a sample it had created notes the id in memory (never saved)
    untouched["sync"]["new_sample_ids"] = case["package"]["sync"]["new_sample_ids"]
    assert untouched == case["package"] and not fake.log, "a dry run changed something"
    sent, pkg, fake = run(dry_run=False)
    sync = pkg["sync"]
    return {
        "config": case["config"],
        "dry_run": {"planned": dry.get("planned", []), **outcome(dry)},
        "send": {"calls": [call_record(e) for e in fake.log], **outcome(sent),
                 "sync": {k: sync[k] for k in ("status", "new_sample_ids", "created_tests")}},
    }


def make_files() -> dict[str, object]:
    """Path under GOLDEN -> JSON content."""
    coc_push.now = lambda: SENT_AT  # the earlier attempts in the re-send packages get a fixed time
    files: dict[str, object] = {f"config/{name}.json": config for name, config in CONFIGS.items()}

    def must_match(value, kind: str, where: str) -> None:
        errs = schema_errors(value, SCHEMA["$defs"][kind])
        if errs:
            raise SystemExit(f"{where} doesn't match {kind}: {errs[:5]}")

    for name, config in CONFIGS.items():
        must_match(config, "LocationConfig", name)
    for name, case in build_cases().items():
        doc, warnings = coc_build.build_document(case["order"], case["customer"], case["contacts"],
                                                 CONFIGS[case["config"]], generated_at=GENERATED_AT)
        must_match(doc, "CocDocument", name)
        files[f"build/{name}/order.json"] = case["order"]
        for part in ("customer", "contacts"):
            if case[part] is not None:
                files[f"build/{name}/{part}.json"] = case[part]
        files[f"build/{name}/document.json"] = doc
        files[f"build/{name}/expected.json"] = {"config": case["config"], "warnings": warnings}
    for name, case in push_cases().items():
        if case["valid"]:
            must_match(case["package"], "CocPackage", name)
        files[f"push/{name}/package.json"] = case["package"]
        files[f"push/{name}/order.json"] = case["order"]
        files[f"push/{name}/expected.json"] = expected_push(case)
    return files


def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--check", action="store_true", help="write nothing; fail if the files are out of date")
    args = ap.parse_args(argv)

    files = {path: json.dumps(value, indent=2, ensure_ascii=False) + "\n" for path, value in make_files().items()}
    on_disk = {p.relative_to(GOLDEN).as_posix() for p in GOLDEN.rglob("*.json")}
    stale = sorted(path for path, content in files.items()
                   if path not in on_disk or (GOLDEN / path).read_text(encoding="utf-8") != content)
    extra = sorted(on_disk - set(files))
    if args.check:
        for path in stale:
            print(f"out of date: {path}")
        for path in extra:
            print(f"not made by this script: {path}")
        print(f"{len(files)} golden files, " + ("run tools/make_golden.py" if stale or extra else "all up to date"))
        return 1 if stale or extra else 0
    for path in stale:
        target = GOLDEN / path
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_text(files[path], encoding="utf-8", newline="\n")
        print(f"wrote {path}")
    for path in extra:
        print(f"warning: {path} is not made by this script; delete it if its case was removed")
    print(f"{len(files)} golden files, {len(stale)} changed")
    return 0


if __name__ == "__main__":
    sys.exit(main())
