#!/usr/bin/env python3
"""Checks that every config/*.json is complete and that its form, fields and writeback agree.

  python tools/test_config.py

Also checks that coc_push.py sends a package that carries its own config (as the iPad app's do)
and leaves that config in the file. No network.
"""
from __future__ import annotations

import copy
import json
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(Path(__file__).resolve().parent))
from coc_config import SCHEMA, config_errors, schema_errors  # noqa: E402
from test_coc_push import CONFIG, FakeQBench, filled_package, send, server_order  # noqa: E402

FAILURES: list[str] = []


def check(cond: bool, msg: str) -> None:
    print(("  ok   " if cond else "  FAIL ") + msg)
    if not cond:
        FAILURES.append(msg)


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
    expect("not in", lambda c: c["form"]["sections"][1].update(signed_by=["driver"]))
    expect("is not a form field", lambda c: c["writeback"]["order"].update(typo="agent_number"))
    expect("not in writeback.sample", lambda c: c["writeback"]["sample"].pop("serving_size"))
    expect("prefilled from a different QBench field",
           lambda c: c["form"]["sections"][1]["fields"][0].update(source="vehicle_make"))
    expect("with no options", lambda c: c["lab"].update(transported_by_options=[]))
    expect("isn't required_for_new", lambda c: c["form"]["sample_fields"][0].pop("required_for_new"))

    expect("required but not on the form", lambda c: c["form"]["signatures"].pop(0))
    expect("which is not on the form", lambda c: c["form"]["signatures"].pop(2))
    expect("no section", lambda c: c["form"]["signatures"][0].update(section="typo"))
    expect("only this role signs", lambda c: c["form"]["signatures"][1].update(name_field="vehicle_make"))

    def layout(*items):
        return lambda c: c["form"].update(print={"sections": [{"rows": [list(items)]}]})

    check(not broken(layout({"field": "agent1_name"}, {"signature": "agent1"}, {"show": "terms"})), "a print layout")
    expect("exactly one of", layout({"label": "Name"}))
    expect("exactly one of", layout({"field": "agent1_name", "text": "x"}))
    expect("not an order field", layout({"field": "typo"}))
    expect("there twice", layout({"field": "agent1_name"}, {"field": "agent1_name"}))
    expect("more than 0", layout({"field": "agent1_name", "width": 0}))
    expect("not in", layout({"show": "typo"}))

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
