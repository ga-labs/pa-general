#!/usr/bin/env python3
"""Checks that every config/*.json is complete and that its form, fields and writeback agree.

  python tools/test_config.py

Also checks that coc_push.py sends a package that carries its own config (as the iPad app's do)
and leaves that config in the file. No network.
"""
from __future__ import annotations

import copy
import json
import string
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(Path(__file__).resolve().parent))
import coc_push  # noqa: E402
from test_coc_build import SCHEMA, schema_errors  # noqa: E402
from test_coc_push import CONFIG, FakeQBench, filled_package, send, server_order  # noqa: E402

FAILURES: list[str] = []


def check(cond: bool, msg: str) -> None:
    print(("  ok   " if cond else "  FAIL ") + msg)
    if not cond:
        FAILURES.append(msg)


def config_errors(config: dict) -> list[str]:
    errs = schema_errors(config, SCHEMA["$defs"]["LocationConfig"])
    if errs:
        return errs
    read, wb, form = config["fields"], config["writeback"], config["form"]
    order = [f for s in form["sections"] for f in s["fields"]]
    samples = form["sample_fields"]

    for where, fields in (("order", order), ("sample", samples)):
        ids = [f["id"] for f in fields]
        errs += [f"{where} field {i!r} is listed twice" for i in sorted({i for i in ids if ids.count(i) > 1})]
        for f in fields:
            if f["type"] in ("choice", "multi"):
                options = f.get("options")
                if f.get("options_from"):
                    options = config
                    for part in f["options_from"].split("."):
                        options = options.get(part) if isinstance(options, dict) else None
                if not options or not isinstance(options, list):
                    errs.append(f"{where} field {f['id']!r} is a {f['type']} with no options")

    by_id = {f["id"]: f for f in order}
    for f in order:
        source = f.get("source")
        if source and source not in read["order"]:
            errs.append(f"order field {f['id']!r}: source {source!r} is not in fields.order")
        if f.get("readonly") and not source:
            errs.append(f"order field {f['id']!r} is readonly but has no source")
        if f.get("readonly") and f["id"] in wb["order"]:
            errs.append(f"order field {f['id']!r} is readonly but is in writeback.order")
    for fid, spec in wb["order"].items():
        f = by_id.get(fid)
        if not f:
            errs.append(f"writeback.order {fid!r} is not a form field")
        elif read["order"].get(f.get("source")) != coc_push.field_spec(spec)[0]:
            # otherwise the user wouldn't see the value that Send compares against
            errs.append(f"order field {fid!r} is prefilled from a different QBench field than it is sent to")
    contacts = [f for f in order if f["type"] == "contact"]
    if len(contacts) != (1 if wb.get("contact") else 0):
        errs.append("the form needs exactly one contact field when writeback.contact is set, else none")

    kinds = {"number": "number", "checkbox": "bool", "multi": "list"}
    for f in samples:
        fid = f["id"]
        if fid not in read["sample"]:
            errs.append(f"sample field {fid!r} is not in fields.sample")
        if f.get("readonly"):
            continue
        spec = wb["sample"].get(fid)
        if not spec:
            errs.append(f"sample field {fid!r} is editable but not in writeback.sample (a push would be refused)")
        elif f["type"] in kinds and kinds[f["type"]] != spec["type"]:
            errs.append(f"sample field {fid!r} is a {f['type']} but is sent as {spec['type']}")
        elif spec["type"] in ("number", "bool") and kinds.get(f["type"]) != spec["type"]:
            errs.append(f"sample field {fid!r} is sent as {spec['type']} but the form shows {f['type']}")
    editable = {f["id"] for f in samples if not f.get("readonly")}
    errs += [f"writeback.sample {k!r} is not an editable form field" for k in wb["sample"] if k not in editable]

    needed = {wb["new_sample_key"]}
    for template in wb["new_sample"].values():
        needed |= {name for _, name, _, _ in string.Formatter().parse(template) if name}
    required = {f["id"] for f in samples if f.get("required_for_new")}
    errs += [f"sample field {k!r} is needed to create a sample but isn't required_for_new"
             for k in sorted(needed - required)]
    return errs


def main() -> int:
    for path in sorted((ROOT / "config").glob("*.json")):
        print(f"config/{path.name}")
        errs = config_errors(json.loads(path.read_text(encoding="utf-8")))
        check(not errs, "complete, and form, fields and writeback agree" + "".join(f"\n         {e}" for e in errs))

    print("mistakes are caught")

    def broken(change) -> list[str]:
        config = copy.deepcopy(CONFIG)
        change(config)
        return config_errors(config)

    def expect(words: str, change) -> None:
        errs = broken(change)
        check(any(words in e for e in errs), f"{words} {errs if not errs else ''}".strip())

    expect("form", lambda c: c.pop("form"))
    expect("is not a form field", lambda c: c["writeback"]["order"].update(typo="agent_number"))
    expect("not in writeback.sample", lambda c: c["writeback"]["sample"].pop("serving_size"))
    expect("prefilled from a different QBench field",
           lambda c: c["form"]["sections"][1]["fields"][0].update(source="vehicle_make"))
    expect("with no options", lambda c: c["lab"].update(transported_by_options=[]))
    expect("isn't required_for_new", lambda c: c["form"]["sample_fields"][0].pop("required_for_new"))

    print("a package that carries its config")
    pkg = filled_package()
    pkg["config"] = copy.deepcopy(CONFIG)
    errs = schema_errors(pkg, SCHEMA["$defs"]["CocPackage"])
    check(not errs, "matches the schema" + (f": {errs[:4]}" if errs else ""))
    plain = FakeQBench(server_order())
    send(filled_package(), plain)
    fake = FakeQBench(server_order())
    attempt, saves = send(pkg, fake)
    check(attempt["result"] == "sent" and fake.log == plain.log, "coc_push.py sends it with the same calls")
    check(json.loads(saves[-1])["config"] == CONFIG, "the config is still in the saved file")

    print(f"\n{len(FAILURES)} FAILED" if FAILURES else "\nALL CHECKS PASSED")
    return 1 if FAILURES else 0


if __name__ == "__main__":
    sys.exit(main())
