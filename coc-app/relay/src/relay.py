"""AWS relay between the COC iPad app and QBench (Lambda behind an API Gateway HTTP API).

The iPad sends its own device token; the QBench secret never leaves AWS. Only these are served:

  POST /v1/enroll                              {"code": ...} -> {"device_token", "device_name", "locations"}
  GET  /v1/{location}/config                   the location config, as published to S3
  GET  /v1/{location}/order/{id}               v1 order, trimmed (see slim_order)
  GET  /v1/{location}/customers/{id}           v2 customer
  GET  /v1/{location}/customers/{id}/contacts  {"data": [every contact]}
  GET  /v1/{location}/order/{id}/attachments   what is attached to the order, as QBench answers
  POST /v1/{location}/order/{id}               order fields
  POST /v1/{location}/order/{id}/attachments   {"file_name", "notes"} -> QBench's answer, with the link to
                                               send the PDF to. The file itself doesn't come through here
  POST /v1/{location}/sample                   new sample -> {"id": ...}
  POST /v1/{location}/sample/{id}              sample fields
  POST /v1/{location}/test                     {"sample_id", "assay_id"} -> {"id": ...}

Everything but enroll needs "Authorization: Bearer <device token>".

Errors are {"error": {"code", "message"}}. The status tells the app whether to go on with a Send,
by the same rule as coc_push.py (no response, 401, 403, 429 and 5xx stop it; other 4xx don't):
  403  this iPad is unknown, blocked, or not allowed that location. Never used for QBench refusing
       the relay's own credentials (that is a 502), so a 403 always means "ask the admin".
  4xx  QBench turned down this one request (its own status and message are passed on).
  502 / 504  QBench failed / couldn't be reached. After a 504 the write may still have happened;
       pressing Send again sorts that out.
"""
from __future__ import annotations

import base64
import json
import os
import re
import time
import traceback

import boto3

from devices import DeviceStore
from qbench_client import QBench, QBenchError

CONFIG_BUCKET = os.environ.get("CONFIG_BUCKET", "")
SECRET_PREFIX = os.environ.get("SECRET_PREFIX", "coc/qbench/")
QBENCH_TIMEOUT = 25  # seconds: API Gateway gives up at 30
CLIENT_MAX_AGE = 600  # re-read the secret this often, so a changed one is picked up

ID = r"(?P<id>[0-9]{1,18})"
ROUTES = [(method, re.compile(rf"/v1/(?P<location>[a-z0-9-]+)/{path}"), name) for method, path, name in [
    ("GET", "config", "get_config"),
    ("GET", f"order/{ID}", "get_order"),
    ("GET", f"customers/{ID}", "get_customer"),
    ("GET", f"customers/{ID}/contacts", "get_contacts"),
    ("GET", f"order/{ID}/attachments", "get_attachments"),
    ("POST", f"order/{ID}", "update_order"),
    ("POST", f"order/{ID}/attachments", "create_attachment"),
    ("POST", "sample", "create_sample"),
    ("POST", f"sample/{ID}", "update_sample"),
    ("POST", "test", "create_test"),
]]


class RelayError(Exception):
    def __init__(self, status: int, code: str, message: str):
        super().__init__(message)
        self.status, self.code = status, code


# --------------------------------------------------------------------------- AWS, kept between requests

_aws: dict = {}
_qbench: dict[str, tuple[float, QBench]] = {}


def store() -> DeviceStore:
    if "store" not in _aws:
        _aws["store"] = DeviceStore(boto3.resource("dynamodb"))
    return _aws["store"]


def client(service: str):
    if service not in _aws:
        _aws[service] = boto3.client(service)
    return _aws[service]


def qbench(location: str) -> QBench:
    made, qb = _qbench.get(location, (0.0, None))
    if qb is None or time.monotonic() - made > CLIENT_MAX_AGE:
        secret = json.loads(client("secretsmanager").get_secret_value(SecretId=SECRET_PREFIX + location)["SecretString"])
        qb = QBench(secret["QBENCH_BASE_URL"], secret["QBENCH_CLIENT_ID"], secret["QBENCH_CLIENT_SECRET"],
                    timeout=QBENCH_TIMEOUT)
        _qbench[location] = (time.monotonic(), qb)
    return qb


