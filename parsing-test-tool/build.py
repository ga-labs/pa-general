#!/usr/bin/env python3
"""Builds the portable app: one .exe with the sandbox credentials inside, encrypted with a
password you choose here. Needs PyInstaller (python -m pip install pyinstaller).

  python build.py --env ../private/pa-sandbox.env

Writes dist/qbench-test-creator.exe. Sandbox only: refuses any other QBench address.
"""
from __future__ import annotations

import argparse
import getpass
import os
import subprocess
import sys
import urllib.parse
from pathlib import Path

import app
import vault

HERE = Path(__file__).resolve().parent


def sandbox_credentials(env_file: str) -> dict:
    qb = app.from_env(env_file)
    host = urllib.parse.urlsplit(qb.base).hostname or ""
    if not host.split(".")[0].endswith("sandbox"):
        raise SystemExit(f"{host} isn't a sandbox. Credentials are only built in for sandboxes.")
    return {"base_url": qb.base, "client_id": qb.client_id, "client_secret": qb.client_secret}


def main(argv=None) -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--env", required=True, help="the sandbox's credentials file")
    args = ap.parse_args(argv)
    values = sandbox_credentials(args.env)

    print(f"Building for {values['base_url']}")
    password = getpass.getpass(f"Choose the app's password ({vault.MIN_PASSWORD} characters or more): ")
    if password != getpass.getpass("Type it again: "):
        raise SystemExit("The passwords don't match.")
    try:
        blob = vault.lock(values, password)
    except ValueError as e:
        raise SystemExit(str(e))

    build = HERE / "build"
    build.mkdir(exist_ok=True)
    locked = build / app.LOCKED_FILE
    locked.write_bytes(blob)
    result = subprocess.run([
        sys.executable, "-m", "PyInstaller", "--onefile", "--noconfirm", "--log-level", "WARN",
        "--name", "qbench-test-creator", "--paths", str(HERE.parent / "shared"),
        "--add-data", f"{HERE / 'index.html'}{os.pathsep}.", "--add-data", f"{locked}{os.pathsep}.",
        "--distpath", str(HERE / "dist"), "--workpath", str(build), "--specpath", str(build),
        str(HERE / "app.py")])
    if result.returncode == 0:
        print(f"Built {HERE / 'dist'}. Send the password separately from the app.")
    return result.returncode


if __name__ == "__main__":
    sys.exit(main())
