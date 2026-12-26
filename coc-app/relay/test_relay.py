#!/usr/bin/env python3
"""Checks for the relay, coc_device.py and coc_config.py publish. Simulated AWS, no network.

  pip install -r relay/requirements-dev.txt
  python relay/test_relay.py
"""
from __future__ import annotations

import base64
import contextlib
import copy
import io
import json
import os
import sys
import tempfile
import threading
import time
from http.server import BaseHTTPRequestHandler, HTTPServer
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
sys.path[:0] = [str(ROOT / "relay"), str(ROOT / "relay" / "src"), str(ROOT / "tools"),
                str(ROOT.parent / "shared")]
# made-up credentials, so nothing here can reach a real AWS account
os.environ.update(AWS_ACCESS_KEY_ID="test", AWS_SECRET_ACCESS_KEY="test", AWS_SESSION_TOKEN="test",
                  AWS_DEFAULT_REGION="us-east-1", CONFIG_BUCKET="test-configs")
os.environ.pop("AWS_PROFILE", None)

import boto3  # noqa: E402
from moto import mock_aws  # noqa: E402

import coc_build  # noqa: E402
import coc_config  # noqa: E402
import coc_device  # noqa: E402
import coc_push  # noqa: E402
import devices  # noqa: E402
import relay  # noqa: E402
import smoke  # noqa: E402
from qbench_client import QBenchError  # noqa: E402
from test_coc_push import CONFIG, FakeQBench, filled_package, send, server_order  # noqa: E402

FAILURES: list[str] = []
SECRET = {"QBENCH_BASE_URL": "https://example.invalid", "QBENCH_CLIENT_ID": "id", "QBENCH_CLIENT_SECRET": "s3cret-one"}


def check(cond: bool, msg: str) -> None:
    print(("  ok   " if cond else "  FAIL ") + msg)
    if not cond:
        FAILURES.append(msg)


class Backend(FakeQBench):
    """The fake QBench from the push tests, plus sign-in, customers and one-off failures."""

    def __init__(self, order):
        super().__init__(order)
        self.secrets_seen: list[str] = []
        self.good_secret = "s3cret-one"
        self.fail_next: list[QBenchError] = []
        self.attachments: list[dict] = []
        self.upload_base = "https://files.example.invalid"

    def _maybe_fail(self):
        if self.fail_next:
            raise self.fail_next.pop(0)

    def get_order(self, order_id):
        self._maybe_fail()
        if str(order_id) != str(self.order["id"]):
            raise QBenchError(f"GET /qbench/api/v1/order/{order_id} -> 404: not found", 404)
        return super().get_order(order_id)

    def update_sample(self, sid, fields):
        self._maybe_fail()
        return super().update_sample(sid, fields)

    def get_customer(self, _id):
        return {"id": 77, "customer_name": "Example Co."}

    def get_order_attachments(self, order_id):
        return {"data": [{"id": a["id"], "file_name": a["file_name"]} for a in self.attachments
                         if a["object_id"] == str(order_id) and "file" in a]}

    def create_order_attachment(self, order_id, file_name, notes=None):
        self._maybe_fail()
        made = {"id": len(self.attachments) + 1, "object_id": str(order_id), "file_name": file_name, "notes": notes}
        self.attachments.append(made)
        return {"id": made["id"], "url": f"{self.upload_base}/upload/{made['id']}?signature=s3cret-link"}

    def get_contacts(self, _id):
        return [{"id": 5, "first_name": "Pat", "last_name": "Example"}]


BACKEND: list[Backend] = []


def install(backend: Backend) -> None:
    """Put the backend where the relay would make its QBench client."""
    class Client:
        def __init__(self, _base, _id, secret, timeout):
            self.secret = secret
            backend.secrets_seen.append(secret)

        def token(self):
            if self.secret != backend.good_secret:
                raise QBenchError("POST /qbench/oauth2/v1/token -> 400: invalid_grant", 400)

        def __getattr__(self, name):
            return getattr(backend, name)

    BACKEND.append(backend)
    relay.QBench = Client
    relay._qbench.clear()


LOG = io.StringIO()


