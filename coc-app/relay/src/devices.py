"""Enrolled iPads and one-time enrollment codes, in DynamoDB. Used by the relay and by
tools/coc_device.py.

Only SHA-256 hashes of tokens and codes are stored. A plain hash is enough because both are
random: a token has 256 bits, a code 60 bits, a limited life and a single use.
"""
from __future__ import annotations

import datetime as dt
import hashlib
import os
import secrets
import time

from botocore.exceptions import ClientError

DEVICES_TABLE = os.environ.get("DEVICES_TABLE", "coc-devices")
CODES_TABLE = os.environ.get("CODES_TABLE", "coc-enrollment-codes")
CODE_ALPHABET = "0123456789ABCDEFGHJKMNPQRSTVWXYZ"  # no I, L, O, U: they are misread when typed
CODE_LENGTH = 12
SEEN_EVERY = dt.timedelta(hours=1)  # last_seen_at is refreshed at most this often


def utcnow() -> dt.datetime:
    return dt.datetime.now(dt.timezone.utc)


def stamp(when: dt.datetime) -> str:
    return when.isoformat(timespec="seconds")


def digest(value: str) -> str:
    return hashlib.sha256(value.encode()).hexdigest()


def clean_code(typed: str) -> str:
    """A typed code without dashes and spaces, with look-alike letters put right."""
    code = "".join(ch for ch in typed.upper() if ch.isalnum())
    return code.replace("O", "0").replace("I", "1").replace("L", "1")


class DeviceStore:
    def __init__(self, dynamodb):
        self.client = dynamodb.meta.client
        self.devices = dynamodb.Table(DEVICES_TABLE)
        self.codes = dynamodb.Table(CODES_TABLE)

    # ---- enrollment

    def create_code(self, name: str, locations: list[str], hours: float = 24) -> str:
        """A one-time code for a new device. Refused while the name is in use."""
        name = name.strip()
        if not name or not locations:
            raise ValueError("a device needs a name and at least one location")
        if any(_same(d["device_name"], name) and d["status"] == "active" for d in self.list_devices()):
            raise ValueError(f"{name!r} is already an active device; block it first, or use another name")
        if any(_same(c["device_name"], name) for c in self.list_codes()):
            raise ValueError(f"{name!r} already has an unused enrollment code; block the name to cancel it")
        code = "".join(secrets.choice(CODE_ALPHABET) for _ in range(CODE_LENGTH))
        self.codes.put_item(Item={
            "code_hash": digest(code),
            "device_name": name,
            "locations": sorted(set(locations)),
            "created_at": stamp(utcnow()),
            "expires_at": int(time.time() + hours * 3600),
        })
        return "-".join(code[i:i + 4] for i in range(0, CODE_LENGTH, 4))

    def redeem(self, typed: str) -> tuple[str, dict] | None:
        """Swap a code for a device token: (token, device), or None if the code is no good.
        The code is used up and the device created in one transaction."""
        code_hash = digest(clean_code(typed))
        now = int(time.time())
        item = self.codes.get_item(Key={"code_hash": code_hash}, ConsistentRead=True).get("Item")
        if not item or item["expires_at"] <= now:
            return None
        token = secrets.token_urlsafe(32)
        device = {"token_hash": digest(token), "device_name": item["device_name"], "locations": item["locations"],
                  "status": "active", "enrolled_at": stamp(utcnow()), "last_seen_at": stamp(utcnow())}
        try:
            self.client.transact_write_items(TransactItems=[
                {"Delete": {"TableName": CODES_TABLE, "Key": {"code_hash": code_hash},
                            "ConditionExpression": "expires_at > :now", "ExpressionAttributeValues": {":now": now}}},
                {"Put": {"TableName": DEVICES_TABLE, "Item": device,
                         "ConditionExpression": "attribute_not_exists(token_hash)"}},
            ])
        except ClientError as exc:
            reasons = {r.get("Code") for r in exc.response.get("CancellationReasons") or []}
            # used, canceled or being used by another device at this very moment
            if reasons & {"ConditionalCheckFailed", "TransactionConflict"}:
                return None
            raise
        return token, device

    # ---- every request

    def find(self, token: str) -> dict | None:
        # a consistent read, so a block counts from the very next request
        return self.devices.get_item(Key={"token_hash": digest(token)}, ConsistentRead=True).get("Item")

    def touch(self, device: dict) -> None:
        if utcnow() - dt.datetime.fromisoformat(device["last_seen_at"]) < SEEN_EVERY:
            return
        self.devices.update_item(Key={"token_hash": device["token_hash"]},
                                 UpdateExpression="SET last_seen_at = :now",
                                 ConditionExpression="attribute_exists(token_hash)",
                                 ExpressionAttributeValues={":now": stamp(utcnow())})

    # ---- admin

    def block(self, name: str) -> tuple[int, int]:
        """Block every active device with this name and cancel its unused codes.
        Codes go first: a code redeemed in between then shows up as a device to block."""
        codes = [c for c in self.list_codes(expired=True) if _same(c["device_name"], name)]
        for c in codes:
            self.codes.delete_item(Key={"code_hash": c["code_hash"]})
        devices = [d for d in self.list_devices() if _same(d["device_name"], name) and d["status"] != "blocked"]
        for d in devices:
            self.devices.update_item(Key={"token_hash": d["token_hash"]},
                                     UpdateExpression="SET #s = :blocked, blocked_at = :now",
                                     ExpressionAttributeNames={"#s": "status"},
                                     ExpressionAttributeValues={":blocked": "blocked", ":now": stamp(utcnow())})
        return len(devices), len(codes)

    def list_devices(self) -> list[dict]:
        return sorted(_scan(self.devices), key=lambda d: (d["device_name"].lower(), d["enrolled_at"]))

    def list_codes(self, expired: bool = False) -> list[dict]:
        # DynamoDB removes expired codes itself, but can take days
        now = int(time.time())
        return sorted((c for c in _scan(self.codes) if expired or c["expires_at"] > now),
                      key=lambda c: c["device_name"].lower())


def _same(a: str, b: str) -> bool:
    return a.strip().lower() == b.strip().lower()


def _scan(table) -> list[dict]:
    items, kw = [], {"ConsistentRead": True}
    while True:
        page = table.scan(**kw)
        items += page.get("Items") or []
        if not page.get("LastEvaluatedKey"):
            return items
        kw["ExclusiveStartKey"] = page["LastEvaluatedKey"]
