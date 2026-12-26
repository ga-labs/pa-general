#!/usr/bin/env python3
"""Try the deployed relay the way the iPad app will: enroll, download an order, send, send again.

  python relay/smoke.py enroll --url <RelayUrl> --code XXXX-XXXX-XXXX
  python relay/smoke.py read --order 35
  python relay/smoke.py send --order 35 --sample 203
  python relay/smoke.py send --order 35 --sample 203 --new-sample
  python relay/smoke.py attach --order 35

read changes nothing. send writes a lab weight and initials to the sample; with --new-sample it also
adds a sample with one test to the order. attach puts a one-page PDF on the order, and shows the names (not
the values) in QBench's answers. Both work only on a location with "sandbox" in its name.
The device token is kept in private/relay-smoke.json (git-ignored). Standard library only.
"""
from __future__ import annotations

import argparse
import http.client
import json
import sys
import time
import urllib.error
import urllib.parse
import urllib.request
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
sys.path[:0] = [str(ROOT / "tools"), str(ROOT.parent / "shared")]
import coc_build  # noqa: E402
import coc_push  # noqa: E402
from qbench_client import QBenchError  # noqa: E402

TOKEN_FILE = ROOT / "private" / "relay-smoke.json"


class RelayClient:
    """The same operations as qbench_client.QBench, through the relay."""

    def __init__(self, url: str, token: str | None = None, location: str | None = None):
        self.url, self.token, self.location = url.rstrip("/"), token, location
        self.writes = 0

    def request(self, method: str, path: str, body=None):
        headers = {"Accept": "application/json"}
        if self.token:
            headers["Authorization"] = f"Bearer {self.token}"
        data = None
        if body is not None:
            data, headers["Content-Type"] = json.dumps(body).encode(), "application/json"
        req = urllib.request.Request(self.url + path, data=data, headers=headers, method=method)
        try:
            with urllib.request.urlopen(req, timeout=35) as resp:
                return json.loads(resp.read())
        except urllib.error.HTTPError as exc:
            raw = exc.read().decode("utf-8", errors="replace")
            try:
                error = json.loads(raw)["error"]
                message = f"{error['code']}: {error['message']}"
            except (ValueError, KeyError, TypeError):  # from API Gateway itself, not the relay
                message = raw[:200]
            raise QBenchError(f"{method} {path} -> {exc.code} {message}", exc.code) from None
        except (urllib.error.URLError, TimeoutError, OSError) as exc:
            raise QBenchError(f"{method} {path}: no response ({exc})") from None

    def _get(self, path):
        return self.request("GET", f"/v1/{self.location}/{path}")

    def _write(self, path, body):
        self.writes += 1
        return self.request("POST", f"/v1/{self.location}/{path}", body)

    def get_config(self): return self._get("config")
    def get_order(self, i): return self._get(f"order/{i}")
    def get_customer(self, i): return self._get(f"customers/{i}")
    def get_contacts(self, i): return self._get(f"customers/{i}/contacts")["data"]
    def update_order(self, i, fields): return self._write(f"order/{i}", fields)
    def update_sample(self, i, fields): return self._write(f"sample/{i}", fields)
    def create_sample(self, fields): return self._write("sample", fields)["id"]
    def create_test(self, s, a): return self._write("test", {"sample_id": s, "assay_id": a})["id"]
    def get_attachments(self, i): return self._get(f"order/{i}/attachments")
    def create_attachment(self, i, name, notes): return self._write(f"order/{i}/attachments", {"file_name": name, "notes": notes})


def enroll(url: str, code: str, token_file: Path) -> None:
    parts = urllib.parse.urlsplit(url)
    if parts.scheme != "https" and parts.hostname != "127.0.0.1":
        raise SystemExit("error: the relay's address must start with https://")
    got = RelayClient(url).request("POST", "/v1/enroll", {"code": code})
    token_file.parent.mkdir(exist_ok=True)
    token_file.write_text(json.dumps({"url": url, **got}), encoding="utf-8")
    print(f"enrolled as {got['device_name']}, for {', '.join(got['locations'])}")