def call(method: str, path: str, body=None, token: str | None = None, raw: str | None = None, b64: bool = False):
    """(status, answer) for one request, as API Gateway would send it."""
    text = raw if raw is not None else json.dumps(body) if body is not None else None
    event = {"version": "2.0", "rawPath": path, "requestContext": {"http": {"method": method}},
             "headers": {"authorization": f"Bearer {token}"} if token else {}, "isBase64Encoded": b64}
    if text is not None:
        event["body"] = base64.b64encode(text.encode()).decode() if b64 else text
    with contextlib.redirect_stdout(LOG):
        answer = relay.handler(event)
    return answer["statusCode"], json.loads(answer["body"])


class RelayClient:
    """What the iPad app's RelayClient will do: same operations as qbench_client.QBench."""

    def __init__(self, token: str, location: str):
        self.token, self.base = token, f"/v1/{location}"

    def _call(self, method, path, body=None):
        status, answer = call(method, self.base + path, body, self.token)
        if status != 200:
            raise QBenchError(answer["error"]["message"], status)
        return answer

    def get_order(self, i): return self._call("GET", f"/order/{i}")
    def update_order(self, i, f): return self._call("POST", f"/order/{i}", f)
    def update_sample(self, i, f): return self._call("POST", f"/sample/{i}", f)
    def create_sample(self, f): return self._call("POST", "/sample", f)["id"]
    def create_test(self, s, a): return self._call("POST", "/test", {"sample_id": s, "assay_id": a})["id"]


def admin(*argv: str) -> tuple[int, str]:
    out = io.StringIO()
    with contextlib.redirect_stdout(out), contextlib.redirect_stderr(out):
        code = coc_device.main(list(argv), relay.store())
    return code, out.getvalue()


def enroll(name: str, *locations: str) -> str:
    _, out = admin("enroll", "--name", name, *[a for loc in locations for a in ("--location", loc)])
    return call("POST", "/v1/enroll", {"code": out.split(": ")[1].split()[0]})[1]["device_token"]


def make_aws() -> None:
    db = boto3.client("dynamodb")
    for table, key in ((devices.DEVICES_TABLE, "token_hash"), (devices.CODES_TABLE, "code_hash")):
        db.create_table(TableName=table, BillingMode="PAY_PER_REQUEST",
                        AttributeDefinitions=[{"AttributeName": key, "AttributeType": "S"}],
                        KeySchema=[{"AttributeName": key, "KeyType": "HASH"}])
    boto3.client("s3").create_bucket(Bucket="test-configs")
    boto3.client("secretsmanager").create_secret(Name="coc/qbench/ma", SecretString=json.dumps(SECRET))


def test_enrollment() -> None:
    print("enrollment")
    code, out = admin("enroll", "--name", "MA iPad 1", "--location", "ma")
    typed = out.split(": ")[1].split()[0]
    check(code == 0 and len(typed) == 14, "admin gets a code in three groups of four")
    check(admin("enroll", "--name", "ma ipad 1", "--location", "ma")[0] == 1, "same name refused while its code is unused")
    check(admin("enroll", "--name", "X", "--location", "nowhere")[0] == 1, "unknown location refused")
    check(call("POST", "/v1/enroll", {"code": "0000-0000-0000"})[1]["error"]["code"] == "bad_code", "wrong code refused")
    sloppy = typed.lower().replace("-", " ").replace("0", "o").replace("1", "l")
    status, got = call("POST", "/v1/enroll", {"code": sloppy})
    check(status == 200 and got["device_name"] == "MA iPad 1" and got["locations"] == ["ma"],
          "code works typed in lower case, with spaces and look-alike letters")
    check(call("POST", "/v1/enroll", {"code": typed})[0] == 400, "code works only once")
    check(admin("enroll", "--name", "MA iPad 1", "--location", "ma")[0] == 1, "name of an active device refused")

    _, out = admin("enroll", "--name", "Late iPad", "--location", "ma", "--hours", "1")
    real, devices.time.time = devices.time.time, lambda: real() + 3601
    try:
        late = call("POST", "/v1/enroll", {"code": out.split(": ")[1].split()[0]})
    finally:
        devices.time.time = real
    check(late[0] == 400, "expired code refused")
    stored = json.dumps([relay.store().list_devices(), relay.store().list_codes()], default=str)
    check(got["device_token"] not in stored and typed.replace("-", "") not in stored, "no token or code is stored readable")


