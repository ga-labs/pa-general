#!/usr/bin/env python3
"""Enroll, block and list the iPads that may use the relay.

  python tools/coc_device.py enroll --name "MA iPad 3" --location ma
  python tools/coc_device.py block  --name "MA iPad 3"
  python tools/coc_device.py list

Uses your own AWS sign-in (--profile / --region, or the usual AWS settings), which needs the
DeviceAdminPolicy from relay/template.yaml. Needs boto3 (relay/requirements-dev.txt).
"""
from __future__ import annotations

import argparse
import datetime as dt
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / "relay" / "src"))


def main(argv: list[str] | None = None, store=None) -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--profile", help="AWS profile")
    ap.add_argument("--region", help="AWS region of the relay")
    sub = ap.add_subparsers(dest="cmd", required=True)
    p = sub.add_parser("enroll", help="make a one-time code to type into a new iPad")
    p.add_argument("--name", required=True)
    p.add_argument("--location", required=True, action="append", help="repeat for more than one")
    p.add_argument("--hours", type=float, default=24, help="how long the code works (default 24)")
    p = sub.add_parser("block", help="refuse a lost iPad from now on, and cancel unused codes for it")
    p.add_argument("--name", required=True)
    sub.add_parser("list", help="show every device and unused code")
    args = ap.parse_args(argv)

    if args.cmd == "enroll":
        known = sorted(f.stem for f in (ROOT / "config").glob("*.json"))
        for loc in args.location:
            if loc not in known:
                print(f"error: no config/{loc}.json (known: {', '.join(known)})", file=sys.stderr)
                return 1
        if args.hours <= 0:
            print("error: --hours must be more than 0", file=sys.stderr)
            return 1
    if store is None:
        import boto3
        from devices import DeviceStore
        store = DeviceStore(boto3.Session(profile_name=args.profile, region_name=args.region).resource("dynamodb"))

    if args.cmd == "enroll":
        try:
            code = store.create_code(args.name, args.location, args.hours)
        except ValueError as exc:
            print(f"error: {exc}", file=sys.stderr)
            return 1
        until = dt.datetime.now().astimezone() + dt.timedelta(hours=args.hours)
        print(f"enrollment code for {args.name}: {code}")
        print(f"works once, until {until:%Y-%m-%d %H:%M %Z}. It can't be shown again.")
    elif args.cmd == "block":
        devices, codes = store.block(args.name)
        if not devices and not codes:
            print(f"error: no active device or unused code is called {args.name!r}; see the list command", file=sys.stderr)
            return 1
        print(f"{args.name}: {devices} device(s) blocked, {codes} unused code(s) canceled")
    else:
        for d in store.list_devices():
            print(f"{d['status']:8} {d['device_name']}  [{', '.join(d['locations'])}]  "
                  f"enrolled {d['enrolled_at']}, last seen {d['last_seen_at']}")
        for c in store.list_codes():
            until = dt.datetime.fromtimestamp(int(c["expires_at"])).astimezone()
            print(f"{'code':8} {c['device_name']}  [{', '.join(c['locations'])}]  unused, until {until:%Y-%m-%d %H:%M %Z}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
