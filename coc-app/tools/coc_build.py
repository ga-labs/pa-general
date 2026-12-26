#!/usr/bin/env python3
"""Build the Chain of Custody JSON the iPad app works from, straight from the QBench API.

One order comes from API v1 (GET /qbench/api/v1/order/{id} returns the order, its samples
and any tests in one call). The customer and its contacts come from API v2 with the same
token. Everything that differs between labs (form details, assay columns) is in a location
config file such as config/ma.json. The output follows "CocDocument" in coc-schema.json.

Usage
  python tools/coc_build.py api   --config config/ma.json --order 17302 --out coc-17302.json
  python tools/coc_build.py files --config config/ma.json --order-file private/order-return.json \
        --customer-file private/customer-return.json [--contacts-file contacts.json] --out coc.json

API access (see shared/qbench_client.py) reads these environment variables:
  QBENCH_BASE_URL       e.g. https://yourlab.qbench.net
  QBENCH_CLIENT_ID      API client id      (Configuration > Application > Developer)
  QBENCH_CLIENT_SECRET  API client secret

Add --package to get the offline package the app stores (see coc_push.py).
Standard library only.
"""
from __future__ import annotations

import argparse
import datetime as dt
import json
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "shared"))
import qbench_client  # noqa: E402

SCHEMA_VERSION = "1.0"

# The order and sample fields copied into the document are location-specific: they come from
# the config's "fields" block (CocDocument field -> v1 field), e.g. config/ma.json.


# --------------------------------------------------------------------------- building


def text(value) -> str | None:
    """A QBench value as display text, or None when there is nothing to show.

    Multi-select fields are lists ("Ethanol, Butane", not "['Ethanol']"); checkboxes are
    booleans (True -> "Yes", False -> nothing, as the paper form leaves the box empty).
    """
    if value is None or value is False:
        return None
    if value is True:
        return "Yes"
    if isinstance(value, (list, tuple)):
        joined = ", ".join(str(v).strip() for v in value if v not in (None, ""))
        return joined or None
    s = str(value).strip()
    return s or None


def _ids(values) -> set[str]:
    return {str(v) for v in values}


def build_document(order: dict, customer: dict | None, contacts: list[dict] | None,
                   config: dict, generated_at: str | None = None) -> tuple[dict, list[str]]:
    """Turn API responses into a CocDocument. Returns (document, warnings)."""
    warnings: list[str] = []
    columns = config["assay_columns"]
    order_fields, sample_fields = config["fields"]["order"], config["fields"]["sample"]
    column_of: dict[str, str] = {}
    for col in columns:
        for aid in _ids(col["assay_ids"]):
            if aid in column_of:
                warnings.append(f"config: assay {aid} is in both {column_of[aid]!r} and {col['key']!r}")
            column_of.setdefault(aid, col["key"])

    customer = customer or {}
    if customer and str(customer.get("id")) != str(order.get("customer_account_id")):
        warnings.append(f"customer {customer.get('id')} does not match the order's customer "
                        f"{order.get('customer_account_id')}")
    if not customer:
        warnings.append("no customer record: company name, CCC number and address will be empty")

    samples = []
    unmapped: dict[str, str] = {}
    for s in order.get("samples") or []:
        tests = []
        requested = []
        for t in s.get("tests") or []:
            assay = t.get("assay") or {}
            aid = str(t.get("assay_id", assay.get("id")))
            tests.append({"assay_id": aid, "abbreviation": text(assay.get("abbreviation"))})
            col = column_of.get(aid)
            if col and col not in requested:
                requested.append(col)
            elif not col:
                unmapped[aid] = assay.get("title") or assay.get("abbreviation") or "?"
        sample = {"id": str(s["id"]), "display_id": text(s.get("custom_formatted_id"))}
        sample.update({k: text(s.get(src)) for k, src in sample_fields.items()})
        # keep the form's column order
        sample["requested_columns"] = [c["key"] for c in columns if c["key"] in requested]
        sample["tests"] = tests
        samples.append(sample)
    for aid, title in sorted(unmapped.items()):
        warnings.append(f"assay {aid} ({title}) is on this order but in no form column")

    doc = {
        "schema_version": SCHEMA_VERSION,
        "kind": "coc-document",
        "generated_at": generated_at or dt.datetime.now(dt.timezone.utc).isoformat(timespec="seconds"),
        "source": {
            "builder": "coc_build.py",
            "location": config.get("location"),
            "kvstore_id": config.get("kvstore_id"),
            "order_api": "v1",
            "customer_api": "v2",
            "order_last_updated": text(order.get("last_updated")),
        },
        "lab": config["lab"],
        "assay_columns": columns,
        "order": {
            "id": str(order["id"]),
            "display_id": text(order.get("custom_formatted_id")),
            **{k: text(order.get(src)) for k, src in order_fields.items()},
            "customer": {
                "id": text(customer.get("id") or order.get("customer_account_id")),
                "name": text(customer.get("customer_name")) or "",
                "license_number": text(customer.get("license_number")),
                "phone": text(customer.get("phone")),
                "address_lines": [ln.strip() for ln in (customer.get("address") or "").split("\n") if ln.strip()],
                # every contact for this customer: the app offers them as a dropdown / autocomplete
                "contacts": sorted(
                    ({"id": str(c["id"]),
                      "first_name": text(c.get("first_name")),
                      "last_name": text(c.get("last_name")),
                      "phone": text(c.get("phone") or c.get("mobile")),
                      "email": text(c.get("email_address"))} for c in contacts or [] if c.get("id") is not None),
                    key=lambda c: ((c["last_name"] or "").lower(), (c["first_name"] or "").lower())),
            },
        },
        "samples": samples,
    }
    return doc, warnings