def test_access() -> None:
    print("access")
    token = enroll("Access iPad", "ma")
    order = "/v1/ma/order/4242"
    check(call("GET", order, token=token)[0] == 200, "enrolled iPad can read an order")
    check(call("GET", order)[0] == 403 and call("GET", order, token="nope")[0] == 403, "no token or a wrong one: 403")
    status, answer = call("GET", "/v1/ny-sandbox/order/4242", token=token)
    check((status, answer["error"]["code"]) == (403, "location_not_allowed"), "another location: 403")
    refused = [("DELETE", order), ("PUT", order), ("GET", "/v1/ma/sample/1"), ("GET", "/v1/ma/order/4242/x"),
               ("GET", "/v1/ma/order/../customers/1"), ("GET", "/v1/ma/order/4242%2F.."), ("GET", "/v1/ma/order/4242\n"),
               ("GET", "/v1/ma/order/٣"), ("POST", "/v1/ma/customers/1"), ("POST", "/v1/ma/config"), ("GET", "/")]
    bad = [r for r in refused if call(*r, body={"a": 1}, token=token)[0] != 404]
    check(not bad, f"anything not on the list: 404 {bad or ''}".strip())
    code, _ = admin("block", "--name", "access ipad")
    status, answer = call("GET", order, token=token)
    check(code == 0 and (status, answer["error"]["code"]) == (403, "device_blocked"), "blocked iPad refused on its next request")
    check(admin("block", "--name", "No such")[0] == 1, "blocking an unknown name is an error, not a silent success")
    _, out = admin("enroll", "--name", "Lost box", "--location", "ma")
    admin("block", "--name", "Lost box")
    check(call("POST", "/v1/enroll", {"code": out.split(": ")[1].split()[0]})[0] == 400, "blocking cancels an unused code")
    check(call("GET", order, token=enroll("Access iPad", "ma"))[0] == 200, "a blocked name can be enrolled again")
    check("blocked  Access iPad" in admin("list")[1] and "active   Access iPad" in admin("list")[1], "list shows both")

    store = relay.store()
    device = next(d for d in store.list_devices() if d["status"] == "active")
    store.devices.update_item(Key={"token_hash": device["token_hash"]}, UpdateExpression="SET last_seen_at = :t",
                              ExpressionAttributeValues={":t": "2020-01-01T00:00:00+00:00"})
    store.touch({**device, "last_seen_at": "2020-01-01T00:00:00+00:00"})
    seen = next(d for d in store.list_devices() if d["token_hash"] == device["token_hash"])["last_seen_at"]
    check(seen > "2025", "last seen is refreshed")


def test_failures() -> None:
    print("QBench failures")
    backend = Backend(server_order())
    install(backend)
    token = enroll("Failure iPad", "ma")

    def answer(*errors, method="GET", path="/v1/ma/order/4242", body=None):
        backend.fail_next = list(errors)
        status, got = call(method, path, body, token)
        backend.fail_next = []
        return status, got.get("error", {}).get("code")

    check(answer(QBenchError("no response")) == (504, "qbench_unreachable"), "no answer from QBench: 504")
    check(answer(QBenchError("x", 500)) == (502, "qbench_error"), "QBench 500: 502")
    check(answer(QBenchError("x", 403)) == (502, "qbench_refused"), "QBench 403: 502, so the app won't say it's blocked")
    check(answer(QBenchError("x", 429))[0] == 429, "QBench 429: 429")
    check(answer(QBenchError("x", 400))[0] == 400, "QBench 400: 400")
    check(answer(QBenchError("x", 401)) == (200, None), "one QBench 401: signs in again and carries on")
    check(answer(QBenchError("x", 401), QBenchError("x", 401)) == (502, "qbench_refused"), "two 401s: 502")
    check(call("GET", "/v1/ma/order/1", token=token)[0] == 404, "order that isn't there: 404")
    check(answer(KeyError("secret detail")) == (500, "relay_error"), "a bug in the relay: 500")

    backend.good_secret = "s3cret-two"
    check(answer() == (502, "qbench_sign_in_failed"), "sign-in refused: 502, even though QBench said 400")
    boto3.client("secretsmanager").put_secret_value(SecretId="coc/qbench/ma", SecretString=json.dumps(
        {**SECRET, "QBENCH_CLIENT_SECRET": "s3cret-two"}))
    check(answer() == (200, None), "a changed secret is picked up without a deploy")
    boto3.client("secretsmanager").put_secret_value(SecretId="coc/qbench/ma", SecretString=json.dumps(SECRET))
    backend.good_secret = "s3cret-one"

    print("bad requests")
    for what, path, kw in (("not JSON", "/v1/ma/order/4242", {"raw": "{"}), ("empty", "/v1/ma/order/4242", {"body": {}}),
                           ("a list", "/v1/ma/sample/9001", {"body": [1]}),
                           ("no order_id", "/v1/ma/sample", {"body": {"sample_type": "x"}}),
                           ("assay_id not a number", "/v1/ma/test", {"body": {"sample_id": 1, "assay_id": "1/../2"}})):
        check(call("POST", path, token=token, **kw)[0] == 400, f"body {what}: 400")
    check(backend.writes == 0, "none of them reached QBench")
    check(call("POST", "/v1/ma/order/4242", {"vehicle_make": "Kia"}, token, b64=True)[0] == 200
          and backend.order["vehicle_make"] == "Kia", "a base64 body is understood")


