#!/usr/bin/env python3
"""A stand-in for QBench, so the app can be tried and tested without creating real tests.

  python fake_qbench.py [--port 8766]     runs the app against it; look up order 100
"""
from __future__ import annotations

import argparse
import json
import re
import threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

import app

ASSAYS = [{"id": 1, "title": "Cannabinoids", "active": True},
          {"id": 7, "title": "Terpenes", "active": True},
          {"id": 9, "title": "Microbiological Screen", "active": True},
          {"id": 12, "title": "Retired assay", "active": False}]


class FakeQBench(ThreadingHTTPServer):
    def __init__(self):
        super().__init__(("127.0.0.1", 0), FakeHandler)
        self.next_test_id = 5001
        self.create_calls = 0
        self.failures = []  # for the next POSTs: a status, or "lost" (created, then 500)
        self.samples = [
            {"id": 201, "sample_name": "Blue Dream, 3.5g", "s_matrix": "Flower", "tests": []},
            {"id": 202, "sample_name": "Gummies <10mg>", "s_matrix": "Edible", "tests": []}]
        self.add_test(201, 1)
        threading.Thread(target=self.serve_forever, daemon=True).start()

    def add_test(self, sample_id, assay_id) -> int | None:
        sample = next((s for s in self.samples if s["id"] == sample_id), None)
        assay = next((a for a in ASSAYS if a["id"] == assay_id), None)
        if not sample or not assay:
            return None
        test_id, self.next_test_id = self.next_test_id, self.next_test_id + 1
        sample["tests"].append({"id": test_id, "assay_id": assay_id, "assay": assay, "state": "NOT STARTED"})
        return test_id

    def client(self) -> app.QBench:
        return app.QBench(f"http://127.0.0.1:{self.server_address[1]}", "fake", "fake", timeout=10)


class FakeHandler(BaseHTTPRequestHandler):
    def do_GET(self):
        if self.path.startswith("/qbench/api/v2/assays"):
            page = int(re.search(r"page_num=(\d+)", self.path)[1])
            return self.reply(200, {"data": ASSAYS[(page - 1) * 2:page * 2], "total_pages": 2})
        if self.path == "/qbench/api/v1/order/100":
            return self.reply(200, {"id": 100, "custom_formatted_id": "FAKE100", "state": "IN PROGRESS",
                                    "samples": self.server.samples})
        self.reply(404, {"message": "Not found."})

    def do_POST(self):
        raw = self.rfile.read(int(self.headers.get("Content-Length") or 0))
        if self.path == "/qbench/oauth2/v1/token":
            return self.reply(200, {"access_token": "fake", "expires_in": 3600})
        failure = self.server.failures.pop(0) if self.server.failures else None
        if isinstance(failure, int):
            return self.reply(failure, {"message": "Simulated failure"})
        if self.path != "/qbench/api/v2/tests":
            return self.reply(404, {"message": "Not found."})
        self.server.create_calls += 1
        ids = [self.server.add_test(r["sample_id"], r["assay_id"]) for r in json.loads(raw)]
        if failure == "lost":
            return self.reply(500, {"message": "Simulated failure after saving"})
        if None in ids:
            return self.reply(400, {"message": "Unknown sample or assay"})
        self.reply(201, {"data": [{"id": i, "state": "NOT STARTED"} for i in ids]})

    def reply(self, status, body):
        data = json.dumps(body).encode()
        self.send_response(status)
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def log_message(self, *args):
        pass


if __name__ == "__main__":
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--port", type=int, default=8766)
    args = ap.parse_args()
    server = app.make_server(FakeQBench().client(), args.port)
    print(f"Fake QBench. Open http://localhost:{args.port} and look up order 100", flush=True)
    server.serve_forever()
