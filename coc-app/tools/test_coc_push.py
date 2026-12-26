#!/usr/bin/env python3
"""Checks for tools/coc_push.py against an in-memory fake QBench (no network).

  python tools/test_coc_push.py

Covers: a normal send; re-sending a sent package (no new calls); the connection dropping
mid-send, then re-sending; a call that succeeded but whose response was lost (sample and
test); a value edited in QBench after download (conflict, not overwritten); a value QBench
rejects (others still sent); refusals before any call; dry run; saving the package file.
If private/order-return.json is present, also dry-runs against that real order.
"""
from __future__ import annotations

import copy
import json
import os
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(Path(__file__).resolve().parent))
import coc_build  # noqa: E402
import coc_push  # noqa: E402
from qbench_client import QBenchError  # noqa: E402

CONFIG = json.loads((ROOT / "config" / "ma.json").read_text(encoding="utf-8"))
MICRO = [str(a) for a in next(c for c in CONFIG["assay_columns"] if c["key"] == "Microbials")["create_assay_ids"]]
FAILURES: list[str] = []


def check(cond: bool, msg: str) -> None:
    print(("  ok   " if cond else "  FAIL ") + msg)
    if not cond:
        FAILURES.append(msg)


class FakeQBench:
    """Just enough QBench. fail = {write number: mode}; modes:
    'down' fails before anything happens, 'lost' applies the write then fails (response lost),
    'reject' fails with a 400."""

    def __init__(self, order: dict, fail: dict | None = None):
        self.order = copy.deepcopy(order)
        self.fail = dict(fail or {})
        self.writes = 0
        self.log: list[tuple] = []
        self.next_id = 100000

    def _write(self, apply):
        self.writes += 1
        mode = self.fail.pop(self.writes, None)
        if mode == "down":
            raise QBenchError("no response (simulated)")
        if mode == "reject":
            raise QBenchError("400: rejected (simulated)", 400)
        result = apply()
        if mode == "lost":
            raise QBenchError("no response after sending (simulated)")
        return result

    def _new_id(self):
        self.next_id += 1
        return self.next_id

    def get_order(self, order_id):
        return copy.deepcopy(self.order)

    def update_order(self, order_id, fields):
        def apply():
            self.log.append(("update_order", dict(fields)))
            self.order.update(fields)
            return {"message": "OK"}
        return self._write(apply)

    def _sample(self, sid):
        return next(s for s in self.order["samples"] if str(s["id"]) == str(sid))

    def update_sample(self, sid, fields):
        def apply():
            self.log.append(("update_sample", str(sid), dict(fields)))
            self._sample(sid).update(fields)
            return {"message": "OK"}
        return self._write(apply)

    def create_sample(self, fields):
        def apply():
            sid = self._new_id()
            self.log.append(("create_sample", sid, dict(fields)))
            self.order["samples"].append({"id": sid, "tests": [], **fields})
            return sid
        return self._write(apply)

    def create_test(self, sid, aid):
        def apply():
            tid = self._new_id()
            self.log.append(("create_test", str(sid), str(aid)))
            self._sample(sid)["tests"].append({"id": tid, "assay_id": int(aid)})
            return tid
        return self._write(apply)

    def tests_on(self, sid):
        return sorted(str(t["assay_id"]) for t in self._sample(sid)["tests"])

    def count(self, kind):
        return sum(1 for entry in self.log if entry[0] == kind)


def server_order() -> dict:
    """A made-up order as QBench would return it: two samples, sample 2 already has Pesticides."""
    return {
        "id": 4242, "custom_formatted_id": "TST4242", "customer_account_id": 77,
        "metrc_manifest_id": "0001234567", "agent1_name": None, "vehicle_make": "Ford",
        "client_pickup": None, "special_instructions": None, "last_updated": "1",
        "samples": [
            {"id": 9001, "custom_formatted_id": "TST9001", "metrc_sample_id": "1A40000000000000000001",
             "metrc_sample_type": "Flower", "sample_name": "Item 1", "net_weight_g": "4.3",
             "ingestion_only": False, "extraction_solvent": [], "tests": []},
            {"id": 9002, "custom_formatted_id": "TST9002", "metrc_sample_id": "1A40000000000000000002",
             "metrc_sample_type": "Concentrate", "sample_name": "Item 2", "net_weight_g": "1.0",
             "ingestion_only": False, "extraction_solvent": [],
             "tests": [{"id": 1, "assay_id": 4, "assay": {"id": 4, "abbreviation": "PG"}}]},
        ],
    }