def test_download() -> None:
    print("download")
    order = server_order()
    order["division"] = {"id": 1}
    order["samples"][1]["tests"][0]["worksheet_data"] = {"big": "x" * 7_000_000}
    install(Backend(order))
    token = enroll("Download iPad", "ma")
    status, got = call("GET", "/v1/ma/order/4242", token=token)
    check(status == 200 and len(json.dumps(got)) < 10_000, "worksheets are dropped, so a big order fits in a Lambda answer")
    customer = call("GET", "/v1/ma/customers/77", token=token)[1]
    contacts = call("GET", "/v1/ma/customers/77/contacts", token=token)[1]["data"]
    check(coc_build.build_document(got, customer, contacts, CONFIG, "x")
          == coc_build.build_document(order, customer, contacts, CONFIG, "x"), "same document as straight from QBench")

    s3 = boto3.client("s3")
    check(call("GET", "/v1/ma/config", token=token)[1]["error"]["code"] == "no_config", "config not published yet: said so")
    publish = ["publish", "--location", "ma", "--bucket", "test-configs"]
    with contextlib.redirect_stdout(io.StringIO()) as out:
        coc_config.main([*publish, "--dry-run"], s3)
        dry = call("GET", "/v1/ma/config", token=token)[0]
        first = coc_config.main(publish, s3)
        coc_config.main(publish, s3)
    check(dry == 404, "publish --dry-run publishes nothing")
    status, config = call("GET", "/v1/ma/config", token=token)
    check(first == 0 and status == 200 and config.pop("config_version", None) and "no changes" in out.getvalue(),
          "published once with a version; publishing the same again does nothing")
    check(config == coc_config.strip_notes(CONFIG) and not coc_config.config_errors(config),
          "the iPad gets the config without the notes, and it is still valid")


def test_send() -> None:
    print("sending through the relay, compared with straight to QBench")
    token = enroll("Send iPad", "ma")
    straight, backend = FakeQBench(server_order()), Backend(server_order())
    send(filled_package(), straight)
    install(backend)
    client, pkg = RelayClient(token, "ma"), filled_package()
    attempt, _ = send(pkg, client)
    check(attempt["result"] == "sent" and backend.log == straight.log, f"same writes in the same order ({backend.writes})")
    writes = backend.writes
    check(send(pkg, client)[0]["result"] == "sent" and backend.writes == writes, "sending again writes nothing")

    problems = []
    for mode in ("down", "lost"):
        for n in range(1, writes + 1):
            backend = Backend(server_order())
            backend.fail = {n: mode}
            install(backend)
            pkg = filled_package()
            first = send(pkg, client)[0]["result"]
            second = send(pkg, client)[0]["result"]
            if (first, second) != ("interrupted", "sent") or backend.order != straight_order(straight, backend):
                problems.append((mode, n, first, second))
    check(not problems, f"QBench lost at any write, before or after it is saved: sending again finishes {problems or ''}".strip())

    backend = Backend(server_order())
    backend.fail = {2: "reject"}
    install(backend)
    a, _ = send(filled_package(), client)
    check(a["result"] == "partial" and backend.count("create_test") > 0, "one rejected value: the rest is still sent")
    backend = Backend(server_order())
    install(backend)
    admin("block", "--name", "Send iPad")
    a, _ = send(filled_package(), client)
    check(a["result"] == "interrupted" and backend.writes == 0, "blocked iPad: Send stops, nothing written")