# --------------------------------------------------------------------------- CLI


def _load(path: str):
    with open(path, encoding="utf-8") as fh:
        return json.load(fh)


def _unwrap(payload, many: bool = False):
    """Accept a raw API response ({"data": ...}) or the bare object/list."""
    if isinstance(payload, dict) and "data" in payload and ("_self" in payload or "total_pages" in payload or len(payload) <= 4):
        payload = payload["data"]
    return payload if not many or isinstance(payload, list) else [payload]


def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = ap.add_subparsers(dest="cmd", required=True)
    p_api = sub.add_parser("api", help="fetch the order, customer and contacts from QBench")
    p_api.add_argument("--order", type=int, required=True)
    p_files = sub.add_parser("files", help="build from saved API responses")
    p_files.add_argument("--order-file", required=True)
    p_files.add_argument("--customer-file")
    p_files.add_argument("--contacts-file")
    for p in (p_api, p_files):
        p.add_argument("--config", required=True, help="location config, e.g. config/ma.json")
        p.add_argument("--env", help="credentials file (KEY=VALUE), e.g. ../private/sandbox.env")
        p.add_argument("--out", help="write the JSON here instead of printing it")
        p.add_argument("--package", action="store_true",
                       help="output an offline package (document + empty form state + sync log), "
                            "the file the app keeps on the iPad")
    args = ap.parse_args(argv)

    config = _load(args.config)
    try:
        if args.cmd == "api":
            client = qbench_client.from_env(args.env)
            order = client.get_order(args.order)
            cust_id = order.get("customer_account_id")
            customer = client.get_customer(cust_id) if cust_id else None
            contacts = client.get_contacts(cust_id) if cust_id else []
        else:
            order = _load(args.order_file)
            customer = _unwrap(_load(args.customer_file)) if args.customer_file else None
            contacts = _unwrap(_load(args.contacts_file), many=True) if args.contacts_file else None
    except (qbench_client.QBenchError, OSError, ValueError) as exc:
        print(f"error: {exc}", file=sys.stderr)
        return 1

    doc, warnings = build_document(order, customer, contacts, config)
    for w in warnings:
        print(f"warning: {w}", file=sys.stderr)
    if args.cmd == "files" and not args.contacts_file:
        print("note: no contacts file given, so the contact list is empty", file=sys.stderr)

    payload = doc
    if args.package:
        import coc_push
        payload = coc_push.new_package(doc)
    out = json.dumps(payload, indent=2, ensure_ascii=False)
    if args.out:
        with open(args.out, "w", encoding="utf-8") as fh:
            fh.write(out + "\n")
        print(f"wrote {args.out}: order {doc['order']['display_id'] or doc['order']['id']}, "
              f"{len(doc['samples'])} samples, {len(out) // 1024} KB", file=sys.stderr)
    else:
        print(out)
    return 0


if __name__ == "__main__":
    sys.exit(main())
