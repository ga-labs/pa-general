#!/usr/bin/env python3
"""Send a completed offline COC package back to its QBench order. Safe to re-send.

Sending is manual: the app calls this only when the user taps Send, never automatically when
the connection returns, and it doesn't retry a failed send on its own.

The package is the one file the app keeps on the iPad (coc_build.py --package makes a new one):

  document  what was downloaded from QBench (CocDocument). Never changed after download.
  state     what was done on the iPad: edited fields, chosen contact, ticked assay columns,
            new samples, signatures. A field missing from state.fields means "not edited".
  sync      what has been sent so far: ids of created samples and tests, plus one entry per
            attempt. Written back into the package file after every successful call.

What a push does, in order (API v1):
  1. re-reads the order (one GET) to see what QBench has now;
  2. order fields: sends the edited ones, and the chosen contact's details (POST /order/{id});
  3. existing samples: sends edited fields (POST /sample/{id});
  4. new samples: creates them (POST /sample), matched by the config's new_sample_key (MA: METRC
     sample id) so a re-send never creates a sample twice;
  5. tests: for every ticked column, creates the column's create_assay_ids that the sample
     doesn't already have (POST /test).

Re-sending is the recovery for every failure: a step that already happened is found on the
fresh order and skipped, including calls whose response was lost. A value that someone changed
in QBench after the download is not overwritten: it is reported as a conflict. Nothing is ever
deleted (unticking a column that already had tests is reported, not undone).

Usage
  python tools/coc_push.py --config config/ma.json PACKAGE.json            # send
  python tools/coc_push.py --config config/ma.json PACKAGE.json --dry-run  # show what would be sent

Exit code: 0 sent (or dry run), 2 sent with conflicts / partly sent / interrupted, 1 refused.
"""
from __future__ import annotations

import argparse
import datetime as dt
import json
import os
import sys
import tempfile
import uuid

import coc_build
import qbench_client
from qbench_client import QBenchError

PACKAGE_VERSION = "1.0"
text = coc_build.text


def now() -> str:
    return dt.datetime.now(dt.timezone.utc).isoformat(timespec="seconds")


# --------------------------------------------------------------------------- package file


def new_package(document: dict) -> dict:
    """A fresh package for a downloaded document: nothing edited, nothing sent."""
    return {
        "schema_version": PACKAGE_VERSION,
        "kind": "coc-package",
        "package_id": str(uuid.uuid4()),
        "created_at": now(),
        "document": document,
        "state": {
            "status": "draft",
            "contact_id": None,
            "fields": {},
            "samples": {},
            "new_samples": [],
            "signatures": {},
            "audit": [],
            "finalized_at": None,
            "document_hash": None,
        },
        "sync": {
            "status": "not_sent",
            "new_sample_ids": {},
            "created_tests": {},
            "attempts": [],
        },
    }


def load_package(path: str) -> dict:
    with open(path, encoding="utf-8") as fh:
        pkg = json.load(fh)
    if pkg.get("kind") != "coc-package":
        raise ValueError(f"{path} is not a COC package")
    return pkg


def save_package(pkg: dict, path: str) -> None:
    """Write atomically: a crash mid-write leaves the previous copy, never half a file."""
    folder = os.path.dirname(os.path.abspath(path))
    fd, tmp = tempfile.mkstemp(prefix=".coc-", suffix=".tmp", dir=folder)
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as fh:
            json.dump(pkg, fh, indent=2, ensure_ascii=False)
            fh.flush()
            os.fsync(fh.fileno())
        os.replace(tmp, path)
    except BaseException:
        if os.path.exists(tmp):
            os.unlink(tmp)
        raise


# --------------------------------------------------------------------------- conversions