def straight_order(straight, backend) -> dict:
    """The order as it should end up, with the ids this run happened to give out."""
    want, got = copy.deepcopy(straight.order), backend.order
    for w, g in zip(want["samples"], got["samples"]):
        if w["id"] >= 100000:
            w["id"] = g["id"]
        for wt, gt in zip(w["tests"], g["tests"]):
            wt["id"] = gt["id"]
    return want


class LocalRelay(BaseHTTPRequestHandler):
    """The relay behind a real HTTP server, for smoke.py."""

    def do_PUT(self):  # QBench's file storage
        data = self.rfile.read(int(self.headers["Content-Length"]))
        UPLOADS.append((self.path, self.headers.get("Content-Type"), data))
        BACKEND[-1].attachments[int(self.path.split("/")[-1].split("?")[0]) - 1]["file"] = data
        self.send_response(200)
        self.end_headers()

    def do_GET(self):
        body = self.rfile.read(int(self.headers.get("Content-Length") or 0)).decode()
        with contextlib.redirect_stdout(LOG):
            answer = relay.handler({"rawPath": self.path, "headers": dict(self.headers), "body": body,
                                    "requestContext": {"http": {"method": self.command}}})
        self.send_response(answer["statusCode"])
        self.end_headers()
        self.wfile.write(answer["body"].encode())

    do_POST = do_GET

    def log_message(self, *_):
        pass


def test_attachments() -> None:
    print("attachments")
    _, out = admin("enroll", "--name", "Attach iPad", "--location", "ma")
    token = call("POST", "/v1/enroll", {"code": out.split(": ")[1].split()[0]})[1]["device_token"]
    backend = Backend(server_order())
    install(backend)
    path = "/v1/ma/order/4242/attachments"
    status, answer = call("POST", path, {"file_name": "COC TST4242 2026-12-24 1530.pdf", "object_id": 1, "attachment_type": "SAMPLE"}, token)
    check(status == 200 and answer["url"].startswith("https://"), "a new one: QBench's answer, with its link, is passed on")
    check(backend.attachments[0]["object_id"] == "4242", "it goes on the order in the address, whatever the body says")
    check(call("GET", path, token=token) == (200, {"data": []}), "not listed before the file is there")
    backend.attachments[0]["file"] = b"%PDF"
    check(call("GET", path, token=token)[1]["data"][0]["file_name"].startswith("COC TST4242"), "listed after")
    bad = [{}, {"notes": "x"}, {"file_name": 5}, {"file_name": "coc.exe"}, {"file_name": "../coc.pdf"}, {"file_name": "a/b.pdf"},
           {"file_name": "a\n.pdf"}, {"file_name": ".pdf"}, {"file_name": "x" * 200 + ".pdf"}, {"file_name": "a.pdf", "notes": "x" * 501}]
    check(all(call("POST", path, body, token)[0] == 400 for body in bad) and len(backend.attachments) == 1, "only plain PDF names")
    check(call("DELETE", path, token=token)[0] == 404 and call("POST", "/v1/ma/sample/9/attachments", {"file_name": "a.pdf"}, token)[0] == 404,
          "no deleting, and nothing but orders")
    check(call("GET", "/v1/ny-sandbox/order/4242/attachments", token=token)[0] == 403 and call("GET", path)[0] == 403,
          "same access rules as everything else")
    backend.fail_next = [QBenchError("POST /qbench/api/v1/attachment -> 403: no", 403)]
    check(call("POST", path, {"file_name": "a.pdf"}, token)[0] == 502, "QBench refusing the relay is a 502, not the iPad's fault")


