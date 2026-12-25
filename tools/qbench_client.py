"""Minimal QBench API client shared by coc_build.py and coc_push.py. Standard library only.

One access token, from the v1 OAuth endpoint, works for API v1 and v2. Credentials come from
QBENCH_BASE_URL, QBENCH_CLIENT_ID and QBENCH_CLIENT_SECRET, set in the environment or in a
KEY=VALUE file passed with --env (see from_env()).
"""
from __future__ import annotations

import base64
import hashlib
import hmac
import json
import os
import time
import urllib.error
import urllib.parse
import urllib.request


class QBenchError(RuntimeError):
    """An API call failed. `status` is the HTTP status, or None if the server was never reached
    (no network, timeout): then the call may or may not have been applied."""

    def __init__(self, message: str, status: int | None = None):
        super().__init__(message)
        self.status = status


class QBench:
    def __init__(self, base_url: str, client_id: str, client_secret: str, timeout: float = 120):
        self.base = base_url.rstrip("/")
        self.client_id = client_id
        self.client_secret = client_secret
        self.timeout = timeout
        self._token = None
        self._expires = 0.0

    # ---- auth: a JWT signed with the client secret (HS256) is exchanged for a bearer token

    def _assertion(self) -> str:
        def b64(data: bytes) -> str:
            return base64.urlsafe_b64encode(data).rstrip(b"=").decode()

        now = int(time.time())
        header = b64(json.dumps({"alg": "HS256", "typ": "JWT"}, separators=(",", ":")).encode())
        claims = b64(json.dumps({"sub": self.client_id, "iat": now, "exp": now + 3600},
                                separators=(",", ":")).encode())
        sig = hmac.new(self.client_secret.encode(), f"{header}.{claims}".encode(), hashlib.sha256).digest()
        return f"{header}.{claims}.{b64(sig)}"

    def token(self) -> str:
        if self._token and time.time() < self._expires - 60:
            return self._token
        body = urllib.parse.urlencode({
            "grant_type": "urn:ietf:params:oauth:grant-type:jwt-bearer",
            "assertion": self._assertion(),
        }).encode()
        req = urllib.request.Request(self.base + "/qbench/oauth2/v1/token", data=body, method="POST",
                                     headers={"Content-Type": "application/x-www-form-urlencoded"})
        data = self._send(req)
        if not data.get("access_token"):
            raise QBenchError("QBench token response had no access_token")
        self._token = data["access_token"]
        self._expires = time.time() + float(data.get("expires_in", 3600))
        return self._token

    # ---- transport

    def _send(self, req: urllib.request.Request) -> dict:
        path = urllib.parse.urlsplit(req.full_url).path
        try:
            with urllib.request.urlopen(req, timeout=self.timeout) as resp:
                raw = resp.read()
        except urllib.error.HTTPError as exc:
            detail = exc.read().decode("utf-8", errors="replace")[:500]
            raise QBenchError(f"{req.get_method()} {path} -> {exc.code}: {detail}", exc.code) from None
        except (urllib.error.URLError, TimeoutError, OSError) as exc:
            raise QBenchError(f"{req.get_method()} {path}: no response ({exc})") from None
        return json.loads(raw) if raw else {}

    def request(self, method: str, path: str, body=None, query: dict | None = None) -> dict:
        url = self.base + path + ("?" + urllib.parse.urlencode(query, doseq=True) if query else "")
        headers = {"Authorization": f"Bearer {self.token()}", "Accept": "application/json"}
        data = None
        if body is not None:
            data = json.dumps(body).encode()
            headers["Content-Type"] = "application/json"
        return self._send(urllib.request.Request(url, data=data, headers=headers, method=method))

    # ---- reads

    def get_order(self, order_id) -> dict:
        """v1: the order with all its samples and their tests, in one call."""
        return self.request("GET", f"/qbench/api/v1/order/{order_id}")

    def get_customer(self, customer_id) -> dict:
        return self.request("GET", f"/qbench/api/v2/customers/{customer_id}").get("data") or {}

    def get_contacts(self, customer_id) -> list[dict]:
        out, page = [], 1
        while True:
            data = self.request("GET", f"/qbench/api/v2/customers/{customer_id}/contacts",
                                query={"page_num": page, "page_size": 50})
            out.extend(data.get("data") or [])
            if page >= int(data.get("total_pages") or 1):
                return out
            page += 1

    def get_order_attachments(self, order_id) -> dict:
        """v1: what is attached to the order. QBench's answer as it is."""
        return self.request("GET", "/qbench/api/v1/attachment", query={"attachment_type": "ORDER", "object_id": order_id})

    # ---- writes (v1)

    def update_order(self, order_id, fields: dict) -> dict:
        return self.request("POST", f"/qbench/api/v1/order/{order_id}", body=fields)

    def create_sample(self, fields: dict) -> int:
        """Returns the new sample id. v1 needs order_id, sample_type and description."""
        return int(self.request("POST", "/qbench/api/v1/sample", body=fields)["id"])

    def update_sample(self, sample_id, fields: dict) -> dict:
        return self.request("POST", f"/qbench/api/v1/sample/{sample_id}", body=fields)

    def create_test(self, sample_id, assay_id) -> int:
        """Returns the new test id."""
        body = {"sample_id": int(sample_id), "assay_id": int(assay_id)}
        return int(self.request("POST", "/qbench/api/v1/test", body=body)["id"])

    def create_order_attachment(self, order_id, file_name: str, notes: str | None = None) -> dict:
        """Announces a file for the order. QBench's answer has a link, good for an hour, to PUT the file to
        (without a Content-Type). The attachment doesn't show in QBench until that is done."""
        body = {"attachment_type": "ORDER", "object_id": int(order_id), "file_name": file_name}
        return self.request("POST", "/qbench/api/v1/attachment", body={**body, "notes": notes} if notes else body)


def read_env_file(path: str) -> dict:
    """KEY=VALUE lines; blank lines and # comments ignored, surrounding quotes removed."""
    values = {}
    with open(path, encoding="utf-8-sig") as f:
        for line in f:
            line = line.strip()
            if not line or line.startswith("#") or "=" not in line:
                continue
            key, value = line.split("=", 1)
            values[key.strip()] = value.strip().strip('"').strip("'")
    return values


def from_env(env_file: str | None = None) -> QBench:
    """Credentials from env_file (e.g. private/sandbox.env, git-ignored) when given, else from
    environment variables. The secret is never printed."""
    names = ("QBENCH_BASE_URL", "QBENCH_CLIENT_ID", "QBENCH_CLIENT_SECRET")
    source = read_env_file(env_file) if env_file else os.environ
    missing = [n for n in names if not source.get(n) or source.get(n, "").startswith("<")]
    if missing:
        where = env_file or "the environment"
        raise SystemExit(f"Missing in {where}: " + ", ".join(missing))
    return QBench(*(source[n] for n in names))
