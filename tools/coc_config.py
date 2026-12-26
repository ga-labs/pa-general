#!/usr/bin/env python3
"""Check location configs, and publish one for the iPads to download.

  python tools/coc_config.py check
  python tools/coc_config.py publish --location ma --bucket BUCKET --dry-run
  python tools/coc_config.py publish --location ma --bucket BUCKET

A published config is used by every order downloaded from then on; COCs already on an iPad keep
theirs. To roll back, check out the earlier config/<location>.json and publish it again.
Publishing needs boto3 (relay/requirements-dev.txt) and AWS write access to the bucket.
"""
from __future__ import annotations

import argparse
import datetime as dt
import json
import string
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from coc_hash import signed_by  # noqa: E402

ROOT = Path(__file__).resolve().parent.parent
SCHEMA = json.loads((ROOT / "coc-app" / "coc-schema.json").read_text(encoding="utf-8"))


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


# ---------------------------------------------------------------- config rules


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
    errs += signature_errors(config) + print_errors(config)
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
        elif read["order"].get(f.get("source")) != (spec if isinstance(spec, str) else spec["field"]):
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


def print_errors(config: dict) -> list[str]:
    form, errs = config["form"], []
    fields = {f["id"] for s in form["sections"] for f in s["fields"]}
    roles = {s["role"] for s in form.get("signatures", [])}
    seen = set()
    for item in (i for s in form.get("print", {}).get("sections", []) for row in s["rows"] for i in row):
        kinds = [k for k in ("field", "signature", "show", "statement", "text") if k in item]
        if len(kinds) != 1:
            errs.append(f"print item {item} must have exactly one of field, signature, show, statement and text")
            continue
        kind, value = kinds[0], item[kinds[0]]
        if kind == "field" and value not in fields:
            errs.append(f"print: {value!r} is not an order field on the form")
        if kind in ("signature", "statement") and value not in roles:
            errs.append(f"print: signature {value!r} is not on the form")
        if item.get("width", 1) <= 0:
            errs.append(f"print: the width of {value!r} must be more than 0")
        if kind != "text" and (kind, value) in seen:
            errs.append(f"print: {kind} {value!r} is there twice")
        seen.add((kind, value))
    return errs


def signature_errors(config: dict) -> list[str]:
    sections, signatures = config["form"]["sections"], config["form"].get("signatures")
    if signatures is None:
        return []
    errs = []
    roles = [s["role"] for s in signatures]
    errs += [f"signature {r!r} is listed twice" for r in sorted({r for r in roles if roles.count(r) > 1})]
    errs += [f"signature {r!r} is required but not on the form"
             for r in config["lab"].get("required_signatures", []) if r not in roles]
    for part in [*sections, *(f for s in sections for f in s["fields"]), *config["form"]["sample_fields"]]:
        errs += [f"{part['id']!r} is signed_by {r!r}, which is not on the form"
                 for r in part.get("signed_by", []) if r not in roles]
    signers = {f["id"]: signed_by(f, s) for s in sections for f in s["fields"]
               if f["type"] == "text" and not f.get("readonly")}
    for s in signatures:
        if s.get("section") and s["section"] not in [x["id"] for x in sections]:
            errs.append(f"signature {s['role']!r}: no section {s['section']!r}")
        # signing fills the name in, which must not void anyone else's signature
        if s.get("name_field") and signers.get(s["name_field"]) != [s["role"]]:
            errs.append(f"signature {s['role']!r}: name_field must be a text field that only this role signs")
    return errs


# ---------------------------------------------------------------- publishing


def strip_notes(value):
    """Without the "_..." notes, which are for people editing the file."""
    if isinstance(value, dict):
        return {k: strip_notes(v) for k, v in value.items() if not k.startswith("_")}
    return [strip_notes(v) for v in value] if isinstance(value, list) else value


def publish(config: dict, bucket: str, s3, dry_run: bool = False) -> str | None:
    """Returns the new config_version, or None if this is what is already published."""
    key = f"config/{config['location']}.json"
    config = strip_notes(config)
    try:
        live = json.loads(s3.get_object(Bucket=bucket, Key=key)["Body"].read())
    except s3.exceptions.NoSuchKey:
        live = {}
    print(f"published now: {live.get('config_version', 'nothing')}")
    changed = [k for k in sorted({*live, *config} - {"config_version"}) if live.get(k) != config.get(k)]
    if not changed:
        print("no changes")
        return None
    print(f"changed: {', '.join(changed)}")
    version = dt.datetime.now(dt.timezone.utc).strftime("%Y%m%dT%H%M%SZ")
    if not dry_run:
        s3.put_object(Bucket=bucket, Key=key, ContentType="application/json",
                      Body=json.dumps({"config_version": version, **config}, ensure_ascii=False).encode())
    return version


def main(argv: list[str] | None = None, s3=None) -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = ap.add_subparsers(dest="cmd", required=True)
    sub.add_parser("check", help="check every config/*.json")
    p = sub.add_parser("publish", help="check one config and publish it")
    p.add_argument("--location", required=True)
    p.add_argument("--bucket", required=True, help="ConfigBucket from the relay's outputs")
    p.add_argument("--dry-run", action="store_true", help="show what would change")
    p.add_argument("--profile", help="AWS profile")
    p.add_argument("--region", help="AWS region of the relay")
    args = ap.parse_args(argv)

    names = [args.location] if args.cmd == "publish" else sorted(f.stem for f in (ROOT / "config").glob("*.json"))
    failed = False
    for name in names:
        try:
            config = json.loads((ROOT / "config" / f"{name}.json").read_text(encoding="utf-8"))
        except (OSError, ValueError) as exc:
            print(f"error: config/{name}.json: {exc}", file=sys.stderr)
            return 1
        errs = config_errors(config)
        if config.get("location") != name:
            errs.append(f"location is {config.get('location')!r}, but the file is called {name}.json")
        for e in errs:
            print(f"error: config/{name}.json: {e}", file=sys.stderr)
        failed = failed or bool(errs)
    if failed:
        return 1
    if args.cmd == "check":
        print(f"ok: {', '.join(names)}")
        return 0
    if s3 is None:
        import boto3
        s3 = boto3.Session(profile_name=args.profile, region_name=args.region).client("s3")
    version = publish(config, args.bucket, s3, args.dry_run)
    if version:
        print("dry run: nothing published" if args.dry_run else f"published {args.location} as {version}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
