"""Encrypts the built-in sandbox credentials with the app's password.

Standard library only. scrypt turns the password and a fresh random salt into a one-time key as
long as the data (XORed with it) plus a separate key for an HMAC, which detects a wrong password
or a changed file. The salt must never be reused with the same password; lock() always makes a
new one. Someone with the file can still try passwords offline, so the password must be long.
"""
import hashlib
import hmac
import json
import os

MIN_PASSWORD = 12
SALT, TAG = 16, 32  # bytes


def _keys(password: str, salt: bytes, size: int) -> tuple[bytes, bytes]:
    key = hashlib.scrypt(password.encode(), salt=salt, n=2**16, r=8, p=1, maxmem=2**27, dklen=size + 32)
    return key[:size], key[size:]


def lock(values: dict, password: str) -> bytes:
    if len(password) < MIN_PASSWORD:
        raise ValueError(f"The password must have at least {MIN_PASSWORD} characters.")
    data, salt = json.dumps(values).encode(), os.urandom(SALT)
    pad, mac_key = _keys(password, salt, len(data))
    hidden = bytes(a ^ b for a, b in zip(data, pad))
    return salt + hmac.digest(mac_key, salt + hidden, "sha256") + hidden


def unlock(blob: bytes, password: str) -> dict:
    """Raises ValueError if the password is wrong or the data was changed."""
    salt, tag, hidden = blob[:SALT], blob[SALT:SALT + TAG], blob[SALT + TAG:]
    pad, mac_key = _keys(password, salt, len(hidden))
    if not hmac.compare_digest(tag, hmac.digest(mac_key, salt + hidden, "sha256")):
        raise ValueError("Wrong password")
    return json.loads(bytes(a ^ b for a, b in zip(hidden, pad)))