def to_api(value, kind: str):
    """A form value (text) as the API expects it."""
    if kind == "bool":
        return str(value).strip().lower() in ("yes", "true", "1", "y", "x") if value not in (None, False) else False
    if kind == "list":
        if isinstance(value, list):
            return [str(v).strip() for v in value if str(v).strip()]
        return [p.strip() for p in str(value or "").split(",") if p.strip()]
    if value is None or str(value).strip() == "":
        return None
    if kind == "integer":
        return int(str(value).strip())
    return str(value).strip()


def field_spec(spec) -> tuple[str, str]:
    """A writeback entry, either "v1_field" or {"field": ..., "type": ...}, as (field, type)."""
    if isinstance(spec, str):
        return spec, "text"
    return spec["field"], spec.get("type", "text")


def check_number(value) -> bool:
    if value in (None, ""):
        return True
    try:
        float(str(value).strip())
        return True
    except ValueError:
        return False


# --------------------------------------------------------------------------- planning


class Push:
    def __init__(self, pkg: dict, config: dict, client, save, dry_run: bool = False, log=print):
        self.pkg, self.config, self.client, self.save, self.dry_run, self.log = pkg, config, client, save, dry_run, log
        self.doc, self.state, self.sync = pkg["document"], pkg["state"], pkg["sync"]
        self.columns = {c["key"]: c for c in config["assay_columns"]}
        self.wb = config["writeback"]
        # v1 order field -> CocDocument order field (to find what was downloaded)
        self.doc_order_key = {v1: doc for doc, v1 in config["fields"]["order"].items()}
        # new samples are recognized on re-send by this sample field (MA: METRC sample id)
        self.key = self.wb.get("new_sample_key", "metrc_sample_id")
        self.key_v1 = config["fields"]["sample"].get(self.key, self.key)
        self.order_id = self.doc["order"]["id"]
        self.conflicts: list[str] = []
        self.errors: list[str] = []
        self.notes: list[str] = []
        self.done = {"order_fields": 0, "samples_updated": 0, "samples_created": 0, "tests_created": 0}
        self.planned: list[str] = []

    # ---- validation before any call

    def validate(self) -> list[str]:
        problems = []
        for key in self._all_ticked_columns():
            col = self.columns.get(key)
            if not col:
                problems.append(f"column {key!r} is ticked but not in the config")
            elif not col.get("create_assay_ids"):
                problems.append(f"column {key!r} is ticked but has no create_assay_ids in the config")
        sample_wb = self.wb["sample"]
        for label, fields in self._all_sample_field_sets():
            for name, value in fields.items():
                spec = sample_wb.get(name)
                if not spec:
                    problems.append(f"{label}: field {name!r} can't be sent (not in writeback.sample)")
                elif spec["type"] == "number" and not check_number(value):
                    problems.append(f"{label}: {name} must be a number, got {value!r}")
        seen = {}
        for ns in self.state.get("new_samples") or []:
            label = f"new sample {ns.get('local_id')}"
            fields = ns.get("fields") or {}
            tag = text(fields.get(self.key))
            if not ns.get("local_id"):
                problems.append("a new sample has no local_id")
            if not tag:
                problems.append(f"{label}: {self.key} is required (it is how re-sends find the sample)")
            elif tag in seen:
                problems.append(f"{label}: {self.key} {tag} is also used by new sample {seen[tag]}")
            else:
                seen[tag] = ns.get("local_id")
            for req in ("sample_type", "description"):
                if not self._new_sample_template(req, fields):
                    problems.append(f"{label}: {req} is required by QBench and came out empty "
                                    f"(config writeback.new_sample.{req} = {self.wb['new_sample'].get(req)!r})")
        if self.state.get("contact_id") not in (None, "") and not self.chosen_contact():
            problems.append(f"contact {self.state['contact_id']} is not one of this customer's contacts")
        for field in self.state.get("fields") or {}:
            if field not in self.wb["order"]:
                self.notes.append(f"form field {field!r} has no QBench field; it stays in the package only")
        return problems

    def _all_ticked_columns(self):
        for entry in (self.state.get("samples") or {}).values():
            yield from entry.get("requested_columns") or []
        for ns in self.state.get("new_samples") or []:
            yield from ns.get("requested_columns") or []

    def _all_sample_field_sets(self):
        for sid, entry in (self.state.get("samples") or {}).items():
            yield f"sample {sid}", entry.get("fields") or {}
        for ns in self.state.get("new_samples") or []:
            yield f"new sample {ns.get('local_id')}", ns.get("fields") or {}

    def _new_sample_template(self, key: str, fields: dict) -> str | None:
        template = self.wb["new_sample"].get(key) or ""
        values = {k: text(v) or "" for k, v in fields.items()}
        try:
            return text(template.format_map(_Blank(values)))
        except (ValueError, IndexError):
            return None

    # ---- calls

    def _call(self, description: str, fn, *args):
        self.planned.append(description)
        if self.dry_run:
            self.log(f"  would {description}")
            return None
        result = fn(*args)
        self.log(f"  done  {description}")
        return result

    def run(self) -> None:
        order = self.client.get_order(self.order_id)
        self.server_samples = {str(s["id"]): s for s in order.get("samples") or []}
        self.by_tag = {text(s.get(self.key_v1)): str(s["id"])
                       for s in order.get("samples") or [] if text(s.get(self.key_v1))}
        self.server_tests = {sid: {str(t.get("assay_id")) for t in s.get("tests") or []}
                             for sid, s in self.server_samples.items()}
        self._order_fields(order)
        self._existing_samples()
        new_ids = self._new_samples()
        self._tests(new_ids)

    def _three_way(self, label: str, ours, original, server):
        """None: nothing to send. Otherwise the value to send."""
        ours, original, server = text(ours), text(original), text(server)
        if ours == server:
            return None  # already in QBench (sent before, or nobody changed it)
        if server != original:
            self.conflicts.append(f"{label}: changed in QBench since download "
                                  f"(was {original!r}, now {server!r}); iPad value {ours!r} not sent")
            return None
        return ours

    def chosen_contact(self) -> dict | None:
        cid = self.state.get("contact_id")
        if cid in (None, ""):
            return None
        return next((c for c in self.doc["order"]["customer"].get("contacts") or [] if str(c["id"]) == str(cid)), None)

    def _order_values(self) -> dict:
        """v1 order field -> (value from the iPad, type): edited form fields, then the chosen contact."""
        wanted = {}
        for field, value in (self.state.get("fields") or {}).items():
            if self.wb["order"].get(field):
                v1, kind = field_spec(self.wb["order"][field])
                wanted[v1] = (value, kind)
        contact = self.chosen_contact()
        if contact:
            for attr, spec in (self.wb.get("contact") or {}).items():
                v1, kind = field_spec(spec)
                wanted[v1] = (contact.get(attr), kind)
        return wanted

    def _order_fields(self, order: dict):
        payload = {}
        for v1, (value, kind) in self._order_values().items():
            original = self.doc["order"].get(self.doc_order_key.get(v1, v1))
            send = self._three_way(f"order {v1}", value, original, order.get(v1))
            if send is not None or (text(value) is None and text(order.get(v1)) is not None
                                    and text(order.get(v1)) == text(original)):
                payload[v1] = to_api(send, kind)
        if payload:
            result = self._step(f"update order {self.order_id}: {', '.join(sorted(payload))}",
                                self.client.update_order, self.order_id, payload)
            if result is not None or self.dry_run:
                self.done["order_fields"] += len(payload)

    def _sample_payload(self, label: str, fields: dict, original: dict, server: dict | None) -> dict:
        payload = {}
        for name, value in fields.items():
            spec = self.wb["sample"][name]
            server_value = server.get(spec["field"]) if server else None
            if server is None:  # new sample: send everything given
                if text(value) is not None:
                    payload[spec["field"]] = to_api(value, spec["type"])
                continue
            send = self._three_way(f"{label} {spec['field']}", value, original.get(name), server_value)
            cleared = text(value) is None and text(server_value) is not None and text(server_value) == text(original.get(name))
            if send is not None or cleared:
                payload[spec["field"]] = to_api(send, spec["type"])
        return payload

    def _existing_samples(self):
        doc_samples = {s["id"]: s for s in self.doc["samples"]}
        for sid, entry in (self.state.get("samples") or {}).items():
            fields = entry.get("fields") or {}
            server = self.server_samples.get(str(sid))
            if server is None:
                if fields or entry.get("requested_columns"):
                    self.errors.append(f"sample {sid} is no longer on order {self.order_id}; its changes were not sent")
                continue
            if not fields:
                continue
            payload = self._sample_payload(f"sample {sid}", fields, doc_samples.get(str(sid), {}), server)
            if payload:
                self._step(f"update sample {sid}: {', '.join(sorted(payload))}",
                           self.client.update_sample, sid, payload)
                self.done["samples_updated"] += 1

    def _new_samples(self) -> dict[str, str]:
        ids = {}
        for ns in self.state.get("new_samples") or []:
            local, fields = ns["local_id"], ns.get("fields") or {}
            tag = text(fields.get(self.key))
            known = self.sync["new_sample_ids"].get(local)
            if known and str(known) in self.server_samples:
                ids[local] = str(known)
                continue
            if tag in self.by_tag:  # created on an earlier attempt (maybe its response was lost)
                ids[local] = self.by_tag[tag]
                if not known:
                    self.notes.append(f"new sample {tag}: already on the order as {ids[local]}, not created again")
                    self.sync["new_sample_ids"][local] = ids[local]
                    self._save()
                continue
            if known:
                self.errors.append(f"new sample {tag}: was created as {known} but is no longer on the order; "
                                   "not re-created (check QBench)")
                continue
            body = {"order_id": int(self.order_id),
                    "sample_type": self._new_sample_template("sample_type", fields),
                    "description": self._new_sample_template("description", fields),
                    **self._sample_payload(f"new sample {tag}", fields, {}, None)}
            new_id = self._step(f"create sample {tag}", self.client.create_sample, body)
            if new_id is not None:
                ids[local] = str(new_id)
                self.sync["new_sample_ids"][local] = str(new_id)
                self.server_tests[str(new_id)] = set()
                self.done["samples_created"] += 1
                self._save()
            elif self.dry_run:
                ids[local] = f"<new {tag}>"
                self.server_tests[ids[local]] = set()
        return ids

    def _tests(self, new_ids: dict[str, str]):
        doc_requested = {s["id"]: set(s.get("requested_columns") or []) for s in self.doc["samples"]}
        targets = [(str(sid), e.get("requested_columns") or []) for sid, e in (self.state.get("samples") or {}).items()
                   if str(sid) in self.server_samples]
        targets += [(new_ids[ns["local_id"]], ns.get("requested_columns") or [])
                    for ns in self.state.get("new_samples") or [] if ns["local_id"] in new_ids]
        for sid, ticked in targets:
            removed = doc_requested.get(sid, set()) - set(ticked)
            for col in sorted(removed):
                self.notes.append(f"sample {sid}: {col} was unticked but already has tests in QBench; not removed")
            for col in ticked:
                for aid in self.columns[col]["create_assay_ids"]:
                    aid = str(aid)
                    if aid in self.server_tests.get(sid, set()):
                        continue
                    test_id = self._step(f"create test assay {aid} ({col}) on sample {sid}",
                                         self.client.create_test, sid, aid)
                    if test_id is not None:
                        self.sync["created_tests"][f"{sid}:{aid}"] = str(test_id)
                        self.server_tests.setdefault(sid, set()).add(aid)
                        self.done["tests_created"] += 1
                        self._save()

    def _step(self, description: str, fn, *args):
        """A write that may fail on its own (bad value: carry on) or because QBench can't be
        reached (stop: the rest would fail too, and a re-send picks up from here)."""
        try:
            return self._call(description, fn, *args)
        except QBenchError as exc:
            if exc.status is None or exc.status >= 500 or exc.status in (401, 403, 429):
                raise
            self.errors.append(f"{description}: {exc}")
            return None

    def _save(self):
        if not self.dry_run:
            self.save(self.pkg)


