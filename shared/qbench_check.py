#!/usr/bin/env python3
"""Read-only check of a QBench connection: signs in, then reads a few things a location
config needs. Makes no changes.

  python shared/qbench_check.py --env private/sandbox.env [--order 123] [--kvstore <id>]

Prints the host, whether sign-in worked, the assays (id, abbreviation, title) and, if asked,
an order's summary and a kvstore entry. Never prints the client secret or the token.
"""
from __future__ import annotations

import argparse
import json
import sys
import urllib.parse
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import qbench_client  # noqa: E402


def main(argv=None) -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--env", help="credentials file (KEY=VALUE); default: environment variables")
    ap.add_argument("--order", type=int, help="also summarize this order (v1)")
    ap.add_argument("--kvstore", help="also read this kvstore entry (v2)")
    args = ap.parse_args(argv)

    client = qbench_client.from_env(args.env)
    print(f"host: {urllib.parse.urlsplit(client.base).netloc}")
    try:
        client.token()
    except qbench_client.QBenchError as e:
        print(f"sign-in failed: {e}")
        return 1
    print("sign-in: ok")

    try:
        rows, page = [], 1
        while True:
            res = client.request("GET", "/qbench/api/v2/assays", query={"page_num": page, "page_size": 50})
            rows += res.get("data") or []
            if page >= (res.get("total_pages") or 1):
                break
            page += 1
        print(f"assays ({len(rows)}):")
        for a in sorted(rows, key=lambda a: int(a.get("id", 0))):
            print(f"  {a.get('id'):>5}  {a.get('abbreviation') or '':<12} {a.get('title') or ''}")
    except qbench_client.QBenchError as e:
        print(f"assays: not read ({e})")

    if args.kvstore:
        try:
            kv = client.request("GET", f"/qbench/api/v2/kvstores/{urllib.parse.quote(args.kvstore)}")
            print("kvstore:", json.dumps(kv)[:2000])
        except qbench_client.QBenchError as e:
            print(f"kvstore: not read ({e})")

    if args.order:
        order = client.get_order(args.order)
        samples = order.get("samples") or []
        assay_ids = sorted({t.get("assay_id") for s in samples for t in s.get("tests") or []},
                           key=lambda x: int(x or 0))
        print(f"order {order.get('id')} ({order.get('custom_formatted_id')}): customer "
              f"{order.get('customer_account_id')}, {len(samples)} samples, assays on tests {assay_ids}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
