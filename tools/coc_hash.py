#!/usr/bin/env python3
"""Check the hashes in a COC package: was anything changed after it was signed or finalized?

  python tools/coc_hash.py private/coc-....json

Exit code 0: everything that is signed or finalized is as it was. The rules are in coc-app/coc-schema.json
(Signature.section_hash, CocState.document_hash). The app computes them in Swift (Seals.swift); this is the
reference its tests compare against.
"""
from __future__ import annotations

import argparse
import hashlib
import json
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from coc_build import text  # noqa: E402

ROLES = ("client", "agent1", "agent2", "verifier1", "verifier2")


def canonical(value) -> bytes:
    return json.dumps(value, sort_keys=True, separators=(",", ":"), ensure_ascii=False).encode("utf-8")


def sha256(value) -> str:
    return hashlib.sha256(canonical(value)).hexdigest()


def signed_by(field: dict, section: dict | None = None) -> list[str]:
    """Whose signatures lock a field."""
    for part in (field, section or {}):
        if "signed_by" in part:
            return part["signed_by"]
    lab_only = field.get("lab_only") or (section or {}).get("lab_only")
    return ["verifier1", "verifier2"] if lab_only else ["client"]


def attested(pkg: dict, role: str) -> dict:
    """The values this role's signature locks."""
    config, doc, state = pkg["config"], pkg["document"], pkg["state"]
    form, entries = config["form"], state["samples"]

    fields = {}
    for section in form["sections"]:
        for f in section["fields"]:
            if role in signed_by(f, section):
                if f["type"] == "contact":
                    fields[f["id"]] = state.get("contact_id")
                else:
                    fields[f["id"]] = state["fields"].get(f["id"], text(doc["order"].get(f.get("source"))))
    locked = [f["id"] for f in form["sample_fields"] if role in signed_by(f)]

    def part(edited: dict, original: dict, columns: list[str]) -> dict:
        out = {"fields": filled({k: edited.get(k, text(original.get(k))) for k in locked})}
        if role == "client":
            out["columns"] = sorted(set(columns))
        return out

    def start(sample: dict) -> list[str]:
        """The requested columns that have all the tests a tick creates."""
        assays = {str(t["assay_id"]) for t in sample.get("tests", [])}
        return [c["key"] for c in config["assay_columns"] if c["key"] in sample.get("requested_columns", [])
                and c.get("create_assay_ids") and assays >= {str(a) for a in c["create_assay_ids"]}]

    samples = {}
    for s in doc["samples"]:
        entry = entries.get(str(s["id"]))
        samples[str(s["id"])] = part((entry or {}).get("fields", {}), s,
                                     start(s) if entry is None else entry.get("requested_columns", []))
    new = {s["local_id"]: part(s["fields"], {}, s.get("requested_columns", [])) for s in state["new_samples"]}
    if role != "client":
        samples, new = ({k: v for k, v in part.items() if v["fields"]} for part in (samples, new))
    return {"fields": filled(fields), "samples": samples, "new_samples": new}


def filled(fields: dict) -> dict:
    return {k: v for k, v in fields.items() if v}


def section_hash(pkg: dict, role: str, signature: dict | None = None) -> str:
    signature = signature or pkg["state"]["signatures"][role]
    value = {"package_id": pkg["package_id"], "role": role,
             "signature": {k: v for k, v in signature.items() if k != "section_hash"}, **attested(pkg, role)}
    if role == "client":
        value["document"] = pkg["document"]
    return sha256(value)


def document_hash(pkg: dict) -> str:
    rest = {k: v for k, v in pkg.items() if k != "sync"}
    rest["state"] = {k: v for k, v in pkg["state"].items() if k != "document_hash"}
    return sha256(rest)


def broken(pkg: dict) -> list[str]:
    """What no longer matches its hash: signature roles, and "document" for a finalized COC."""
    state = pkg["state"]
    # without its config there is no telling what a signature locks, so it can't be confirmed
    out = [role for role, s in state["signatures"].items()
           if role not in ROLES or not pkg.get("config") or section_hash(pkg, role) != s["section_hash"]]
    if state["status"] == "finalized" and document_hash(pkg) != state.get("document_hash"):
        out.append("document")
    return out


def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("package", type=Path)
    pkg = json.loads(ap.parse_args(argv).package.read_text(encoding="utf-8"))
    bad = broken(pkg)
    for role, s in pkg["state"]["signatures"].items():
        print(f"{role}: {s['name']}, {s['signed_at']}: " + ("CHANGED since it was signed" if role in bad else "intact"))
    if pkg["state"]["status"] == "finalized":
        print("finalized: " + ("CHANGED since" if "document" in bad else "intact"))
    elif not pkg["state"]["signatures"]:
        print("not signed or finalized yet")
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())