class _Blank(dict):
    def __missing__(self, key):
        return ""


def push(pkg: dict, config: dict, client, save, dry_run: bool = False, allow_draft: bool = False,
         log=print) -> dict:
    """Run one attempt. Updates pkg['sync'] (and saves) unless dry_run. Returns the attempt record."""
    p = Push(pkg, config, client, save, dry_run, log)
    attempt = {"started_at": now(), "dry_run": dry_run}
    problems = p.validate()
    if pkg["state"].get("status") != "finalized" and not allow_draft:
        problems.insert(0, "the COC is not finalized (signed); finish it first, or use --allow-draft")
    if problems:
        attempt.update(result="refused", problems=problems)
    else:
        try:
            if not dry_run:
                pkg["sync"]["status"] = "sending"
                save(pkg)
            p.run()
            attempt["result"] = "partial" if p.errors else ("sent_with_conflicts" if p.conflicts else "sent")
        except QBenchError as exc:
            attempt["result"] = "interrupted"
            attempt["error"] = str(exc)
    attempt.update(finished_at=now(), done=p.done, conflicts=p.conflicts, errors=p.errors, notes=p.notes)
    if dry_run:
        attempt["planned"] = p.planned
        return attempt
    sync = pkg["sync"]
    sync["attempts"].append(attempt)
    if attempt["result"] in ("sent", "sent_with_conflicts"):
        sync["status"] = attempt["result"]
        sync["last_sent_at"] = attempt["finished_at"]
    elif attempt["result"] in ("partial", "interrupted"):
        anything_applied = sync["new_sample_ids"] or sync["created_tests"] or any(
            any((a.get("done") or {}).values()) for a in sync["attempts"])
        sync["status"] = "partial" if anything_applied else "not_sent"
    # refused: nothing was attempted, so the status stays as it was
    save(pkg)
    return attempt


