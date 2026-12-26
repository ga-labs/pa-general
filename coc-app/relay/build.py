#!/usr/bin/env python3
"""Collect the Lambda's files in relay/build/ (the relay plus shared/qbench_client.py).

  python relay/build.py

Run before every deploy. Only the files listed here are uploaded to AWS.
"""
import shutil
from pathlib import Path

HERE = Path(__file__).resolve().parent
FILES = [HERE / "src" / "relay.py", HERE / "src" / "devices.py", HERE.parents[1] / "shared" / "qbench_client.py"]


def build(out: Path = HERE / "build") -> Path:
    out.mkdir(exist_ok=True)
    for f in FILES:
        shutil.copyfile(f, out / f.name)
    extra = {p.name for p in out.iterdir()} - {f.name for f in FILES} - {"__pycache__"}
    if extra:
        raise SystemExit(f"unexpected files in {out}: {', '.join(sorted(extra))}; remove them first")
    return out


if __name__ == "__main__":
    print(f"built {build()}")