# --------------------------------------------------------------------------- QBench calls


def call_qbench(location: str, operation: str, *args):
    """One QBench call, with its failure translated for the app."""
    for attempt in (1, 2):
        qb = qbench(location)
        try:
            qb.token()
        except QBenchError as exc:
            # any failure to sign in is the relay's problem, whatever the status
            _qbench.pop(location, None)
            if exc.status is None:
                raise RelayError(504, "qbench_unreachable", "QBench did not answer") from exc
            if attempt == 1 and exc.status < 500:
                continue  # the secret may have been changed since it was read
            raise RelayError(502, "qbench_sign_in_failed", "The relay could not sign in to QBench") from exc
        try:
            return getattr(qb, operation)(*args)
        except QBenchError as exc:
            if exc.status == 401:
                _qbench.pop(location, None)
                if attempt == 1:
                    continue  # nothing was applied, so trying again is safe, even for a write
            if exc.status is None:
                raise RelayError(504, "qbench_unreachable", "QBench did not answer; the change may or may not "
                                                            "have been saved") from exc
            if exc.status in (401, 403):
                raise RelayError(502, "qbench_refused", "QBench refused the relay's access") from exc
            if exc.status >= 500:
                raise RelayError(502, "qbench_error", f"QBench failed ({exc.status})") from exc
            raise RelayError(exc.status, "qbench_rejected", str(exc)) from exc


def _flat(value) -> bool:
    return not isinstance(value, dict) and not (
        isinstance(value, list) and any(isinstance(v, (dict, list)) for v in value))


def slim_order(order: dict) -> dict:
    """The order without nested data, keeping each test's assay. Orders with finished tests carry all
    their worksheets (9 MB for 48 samples); a Lambda response can't be over 6 MB."""
    out = {k: v for k, v in order.items() if _flat(v)}
    out["samples"] = []
    for sample in order.get("samples") or []:
        slim = {k: v for k, v in sample.items() if _flat(v)}
        slim["tests"] = []
        for test in sample.get("tests") or []:
            assay = test.get("assay") or {}
            slim["tests"].append({"id": test.get("id"), "assay_id": test.get("assay_id", assay.get("id")),
                                  "assay": {k: assay.get(k) for k in ("id", "title", "abbreviation")}})
        out["samples"].append(slim)
    return out


# --------------------------------------------------------------------------- routes


def get_config(location: str, _id, _body):
    s3 = client("s3")
    try:
        return json.loads(s3.get_object(Bucket=CONFIG_BUCKET, Key=f"config/{location}.json")["Body"].read())
    except s3.exceptions.NoSuchKey:
        raise RelayError(404, "no_config", f"No config has been published for {location}") from None


def get_order(location, id_, _body):
    return slim_order(call_qbench(location, "get_order", id_))


def get_customer(location, id_, _body):
    return call_qbench(location, "get_customer", id_)


def get_contacts(location, id_, _body):
    return {"data": call_qbench(location, "get_contacts", id_)}


def update_order(location, id_, body):
    return call_qbench(location, "update_order", id_, _fields(body))


def update_sample(location, id_, body):
    return call_qbench(location, "update_sample", id_, _fields(body))


def create_sample(location, _id, body):
    _whole_number(_fields(body), "order_id")
    return {"id": call_qbench(location, "create_sample", body)}


def create_test(location, _id, body):
    return {"id": call_qbench(location, "create_test", _whole_number(_fields(body), "sample_id"),
                              _whole_number(body, "assay_id"))}


def get_attachments(location, id_, _body):
    return call_qbench(location, "get_order_attachments", id_)


def create_attachment(location, id_, body):
    """Only PDFs, only on orders."""
    name, notes = _fields(body).get("file_name"), body.get("notes")
    if not isinstance(name, str) or not re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9 ._()-]{0,150}\.pdf", name):
        raise RelayError(400, "bad_request", "file_name must be a plain name ending in .pdf")
    if notes is not None and (not isinstance(notes, str) or len(notes) > 500):
        raise RelayError(400, "bad_request", "notes must be text of at most 500 characters")
    return call_qbench(location, "create_order_attachment", id_, name, notes)


HANDLERS = {f.__name__: f for f in (get_config, get_order, get_customer, get_contacts, get_attachments, update_order,
                                    update_sample, create_sample, create_test, create_attachment)}


