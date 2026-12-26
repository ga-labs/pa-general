#!/usr/bin/env python3
"""Test creator: look up a QBench order, add tests to one of its samples, export the new test IDs.

  python app.py --env ../private/sandbox.env [--port 8765]

Serves a page on this computer only (127.0.0.1). The QBench credentials stay in this process and
are never sent to the page. Standard library only; uses ../shared/qbench_client.py.

The portable app made by build.py has sandbox credentials built in, encrypted with a password. It
opens the browser by itself, and does nothing with QBench until that password is entered.
"""
from __future__ import annotations

import argparse
import json
import os
import re
import secrets
import sys
import threading
import time
import urllib.parse
import webbrowser
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

HERE = Path(__file__).resolve().parent
if not getattr(sys, "frozen", False):  # the portable app has qbench_client built in
    sys.path.insert(0, str(HERE.parent / "shared"))
import vault  # noqa: E402
from qbench_client import QBench, QBenchError, from_env  # noqa: E402

LOCKED_FILE = "credentials.locked"  # added to the portable app by build.py

RATE_LIMIT_WAITS = (2, 5, 10)  # seconds before each retry of a 429
MAX_TESTS = 100  # per click; index.html has the same limit


class ApiError(Exception):
    def __init__(self, status: int, message: str, uncertain: bool = False):
        super().__init__(message)
        self.status = status
        self.uncertain = uncertain  # tests may have been created even though this failed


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


def create_tests(qb: QBench, body: dict) -> dict:
    """Creates `quantity` tests of one assay on one sample, in a single v2 call."""
    sample_id, assay_id, quantity = (body.get(k) for k in ("sample_id", "assay_id", "quantity"))
    if not all(type(i) is int and i > 0 for i in (sample_id, assay_id, quantity)) or quantity > MAX_TESTS:
        raise ApiError(400, f"sample_id and assay_id must be positive whole numbers, and quantity 1 to {MAX_TESTS}.")
    tests = [{"sample_id": sample_id, "assay_id": assay_id}] * quantity
    try:
        res = call(qb.request, "POST", "/qbench/api/v2/tests", body=tests)
        return {"tests": [{"id": int(t["id"]), "state": t.get("state")} for t in res["data"]]}
    except QBenchError as e:
        # No response, or a server error, leaves the outcome unknown.
        raise ApiError(502, str(e), e.status is None or e.status >= 500) from None
    except (AttributeError, KeyError, TypeError, ValueError):
        raise ApiError(502, "QBench's reply didn't list the new test IDs.", uncertain=True) from None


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

        try:
            if method == "POST" and path == "/api/login":
                return self.login(self.body())
            if not self.signed_in():
                raise ApiError(401, "Enter the password to continue.")
            qb = self.server.qbench
            if method == "GET" and path == "/api/assays":
                result = {"host": urllib.parse.urlsplit(qb.base).netloc, "assays": get_assays(qb)}
            elif method == "GET" and (m := re.fullmatch(r"/api/orders/([0-9]{1,12})", path)):
                result = get_order(qb, int(m[1]))
            elif method == "POST" and path == "/api/tests":
                result = create_tests(qb, self.body())
            else:
                raise ApiError(404, "Not found")
        except ApiError as e:
            return self.reply(e.status, {"error": str(e), "uncertain": e.uncertain})
        except (QBenchError, ValueError) as e:
            return self.reply(502, {"error": str(e)})
        self.reply(200, result)

    def body(self) -> dict:
        try:
            body = json.loads(self.rfile.read(int(self.headers.get("Content-Length") or 0)))
        except ValueError:
            body = None
        if not isinstance(body, dict):
            raise ApiError(400, "Expected a JSON object.")
        return body

    def signed_in(self) -> bool:
        """Always true with --env, where there's no password."""
        if self.server.locked is None:
            return True
        cookies = (self.headers.get("Cookie") or "").split("; ")
        return self.server.qbench is not None and any(
            secrets.compare_digest(c.encode(), f"session={self.server.session}".encode()) for c in cookies)

    def login(self, body: dict) -> None:
        if self.server.locked is None:
            raise ApiError(404, "Not found")
        with self.server.login_lock:  # one guess at a time
            try:
                values = vault.unlock(self.server.locked, str(body.get("password") or ""))
            except ValueError:
                raise ApiError(403, "That password isn't right.") from None
            if self.server.qbench is None:
                self.server.qbench = QBench(**values)
        self.reply(200, {}, cookie=f"session={self.server.session}; HttpOnly; SameSite=Strict; Path=/")

    def do_GET(self):
        self.route("GET")

    def do_POST(self):
        self.route("POST")

    def reply(self, status: int, body, content_type: str = "application/json",
              cookie: str | None = None) -> None:
        data = body if isinstance(body, bytes) else json.dumps(body).encode()
        self.send_response(status)
        self.send_header("Content-Type", content_type)
        self.send_header("Content-Length", str(len(data)))
        self.send_header("Cache-Control", "no-store")
        if cookie:
            self.send_header("Set-Cookie", cookie)
        self.end_headers()
        self.wfile.write(data)


class Server(ThreadingHTTPServer):
    allow_reuse_address = os.name != "nt"  # on Windows it would let two copies share the port


def make_server(qb: QBench | None, port: int, locked: bytes | None = None) -> Server:
    """Give it a QBench client, or locked credentials that a password turns into one."""
    server = Server(("127.0.0.1", port), Handler)
    server.qbench, server.locked = qb, locked
    server.session, server.login_lock = secrets.token_urlsafe(32), threading.Lock()
    return server


def main(argv=None) -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--env", help="credentials file (KEY=VALUE); default: environment variables")
    ap.add_argument("--port", type=int, default=8765)
    args = ap.parse_args(argv)
    url, portable = f"http://localhost:{args.port}", (HERE / LOCKED_FILE).exists() and not args.env
    qb = None if portable else from_env(args.env)
    try:
        server = make_server(qb, args.port, (HERE / LOCKED_FILE).read_bytes() if portable else None)
    except OSError:
        print(f"Port {args.port} is in use. The app may already be running: try {url}")
        if portable:
            input("Press Enter to close.")
        return 1
    if portable:
        print(f"QBench test creator is running at {url}\nClose this window to stop it.", flush=True)
        webbrowser.open(url)
    else:
        print(f"QBench: {urllib.parse.urlsplit(qb.base).netloc}\nOpen {url}  (Ctrl+C to stop)", flush=True)
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        pass
    return 0


if __name__ == "__main__":
    sys.exit(main())