# --------------------------------------------------------------------------- CLI


def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("package", help="the package file; progress is written back into it")
    ap.add_argument("--config", required=True, help="location config, e.g. config/ma.json")
    ap.add_argument("--env", help="credentials file (KEY=VALUE), e.g. ../private/sandbox.env")
    ap.add_argument("--dry-run", action="store_true", help="read the order and show what would be sent")
    ap.add_argument("--allow-draft", action="store_true", help="send even though the COC isn't finalized")
    args = ap.parse_args(argv)

    with open(args.config, encoding="utf-8") as fh:
        config = json.load(fh)
    pkg = load_package(args.package)
    client = qbench_client.from_env(args.env)
    print(f"order {pkg['document']['order'].get('display_id') or pkg['document']['order']['id']}"
          f" (package {pkg['package_id']}){' - dry run' if args.dry_run else ''}")
    attempt = push(pkg, config, client, lambda p: save_package(p, args.package),
                   dry_run=args.dry_run, allow_draft=args.allow_draft)

    for key in ("problems", "errors", "conflicts", "notes"):
        for line in attempt.get(key) or []:
            print(f"{key[:-1]}: {line}")
    if attempt.get("error"):
        print(f"stopped: {attempt['error']}")
    d = attempt["done"]
    print(f"result: {attempt['result']} - order fields {d['order_fields']}, samples updated {d['samples_updated']}, "
          f"samples created {d['samples_created']}, tests created {d['tests_created']}")
    if attempt["result"] in ("partial", "interrupted"):
        print("re-send the same package to finish; completed steps will be skipped")
    if attempt["result"] == "refused":
        return 1
    if args.dry_run or attempt["result"] == "sent":
        return 0
    return 2


if __name__ == "__main__":
    sys.exit(main())