def download(client: RelayClient, order_id) -> dict:
    started = time.monotonic()
    config = client.get_config()
    order = client.get_order(order_id)
    order_seconds = time.monotonic() - started
    customer_id = order.get("customer_account_id")
    doc, warnings = coc_build.build_document(
        order, client.get_customer(customer_id) if customer_id else None,
        client.get_contacts(customer_id) if customer_id else [], config)
    print(f"config {config.get('config_version')}; order {doc['order']['display_id'] or doc['order']['id']}: "
          f"{len(doc['samples'])} samples, {len(doc['order']['customer']['contacts'])} contacts "
          f"(config and order took {order_seconds:.1f} s)")
    for w in warnings:
        print(f"warning: {w}")
    return {**coc_push.new_package(doc), "config": config}


def send_test(client: RelayClient, order_id, sample_id: str, new_sample: bool) -> bool:
    if "sandbox" not in client.location:
        raise SystemExit(f"error: {client.location} is not a sandbox; this test only writes to sandboxes")
    pkg = download(client, order_id)
    config, tag = pkg["config"], time.strftime("SMOKE-%Y%m%d-%H%M%S")
    sample = next((s for s in pkg["document"]["samples"] if s["id"] == str(sample_id)), None)
    if not sample:
        raise SystemExit(f"error: sample {sample_id} is not on order {order_id}")
    weight = "1.25" if sample.get("lab_weight_g") != "1.25" else "2.50"  # always a change
    pkg["state"].update(status="finalized", samples={str(sample_id): {
        "fields": {"lab_weight_g": weight, "lab_initials": "SMOKE"},
        "requested_columns": sample["requested_columns"]}})
    if new_sample:
        fields = {f["id"]: "Smoke test" for f in config["form"]["sample_fields"] if f.get("required_for_new")}
        fields[config["writeback"]["new_sample_key"]] = tag
        pkg["state"]["new_samples"] = [{"local_id": tag, "fields": fields,
                                        "requested_columns": [config["assay_columns"][0]["key"]]}]

    def push(label: str) -> tuple[dict, int]:
        before = client.writes
        attempt = coc_push.push(pkg, config, client, lambda _: None)
        writes = client.writes - before
        print(f"{label}: {attempt['result']}, {writes} write(s)")
        for key in ("problems", "errors", "conflicts"):
            for line in attempt.get(key) or []:
                print(f"  {key[:-1]}: {line}")
        if attempt.get("error"):
            print(f"  stopped: {attempt['error']}")
        return attempt, writes

    first, wrote = push("send")
    if first["result"] != "sent":
        return False
    again, rewrote = push("send again")
    saved = next(s for s in client.get_order(order_id)["samples"] if str(s["id"]) == str(sample_id))
    checks = {
        "the changes were written": wrote >= (3 if new_sample else 1),
        "sending again wrote nothing": again["result"] == "sent" and rewrote == 0,
        "QBench has the new weight and initials": (saved.get("lab_weight_g"), saved.get("lab_initials")) == (weight, "SMOKE"),
    }
    for what, ok in checks.items():
        print(("  ok   " if ok else "  FAIL ") + what)
    return all(checks.values())


def shape(value):
    """The names and types in an answer, without its values: a link lets anyone who has it send a file."""
    if isinstance(value, dict):
        return {k: shape(v) for k, v in value.items()}
    if isinstance(value, list):
        return [shape(value[0]), f"{len(value)} in all"] if value else []
    return type(value).__name__


def texts(value) -> list[str]:
    if isinstance(value, (dict, list)):
        return [t for v in (value.values() if isinstance(value, dict) else value) for t in texts(v)]
    return [value] if isinstance(value, str) else []


def small_pdf(line: str) -> bytes:
    """A page with one line of text."""
    content = f"BT /F1 18 Tf 72 720 Td ({line}) Tj ET".encode("ascii")
    objects = [b"<< /Type /Catalog /Pages 2 0 R >>", b"<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
               b"<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Contents 4 0 R /Resources << /Font << /F1 5 0 R >> >> >>",
               b"<< /Length %d >>\nstream\n%s\nendstream" % (len(content), content),
               b"<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>"]
    out, offsets = b"%PDF-1.4\n", []
    for number, body in enumerate(objects, 1):
        offsets.append(len(out))
        out += b"%d 0 obj\n%s\nendobj\n" % (number, body)
    table = b"".join(b"%010d 00000 n \n" % offset for offset in offsets)
    return out + b"xref\n0 %d\n0000000000 65535 f \n%strailer\n<< /Size %d /Root 1 0 R >>\nstartxref\n%d\n%%%%EOF\n" % (
        len(objects) + 1, table, len(objects) + 1, len(out))