def filled_package(order: dict | None = None) -> dict:
    """What the iPad would hold after a user filled in the COC for server_order()."""
    doc, _ = coc_build.build_document(order or server_order(), {"id": 77, "customer_name": "Example Co."},
                                      [{"id": 5, "first_name": "Pat", "last_name": "Example"}], CONFIG)
    pkg = coc_push.new_package(doc)
    st = pkg["state"]
    st["status"] = "finalized"
    st["contact_id"] = "5"
    st["fields"] = {"agent1_name": "Sam Driver", "transported_by": "Client Delivery",
                    "vehicle_make": "Ford", "departure_mileage": "12345"}
    st["samples"] = {
        "9001": {"fields": {"net_weight_g": "4.5", "ingestion_only": "Yes", "extraction_solvent": "Ethanol, Butane"},
                 "requested_columns": ["Potency", "Microbials"]},
        "9002": {"fields": {}, "requested_columns": ["Pesticides", "Heavy Metals"]},
    }
    st["new_samples"] = [{"local_id": "local-1",
                          "fields": {"metrc_sample_id": "1A40000000000000000003", "metrc_sample_type": "Edible",
                                     "sample_name": "New item", "net_weight_g": "2"},
                          "requested_columns": ["Potency"]}]
    return pkg


def send(pkg, client, **kw):
    saves = []
    attempt = coc_push.push(pkg, CONFIG, client, lambda p: saves.append(json.dumps(p)), log=lambda *_: None, **kw)
    return attempt, saves


EXPECTED_WRITES = 1 + 1 + 1 + (1 + len(MICRO)) + 1 + 1  # order, sample 9001, new sample, tests 9001, 9002 HM, new PT


