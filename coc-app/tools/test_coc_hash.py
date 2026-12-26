#!/usr/bin/env python3
"""Checks for coc_hash.py: which edits show up in which signature, and in a finalized COC.

  python tools/test_coc_hash.py
"""
from __future__ import annotations

import copy
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import coc_hash  # noqa: E402
from make_golden import push_cases  # noqa: E402

FAILURES: list[str] = []


def check(cond: bool, msg: str) -> None:
    print(("  ok   " if cond else "  FAIL ") + msg)
    if not cond:
        FAILURES.append(msg)


def main() -> int:
    print("canonical JSON")
    value = {"\U0001f600": {"y": [], "x": -2}, "\uffee": "", "a": "\u00e9\u2028\x7f/\"\\\n\x01\x1f",
             "B": [1, 1.0, None, True, {}]}
    # this hash is from shasum, on text written by hand; CocCore's SealsTests has the same one
    check(coc_hash.sha256(value) == "224fe45016b71002df77596b2e8e5ba15821b6426af18905db785fb8b8e7e024", "the fixed example")

    print("changes after signing")
    pkg = push_cases()["ma-filled"]["package"]
    check(coc_hash.broken(pkg) == [], "nothing changed: everything intact")

    def expect(roles: list[str], what: str, change) -> None:
        changed = copy.deepcopy(pkg)
        change(changed)
        found = [r for r in coc_hash.broken(changed) if r != "document"]
        check(found == roles and "document" in coc_hash.broken(changed), f"{what}: {', '.join(found) or 'no signature'}")

    fields = lambda p: p["state"]["fields"]  # noqa: E731
    everyone = ["client", "agent1", "verifier1"]
    expect(["client"], "special instructions", lambda p: fields(p).update(special_instructions="Rush"))
    expect(["client"], "contact", lambda p: p["state"].update(contact_id=None))
    expect(["agent1"], "vehicle", lambda p: fields(p).update(vehicle_make="Dodge"))
    expect(["agent1"], "their own name", lambda p: fields(p).update(agent1_name="Other"))
    expect([], "the other agent's name", lambda p: fields(p).update(agent2_name="Pat Driver"))
    expect([], "arrival time", lambda p: fields(p).update(arrival_time="10:00"))
    expect([], "intake notes", lambda p: fields(p).update(sample_intake_notes="Cold"))
    expect(["verifier1"], "balance", lambda p: fields(p).update(balance_serial="B-1"))
    expect(["client"], "a weight", lambda p: p["state"]["samples"]["9001"]["fields"].update(net_weight_g="9"))
    expect(["client"], "a tick", lambda p: p["state"]["samples"]["9001"]["requested_columns"].append("Terpenes"))
    expect(["client"], "a new sample removed", lambda p: p["state"]["new_samples"].pop())
    expect(["client"], "a downloaded value", lambda p: p["document"]["samples"][0].update(sample_name="Other"))
    expect(["agent1"], "the signer's name", lambda p: p["state"]["signatures"]["agent1"].update(name="Other"))
    expect(everyone, "another package's signatures", lambda p: p.update(package_id="other"))
    expect(everyone, "no config to check them with", lambda p: p.pop("config"))
    expect([], "an audit entry removed", lambda p: p["state"]["audit"].pop())

    sent = copy.deepcopy(pkg)
    sent["sync"].update(status="sent", last_sent_at="2026-12-24T16:00:00+00:00")
    check(coc_hash.broken(sent) == [], "sending it changes nothing that is signed")

    print(f"\n{len(FAILURES)} FAILED" if FAILURES else "\nALL CHECKS PASSED")
    return 1 if FAILURES else 0


if __name__ == "__main__":
    sys.exit(main())