def test_client_calls() -> None:
    print("qbench_client.py attachment calls")
    from qbench_client import QBench
    sent = []

    class Recorder(QBench):
        def request(self, method, path, body=None, query=None):
            sent.append((method, path, body, query))
            return {}

    client = Recorder("https://example.invalid", "id", "secret")
    client.get_order_attachments("35")
    client.create_order_attachment("35", "a.pdf")
    client.create_order_attachment("35", "a.pdf", "Signed")
    body = {"attachment_type": "ORDER", "object_id": 35, "file_name": "a.pdf"}
    check(sent == [("GET", "/qbench/api/v1/attachment", None, {"attachment_type": "ORDER", "object_id": "35"}),
                   ("POST", "/qbench/api/v1/attachment", body, None),
                   ("POST", "/qbench/api/v1/attachment", {**body, "notes": "Signed"}, None)], "as QBench documents them")


UPLOADS: list[tuple[str, str | None, bytes]] = []


def test_smoke() -> None:
    print("smoke.py, over HTTP")
    ny = json.loads((ROOT / "config" / "ny-sandbox.json").read_text(encoding="utf-8"))
    boto3.client("secretsmanager").create_secret(Name="coc/qbench/ny-sandbox", SecretString=json.dumps(SECRET))
    backend = Backend({"id": 35, "customer_account_id": 1, "samples": [
        {"id": 203, "sample_name": "T", "s_matrix": "Flower", "package_id": "P1", "tests": []}]})
    install(backend)
    _, out = admin("enroll", "--name", "Test client", "--location", "ny-sandbox")
    server = HTTPServer(("127.0.0.1", 0), LocalRelay)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    try:
        with tempfile.TemporaryDirectory() as tmp:
            def run(*argv: str) -> tuple[int, str]:
                text = io.StringIO()
                with contextlib.redirect_stdout(text), contextlib.redirect_stderr(text):
                    return smoke.main(list(argv), Path(tmp) / "token.json"), text.getvalue()

            with contextlib.redirect_stdout(io.StringIO()):
                coc_config.publish(ny, "test-configs", boto3.client("s3"))
            url = f"http://127.0.0.1:{server.server_port}"
            check(run("enroll", "--url", url, "--code", out.split(": ")[1].split()[0])[0] == 0, "enrolls")
            check(run("read", "--order", "35")[0] == 0 and backend.writes == 0, "read works and writes nothing")
            code, text = run("send", "--order", "35", "--sample", "203", "--new-sample")
            check(code == 0 and "FAIL" not in text and backend.writes == 3, f"send passes with 3 writes ({backend.writes})")
            check(run("send", "--order", "35", "--sample", "203")[0] == 0, "send can be run again")
            backend.upload_base = url
            code, text = run("attach", "--order", "35")
            check(code == 0 and "FAIL" not in text, "attach puts a file on the order")
            check(UPLOADS[0][1] is None and UPLOADS[0][2].startswith(b"%PDF"), "a PDF, sent without a Content-Type")
            check("s3cret-link" not in text and '"url": "str"' in text, "shows the names in QBench's answer, not the link")
            admin("block", "--name", "Test client")
            code, text = run("read", "--order", "35")
            check(code == 1 and "403 device_blocked" in text, "after a block: 403")
    finally:
        server.shutdown()
        server.server_close()


def test_log(tokens_in: str) -> None:
    print("log")
    lines = [json.loads(line) for line in LOG.getvalue().splitlines()]
    check(all("status" in entry for entry in lines), f"one line per request ({len(lines)})")
    leaks = [w for w in ("s3cret", "secret detail", "Example Co.", "Sam Driver", "1A4000", "Bearer") if w in tokens_in]
    check(not leaks, f"no secrets, tokens or customer data {leaks or ''}".strip())
    check(any(e.get("device") == "Send iPad" and e.get("call") == "create_test" and e.get("sample_id") for e in lines),
          "says which iPad did what, to which sample")


def main() -> int:
    started = time.monotonic()
    with mock_aws():
        make_aws()
        install(Backend(server_order()))
        for test in (test_enrollment, test_access, test_failures, test_download, test_send, test_attachments, test_client_calls, test_smoke):
            test()
        test_log(LOG.getvalue())
    print(f"\n{len(FAILURES)} FAILED" if FAILURES else "\nALL CHECKS PASSED", f"({time.monotonic() - started:.0f} s)")
    return 1 if FAILURES else 0


if __name__ == "__main__":
    sys.exit(main())