def _fields(body) -> dict:
    if not isinstance(body, dict) or not body:
        raise RelayError(400, "bad_request", "The request body must be a JSON object with at least one field")
    return body


def _whole_number(body: dict, key: str) -> int:
    value = body.get(key)
    if isinstance(value, bool) or not re.fullmatch(r"[0-9]{1,18}", str(value)):
        raise RelayError(400, "bad_request", f"{key} must be a whole number")
    return int(value)


# --------------------------------------------------------------------------- request handling


def read_body(event: dict):
    raw = event.get("body")
    if not raw:
        return None
    try:
        return json.loads(base64.b64decode(raw) if event.get("isBase64Encoded") else raw)
    except ValueError:
        raise RelayError(400, "bad_request", "The request body is not valid JSON") from None


def enroll(body) -> dict:
    code = body.get("code") if isinstance(body, dict) else None
    if not isinstance(code, str) or not code.strip():
        raise RelayError(400, "bad_request", "Enter the enrollment code")
    redeemed = store().redeem(code)
    if not redeemed:
        raise RelayError(400, "bad_code", "This enrollment code is wrong, already used or expired")
    token, device = redeemed
    return {"device_token": token, "device_name": device["device_name"], "locations": device["locations"]}


def signed_in_device(event: dict) -> dict:
    headers = {k.lower(): v for k, v in (event.get("headers") or {}).items()}
    scheme, _, token = (headers.get("authorization") or "").partition(" ")
    device = store().find(token.strip()) if scheme.lower() == "bearer" and token.strip() else None
    if not device:
        raise RelayError(403, "device_unknown", "This iPad is not enrolled")
    return device


def route(method: str, path: str, event: dict, log: dict) -> dict:
    if (method, path) == ("POST", "/v1/enroll"):
        log["call"] = "enroll"
        result = enroll(read_body(event))
        log["device"] = result["device_name"]
        return result

    device = signed_in_device(event)
    log["device"] = device["device_name"]
    if device["status"] != "active":
        raise RelayError(403, "device_blocked", "This iPad has been blocked")
    for route_method, pattern, name in ROUTES:
        match = pattern.fullmatch(path)
        if match and route_method == method:
            break
    else:
        raise RelayError(404, "not_found", "The relay does not serve this request")
    location, id_ = match["location"], match.groupdict().get("id")
    log.update(call=name, location=location, id=id_)
    if location not in device["locations"]:
        raise RelayError(403, "location_not_allowed", f"This iPad is not allowed to use {location}")
    try:
        store().touch(device)
    except Exception as exc:  # noqa: BLE001 - only bookkeeping: never fail the request over it
        log["touch_failed"] = type(exc).__name__
    body = read_body(event) if method == "POST" else None
    if isinstance(body, dict):  # which order or sample a create belongs to
        log.update({k: str(body[k])[:20] for k in ("order_id", "sample_id", "assay_id") if k in body})
    return HANDLERS[name](location, id_, body)


def handler(event, context=None):
    """Lambda entry point (payload format 2.0). Logs one line per request, never bodies or tokens."""
    started = time.monotonic()
    http = event["requestContext"]["http"]
    log: dict = {"method": http["method"]}
    try:
        status, payload = 200, route(http["method"], event["rawPath"], event, log)
    except RelayError as exc:
        status, payload = exc.status, {"error": {"code": exc.code, "message": str(exc)}}
        log["error"] = exc.code
        if isinstance(exc.__cause__, QBenchError):
            log["qbench_status"] = exc.__cause__.status
    except Exception as exc:  # noqa: BLE001 - always answer; the details are in the log only
        status = 500
        payload = {"error": {"code": "relay_error", "message": "The relay failed; try again"}}
        # where it failed, without the message: that could hold customer data
        log.update(error=type(exc).__name__, trace=[f"{f.name}:{f.lineno}" for f in traceback.extract_tb(exc.__traceback__)])
    log.update(status=status, ms=round((time.monotonic() - started) * 1000))
    print(json.dumps(log))
    return {"statusCode": status, "body": json.dumps(payload),
            "headers": {"Content-Type": "application/json", "Cache-Control": "no-store"}}