def main() -> int:
    from test_coc_build import SCHEMA, schema_errors
    print("package matches the schema")
    pkg = filled_package()
    errs = schema_errors(pkg, SCHEMA["$defs"]["CocPackage"])
    check(not errs, "filled package" + (f": {errs[:4]}" if errs else ""))
    send(pkg, FakeQBench(server_order(), fail={4: "reject"}))
    errs = schema_errors(pkg, SCHEMA["$defs"]["CocPackage"])
    check(not errs, "package after a partly failed send" + (f": {errs[:4]}" if errs else ""))
    errs = schema_errors(coc_push.new_package(pkg["document"]), SCHEMA["$defs"]["CocPackage"])
    check(not errs, "brand-new package" + (f": {errs[:4]}" if errs else ""))

    print("normal send")
    fake = FakeQBench(server_order())
    pkg = filled_package()
    attempt, saves = send(pkg, fake)
    check(attempt["result"] == "sent" and pkg["sync"]["status"] == "sent", f"result sent ({attempt['result']})")
    check(fake.writes == EXPECTED_WRITES, f"{EXPECTED_WRITES} writes made ({fake.writes})")
    order_update = next(e[1] for e in fake.log if e[0] == "update_order")
    check(order_update == {"agent1_name": "Sam Driver", "client_pickup": "Client Delivery"},
          f"order: only changed fields, form names mapped ({order_update})")
    check(fake.order["vehicle_make"] == "Ford", "unchanged field not sent")
    sample_update = next(e[2] for e in fake.log if e[0] == "update_sample")
    check(sample_update == {"net_weight_g": "4.5", "ingestion_only": True, "extraction_solvent": ["Ethanol", "Butane"]},
          f"sample: types converted for the API ({sample_update})")
    created = next(e for e in fake.log if e[0] == "create_sample")
    check(created[2]["sample_type"] == "Edible" and created[2]["description"] == "New item"
          and created[2]["order_id"] == 4242 and created[2]["metrc_sample_id"] == "1A40000000000000000003",
          "new sample: sample_type/description from config templates, fields included")
    new_id = str(created[1])
    check(fake.tests_on("9001") == sorted(["1"] + MICRO), "sample 9001: Potency + the configured microbial assays")
    check(fake.tests_on("9002") == ["4", "8"], "sample 9002: existing Pesticides kept, Heavy Metals added")
    check(fake.tests_on(new_id) == ["1"], "new sample: its ticked column's tests")
    check(pkg["sync"]["new_sample_ids"] == {"local-1": new_id}, "new sample id recorded in the package")
    check(len(pkg["sync"]["created_tests"]) == 1 + len(MICRO) + 1 + 1, "every created test recorded")
    check(any("departure_mileage" in n for n in attempt["notes"]), "form-only field noted, not sent")
    check(len(saves) >= 1 + 1 + len(pkg["sync"]["created_tests"]), "package saved after each create")

    print("re-sending a sent package")
    before = fake.writes
    attempt2, _ = send(pkg, fake)
    check(attempt2["result"] == "sent" and fake.writes == before, "no new writes, still sent")
    check(len(pkg["sync"]["attempts"]) == 2, "both attempts kept in the package")

    print("connection drops mid-send, then re-send")
    for drop_at in (1, 3, 5, EXPECTED_WRITES):
        fake = FakeQBench(server_order(), fail={drop_at: "down"})
        pkg = filled_package()
        a1, _ = send(pkg, fake)
        ok1 = a1["result"] == "interrupted" and pkg["sync"]["status"] in ("partial", "not_sent")
        a2, _ = send(pkg, fake)
        tests_total = sum(len(fake.tests_on(s["id"])) for s in fake.order["samples"])
        check(ok1 and a2["result"] == "sent" and fake.count("create_sample") == 1
              and tests_total == 1 + len(MICRO) + 2 + 1,
              f"drop before write {drop_at}: interrupted, then completed with no duplicates")
    fake = FakeQBench(server_order(), fail={1: "down"})
    pkg = filled_package()
    send(pkg, fake)
    check(pkg["sync"]["status"] == "not_sent", "drop before the first write: status not_sent")

    print("response lost after QBench applied the call")
    fake = FakeQBench(server_order(), fail={3: "lost"})  # write 3 = create new sample
    pkg = filled_package()
    a1, _ = send(pkg, fake)
    check(a1["result"] == "interrupted" and pkg["sync"]["new_sample_ids"] == {}, "sample created but id unknown")
    a2, _ = send(pkg, fake)
    check(a2["result"] == "sent" and fake.count("create_sample") == 1, "re-send finds it by METRC id: no second sample")
    check(any("already on the order" in n for n in a2["notes"]), "noted that the sample was found, not created")
    fake = FakeQBench(server_order(), fail={5: "lost"})  # a test create
    pkg = filled_package()
    send(pkg, fake)
    send(pkg, fake)
    check(all(len(fake.tests_on(s["id"])) == len(set(fake.tests_on(s["id"]))) for s in fake.order["samples"]),
          "lost test response: no duplicate tests after re-send")

    print("edited in QBench after download")
    fake = FakeQBench(server_order())
    pkg = filled_package()
    fake.order["agent1_name"] = "Someone Else"
    fake._sample(9001)["net_weight_g"] = "9.9"
    a, _ = send(pkg, fake)
    check(a["result"] == "sent_with_conflicts", f"result sent_with_conflicts ({a['result']})")
    check(fake.order["agent1_name"] == "Someone Else" and fake._sample(9001)["net_weight_g"] == "9.9",
          "QBench values not overwritten")
    check(len(a["conflicts"]) == 2 and fake.order["client_pickup"] == "Client Delivery",
          "both conflicts reported; other fields still sent")

    print("QBench rejects one value")
    fake = FakeQBench(server_order(), fail={4: "reject"})  # first test create
    pkg = filled_package()
    a, _ = send(pkg, fake)
    check(a["result"] == "partial" and len(a["errors"]) == 1 and a["done"]["tests_created"] == len(MICRO) + 2,
          "error recorded, the other tests still created")
    a2, _ = send(pkg, fake)
    check(a2["result"] == "sent", "re-send creates the one that failed")

    print("refused before any call")
    fake = FakeQBench(server_order())
    pkg = filled_package()
    pkg["state"]["status"] = "draft"
    a, _ = send(pkg, fake)
    check(a["result"] == "refused" and fake.writes == 0, "not finalized: refused")
    a, _ = send(pkg, fake, allow_draft=True)
    check(a["result"] == "sent", "allow_draft sends it")
    bad_cfg = copy.deepcopy(CONFIG)
    next(c for c in bad_cfg["assay_columns"] if c["key"] == "Potency")["create_assay_ids"] = []
    pkg = filled_package()
    fake = FakeQBench(server_order())
    a = coc_push.push(pkg, bad_cfg, fake, lambda p: None, log=lambda *_: None)
    check(a["result"] == "refused" and fake.writes == 0 and any("create_assay_ids" in p for p in a["problems"]),
          "ticked column without create_assay_ids: refused")
    pkg = filled_package()
    pkg["state"]["new_samples"][0]["fields"]["metrc_sample_id"] = ""
    pkg["state"]["samples"]["9001"]["fields"]["net_weight_g"] = "four"
    a, _ = send(pkg, FakeQBench(server_order()))
    check(a["result"] == "refused" and len(a["problems"]) == 2, "missing METRC id and non-number weight: refused")

    print("dry run")
    fake = FakeQBench(server_order())
    pkg = filled_package()
    a, saves = send(pkg, fake, dry_run=True)
    check(fake.writes == 0 and not saves and len(a["planned"]) == EXPECTED_WRITES,
          f"no writes, nothing saved, {len(a['planned'])} planned calls")
    check(pkg["sync"]["attempts"] == [], "dry run not logged in the package")

    print("package file")
    with tempfile.TemporaryDirectory() as tmp:
        path = os.path.join(tmp, "coc.json")
        pkg = filled_package()
        coc_push.save_package(pkg, path)
        fake = FakeQBench(server_order(), fail={5: "down"})
        coc_push.push(pkg, CONFIG, fake, lambda p: coc_push.save_package(p, path), log=lambda *_: None)
        on_disk = coc_push.load_package(path)
        check(on_disk["sync"]["status"] == "partial" and on_disk["sync"]["new_sample_ids"],
              "interrupted send: progress is on disk")
        coc_push.push(on_disk, CONFIG, fake, lambda p: coc_push.save_package(p, path), log=lambda *_: None)
        check(coc_push.load_package(path)["sync"]["status"] == "sent", "re-sent from the saved file")
        check(os.listdir(tmp) == ["coc.json"], "no temp files left behind")

    print("contacts for the dropdown")
    doc, _ = coc_build.build_document(server_order(), {"id": 77, "customer_name": "X"},
                                      [{"id": 2, "first_name": "Zed", "last_name": "Young"},
                                       {"id": 1, "first_name": "Amy", "last_name": "Adams", "mobile": "555"}], CONFIG)
    contacts = doc["order"]["customer"]["contacts"]
    check([c["id"] for c in contacts] == ["1", "2"] and contacts[0]["phone"] == "555", "all contacts, sorted by name")

    print("chosen contact written to the order")
    contacts = [{"id": 5, "first_name": "Pat", "last_name": "Example", "phone": None, "mobile": "555-0101",
                 "email_address": "pat@example.com"},
                {"id": 6, "first_name": "Lee", "last_name": "Other", "phone": "555-0200", "email_address": "lee@example.com"}]

    def contact_package(contact_id, order=None):
        doc, _ = coc_build.build_document(order or server_order(), {"id": 77, "customer_name": "Example Co."},
                                          contacts, CONFIG)
        pkg = coc_push.new_package(doc)
        pkg["state"].update(status="finalized", contact_id=contact_id)
        return pkg

    def order_updates(fake):
        return [e[1] for e in fake.log if e[0] == "update_order"]

    fake = FakeQBench(server_order())
    pkg = contact_package("5")
    check(not schema_errors(pkg, SCHEMA["$defs"]["CocPackage"]), "package with a chosen contact matches the schema")
    a, _ = send(pkg, fake)
    check(a["result"] == "sent" and order_updates(fake) == [{"contact_email": "pat@example.com",
                                                             "contact_phone": "555-0101"}],
          f"email and phone (mobile when no phone) sent as one order update ({order_updates(fake)})")
    check(fake.order.get("contact_license") is None, "contact_license not filled (contacts have no license)")
    before = fake.writes
    send(pkg, fake)
    check(fake.writes == before, "re-send: contact not sent again")

    fake = FakeQBench(server_order())
    send(contact_package(None), fake)
    check(order_updates(fake) == [], "no contact chosen: nothing sent")

    fake = FakeQBench(server_order())
    a, _ = send(contact_package("99"), fake)
    check(a["result"] == "refused" and fake.writes == 0 and any("contact" in p for p in a["problems"]),
          "contact id not in the customer's list: refused")

    fake = FakeQBench(server_order())
    pkg = contact_package("6")
    fake.order["contact_email"] = "front-desk@example.com"
    a, _ = send(pkg, fake)
    check(a["result"] == "sent_with_conflicts" and fake.order["contact_email"] == "front-desk@example.com"
          and fake.order["contact_phone"] == "555-0200",
          "email changed in QBench after download: kept and reported; phone still sent")

    order = server_order()
    order.update(contact_email="pat@example.com", contact_phone="555-0101")
    fake = FakeQBench(order)
    pkg = contact_package("6", order)
    a, _ = send(pkg, fake)
    check(a["result"] == "sent" and fake.order["contact_email"] == "lee@example.com",
          "choosing a different contact replaces the downloaded one")

    print("another location's config (NY sandbox)")
    ny = json.loads((ROOT / "config" / "ny-sandbox.json").read_text(encoding="utf-8"))
    ny_order = {"id": 35, "custom_formatted_id": "35", "customer_account_id": 1, "requested_by_id": None,
                "special_instructions": None, "last_updated": "1",
                "samples": [{"id": 198, "sample_name": "T-Flower", "s_matrix": "Flower", "package_id": None, "tests": []},
                            {"id": 199, "sample_name": "T-Edible", "s_matrix": "Edible", "package_id": "1234",
                             "tests": [{"id": 1, "assay_id": 1}, {"id": 2, "assay_id": 15}]}]}
    doc, warnings = coc_build.build_document(ny_order, {"id": 1, "customer_name": "Test Client"},
                                             [{"id": 1, "first_name": "Pat", "last_name": "Example"}], ny)
    check(not warnings and not schema_errors(doc, SCHEMA["$defs"]["CocDocument"]),
          f"NY document matches the schema, no warnings {warnings}")
    check(doc["samples"][1]["s_matrix"] == "Edible" and doc["samples"][1]["requested_columns"] == ["Cannabinoids", "Microbials"]
          and "metrc_sample_id" not in doc["samples"][0], "NY fields and columns come from its config")
    pkg = coc_push.new_package(doc)
    pkg["state"].update(status="finalized", contact_id="1",
                        samples={"198": {"fields": {}, "requested_columns": ["Moisture"]}},
                        new_samples=[{"local_id": "n1", "fields": {"package_id": "PKG-9", "s_matrix": "Flower",
                                                                   "sample_name": "New"},
                                      "requested_columns": ["Cannabinoids"]}])
    fake = FakeQBench(ny_order, fail={2: "lost"})  # write 2 = create the new sample
    coc_push.push(pkg, ny, fake, lambda p: None, log=lambda *_: None)
    a = coc_push.push(pkg, ny, fake, lambda p: None, log=lambda *_: None)
    upd = next(e[1] for e in fake.log if e[0] == "update_order")
    check(upd == {"requested_by_id": 1}, f"contact id sent to requested_by_id as a number ({upd})")
    created = next(e[2] for e in fake.log if e[0] == "create_sample")
    check(created["sample_type"] == "Flower" and created["description"] == "New" and created["package_id"] == "PKG-9",
          "new sample: type and description from NY templates")
    check(a["result"] == "sent" and fake.count("create_sample") == 1, "lost create found again by package_id")
    pkg["state"]["new_samples"][0]["fields"]["package_id"] = ""
    a = coc_push.push(pkg, ny, FakeQBench(ny_order), lambda p: None, log=lambda *_: None)
    check(a["result"] == "refused" and any("package_id is required" in p for p in a["problems"]),
          "NY new sample without package_id: refused")

    order_file = ROOT / "private" / "order-return.json"
    if order_file.exists():
        print("real saved order (private/), dry run")
        order = json.loads(order_file.read_text(encoding="utf-8"))
        doc, _ = coc_build.build_document(order, None, None, CONFIG)
        pkg = coc_push.new_package(doc)
        pkg["state"]["status"] = "finalized"
        # tick what each sample already has, plus Water Activity on the first sample
        pkg["state"]["samples"] = {s["id"]: {"fields": {}, "requested_columns": list(s["requested_columns"])}
                                   for s in doc["samples"]}
        first = doc["samples"][0]["id"]
        pkg["state"]["samples"][first]["requested_columns"].append("Water Activity")
        a, _ = send(pkg, FakeQBench(order), dry_run=True)
        check(a["result"] == "sent" and a["planned"] == [f"create test assay 6 (Water Activity) on sample {first}"],
              f"only the new tick is planned ({len(a['planned'])} call(s))")
    else:
        print("skip real-order dry run (private/ not present)")

    print(f"\n{'ALL CHECKS PASSED' if not FAILURES else f'{len(FAILURES)} FAILED'}")
    return 1 if FAILURES else 0


if __name__ == "__main__":
    sys.exit(main())