def put_file(url: str, data: bytes) -> int:
    """PUT without a Content-Type, as QBench asks; urllib would add one."""
    parts = urllib.parse.urlsplit(url)
    kind = http.client.HTTPSConnection if parts.scheme == "https" else http.client.HTTPConnection
    connection = kind(parts.netloc, timeout=60)
    try:
        connection.request("PUT", parts.path + ("?" + parts.query if parts.query else ""), body=data)
        return connection.getresponse().status
    except OSError as exc:
        raise QBenchError(f"sending the file: no response ({exc})") from None
    finally:
        connection.close()


def attach_test(client: RelayClient, order_id) -> bool:
    if "sandbox" not in client.location:
        raise SystemExit(f"error: {client.location} is not a sandbox; this test only writes to sandboxes")
    name = time.strftime("Smoke test %Y-%m-%d %H%M%S.pdf")
    before = client.get_attachments(order_id)
    print("attachments before:", json.dumps(shape(before)))
    made = client.create_attachment(order_id, name, "Made by relay/smoke.py")
    print("answer to a new one:", json.dumps(shape(made)))
    links = [t for t in texts(made) if t.startswith(("https://", "http://127.0.0.1"))]
    if len(links) != 1:
        print(f"  FAIL one link to send the file to (found {len(links)})")
        return False
    print("listed before the file is there:", name in texts(client.get_attachments(order_id)))
    status = put_file(links[0], small_pdf(f"Smoke test for order {order_id}. Made-up, safe to delete."))
    for _ in range(10):  # QBench lists it some seconds after the file has arrived
        after = client.get_attachments(order_id)
        if name in texts(after):
            break
        time.sleep(3)
    print("attachments after:", json.dumps(shape(after)))
    checks = {f"the file was accepted ({status})": status in (200, 201, 204), f"{name} is on the order": name in texts(after)}
    for what, ok in checks.items():
        print(("  ok   " if ok else "  FAIL ") + what)
    return all(checks.values())


def main(argv: list[str] | None = None, token_file: Path = TOKEN_FILE) -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = ap.add_subparsers(dest="cmd", required=True)
    p = sub.add_parser("enroll", help="swap a one-time code for a device token")
    p.add_argument("--url", required=True, help="RelayUrl from the deploy")
    p.add_argument("--code", required=True)
    p_read = sub.add_parser("read", help="download an order; changes nothing")
    p_send = sub.add_parser("send", help="send test values to a sandbox sample, twice")
    p_send.add_argument("--sample", required=True)
    p_send.add_argument("--new-sample", action="store_true", help="also add a sample with one test")
    p_attach = sub.add_parser("attach", help="attach a one-page PDF to a sandbox order")
    for p in (p_read, p_send, p_attach):
        p.add_argument("--order", type=int, required=True)
        p.add_argument("--location", help="needed only if the device has more than one")
    args = ap.parse_args(argv)
    try:
        if args.cmd == "enroll":
            enroll(args.url, args.code, token_file)
            return 0
        if not token_file.exists():
            print("error: not enrolled yet; run enroll first", file=sys.stderr)
            return 1
        saved = json.loads(token_file.read_text(encoding="utf-8"))
        if not args.location and len(saved["locations"]) > 1:
            print(f"error: say which --location: {', '.join(saved['locations'])}", file=sys.stderr)
            return 1
        client = RelayClient(saved["url"], saved["device_token"], args.location or saved["locations"][0])
        if args.cmd == "read":
            download(client, args.order)
            return 0
        if args.cmd == "attach":
            return 0 if attach_test(client, args.order) else 1
        return 0 if send_test(client, args.order, args.sample, args.new_sample) else 1
    except QBenchError as exc:
        print(f"error: {exc}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main())
