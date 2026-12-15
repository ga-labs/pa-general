#!/usr/bin/env python3
"""Test creator: look up a QBench order, add tests to one of its samples, export the new test IDs.

  python app.py --env ../private/sandbox.env [--port 8765]

Serves a page on this computer only (127.0.0.1). The QBench credentials stay in this process and
are never sent to the page. Standard library only; uses ../tools/qbench_client.py.
"""
from __future__ import annotations

import argparse
import json
import re
import sys
import time
import urllib.parse
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE.parent / "tools"))
from qbench_client import QBench, QBenchError, from_env  # noqa: E402

RATE_LIMIT_WAITS = (2, 5, 10)  # seconds before each retry of a 429


class ApiError(Exception):
    def __init__(self, status: int, message: str, uncertain: bool = False):
        super().__init__(message)
        self.status = status
        self.uncertain = uncertain  # the test may have been created even though this failed


def call(fn, *args, **kwargs):
    """Calls QBench, waiting and retrying only on 429: QBench refused that call, so repeating
    it can't create a duplicate."""
    for wait in (*RATE_LIMIT_WAITS, None):
        try:
            return fn(*args, **kwargs)
        except QBenchError as e:
            if e.status != 429 or wait is None:
                raise
            time.sleep(wait)


def get_order(qb: QBench, order_id: int) -> dict:
    try:
        order = call(qb.get_order, order_id)
    except QBenchError as e:
        if e.status == 404:
            raise ApiError(404, f"Order {order_id} was not found in QBench.") from None
        raise
    return {
        "id": order.get("id"),
        "number": order.get("custom_formatted_id"),
        "state": order.get("state"),
        "samples": [{
            "id": s.get("id"),
            "name": s.get("sample_name"),
            "matrix": s.get("s_matrix"),
            "tests": [{
                "id": t.get("id"),
                "assay_id": t.get("assay_id"),
                "assay": (t.get("assay") or {}).get("title"),
                "state": t.get("state"),
            } for t in s.get("tests") or []],
        } for s in order.get("samples") or []],
    }


def get_assays(qb: QBench) -> list[dict]:
    rows, page = [], 1
    while True:
        res = call(qb.request, "GET", "/qbench/api/v2/assays", query={"page_num": page, "page_size": 50})
        rows += res.get("data") or []
        if page >= int(res.get("total_pages") or 1):
            break
        page += 1
    return sorted(({"id": a["id"], "title": a.get("title") or f"Assay {a['id']}"}
                   for a in rows if a.get("active") is not False),
                  key=lambda a: a["title"].lower())


def create_test(qb: QBench, body: dict) -> dict:
    ids = [body.get("sample_id"), body.get("assay_id")]
    if not all(type(i) is int and i > 0 for i in ids):
        raise ApiError(400, "sample_id and assay_id must be positive whole numbers.")
    try:
        return {"test_id": call(qb.create_test, *ids)}
    except QBenchError as e:
        # A 4xx is a refusal. No response, or a server error, leaves the outcome unknown.
        uncertain = e.status is None or e.status >= 500
        raise ApiError(502, str(e), uncertain) from None
    except (KeyError, TypeError, ValueError):
        raise ApiError(502, "QBench's reply had no test id.", uncertain=True) from None


class Handler(BaseHTTPRequestHandler):
    def route(self, method: str) -> None:
        # Only this page may call the server: a Host check stops DNS rebinding, and the custom
        # header can't be sent by another site without a CORS approval we never give.
        port = self.server.server_address[1]
        if self.headers.get("Host") not in (f"127.0.0.1:{port}", f"localhost:{port}"):
            return self.reply(403, {"error": "Forbidden"})
        path = urllib.parse.urlsplit(self.path).path
        if method == "GET" and path == "/":
            return self.reply(200, (HERE / "index.html").read_bytes(), "text/html; charset=utf-8")
        if self.headers.get("X-Test-Creator") != "1":
            return self.reply(403, {"error": "Forbidden"})

        qb = self.server.qbench
        try:
            if method == "GET" and path == "/api/assays":
                result = {"host": urllib.parse.urlsplit(qb.base).netloc, "assays": get_assays(qb)}
            elif method == "GET" and (m := re.fullmatch(r"/api/orders/([0-9]{1,12})", path)):
                result = get_order(qb, int(m[1]))
            elif method == "POST" and path == "/api/tests":
                try:
                    body = json.loads(self.rfile.read(int(self.headers.get("Content-Length") or 0)))
                except ValueError:
                    body = None
                if not isinstance(body, dict):
                    raise ApiError(400, "Expected a JSON object.")
                result = create_test(qb, body)
            else:
                raise ApiError(404, "Not found")
        except ApiError as e:
            return self.reply(e.status, {"error": str(e), "uncertain": e.uncertain})
        except (QBenchError, ValueError) as e:
            return self.reply(502, {"error": str(e)})
        self.reply(200, result)

    def do_GET(self):
        self.route("GET")

    def do_POST(self):
        self.route("POST")

    def reply(self, status: int, body, content_type: str = "application/json") -> None:
        data = body if isinstance(body, bytes) else json.dumps(body).encode()
        self.send_response(status)
        self.send_header("Content-Type", content_type)
        self.send_header("Content-Length", str(len(data)))
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        self.wfile.write(data)


def make_server(qb: QBench, port: int) -> ThreadingHTTPServer:
    server = ThreadingHTTPServer(("127.0.0.1", port), Handler)
    server.qbench = qb
    return server


def main(argv=None) -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--env", help="credentials file (KEY=VALUE); default: environment variables")
    ap.add_argument("--port", type=int, default=8765)
    args = ap.parse_args(argv)
    qb = from_env(args.env)
    server = make_server(qb, args.port)
    print(f"QBench: {urllib.parse.urlsplit(qb.base).netloc}")
    print(f"Open http://localhost:{args.port}  (Ctrl+C to stop)", flush=True)
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        pass
    return 0


if __name__ == "__main__":
    sys.exit(main())
