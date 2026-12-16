"""Checks for the app's server, against the fake QBench. Run: python test_app.py"""
import json
import threading
import unittest
import urllib.error
import urllib.request

import app
import build
import vault
from fake_qbench import FakeQBench


class AppTest(unittest.TestCase):
    def setUp(self):
        app.RATE_LIMIT_WAITS = (0, 0, 0)
        self.fake = FakeQBench()
        self.server = app.make_server(self.fake.client(), 0)
        threading.Thread(target=self.server.serve_forever, daemon=True).start()
        app.Handler.log_message = lambda *a: None

    def tearDown(self):
        for s in (self.server, self.fake):
            s.shutdown()
            s.server_close()

    def api(self, path, body=None, headers=None):
        req = urllib.request.Request(
            f"http://127.0.0.1:{self.server.server_address[1]}{path}",
            data=None if body is None else json.dumps(body).encode(),
            headers={"X-Test-Creator": "1"} if headers is None else headers)
        try:
            with urllib.request.urlopen(req) as r:
                return r.status, json.loads(r.read())
        except urllib.error.HTTPError as e:
            with e:
                return e.code, json.loads(e.read())

    def test_order(self):
        status, order = self.api("/api/orders/100")
        self.assertEqual((status, order["number"], len(order["samples"])), (200, "FAKE100", 2))
        self.assertEqual(order["samples"][0]["tests"],
                         [{"id": 5001, "assay_id": 1, "assay": "Cannabinoids", "state": "NOT STARTED"}])

    def test_missing_order(self):
        status, res = self.api("/api/orders/999")
        self.assertEqual(status, 404)
        self.assertIn("999", res["error"])

    def test_assays_reads_every_page_and_skips_inactive(self):
        _, res = self.api("/api/assays")
        self.assertEqual([a["id"] for a in res["assays"]], [1, 9, 7])

    def create(self, **changes):
        return self.api("/api/tests", {"sample_id": 202, "assay_id": 7, "quantity": 3} | changes)

    def test_create_makes_all_tests_in_one_call(self):
        status, res = self.create()
        self.assertEqual((status, [t["id"] for t in res["tests"]]), (200, [5002, 5003, 5004]))
        self.assertEqual(self.fake.create_calls, 1)
        _, order = self.api("/api/orders/100")
        self.assertEqual([t["id"] for t in order["samples"][1]["tests"]], [5002, 5003, 5004])

    def test_rate_limit_is_retried_without_duplicates(self):
        self.fake.failures = [429, 429]
        self.assertEqual(self.create()[0], 200)
        self.assertEqual(len(self.fake.samples[1]["tests"]), 3)

    def test_refusal_is_certain(self):
        status, res = self.create(assay_id=999)
        self.assertEqual((status, res["uncertain"]), (502, False))

    def test_server_error_is_uncertain_and_not_retried(self):
        self.fake.failures = ["lost"]
        status, res = self.create()
        self.assertEqual((status, res["uncertain"]), (502, True))
        self.assertEqual(len(self.fake.samples[1]["tests"]), 3)

    def test_bad_input(self):
        self.assertEqual(self.api("/api/tests", [])[0], 400)
        for bad in ({"sample_id": "202"}, {"assay_id": True}, {"quantity": 0}, {"quantity": 101}, {"quantity": None}):
            self.assertEqual(self.create(**bad)[0], 400, bad)
        self.assertEqual(self.fake.create_calls, 0)

    def test_other_sites_are_refused(self):
        body = {"sample_id": 202, "assay_id": 7, "quantity": 1}
        self.assertEqual(self.api("/api/tests", body, headers={})[0], 403)
        self.assertEqual(self.api("/api/tests", body, headers={"X-Test-Creator": "1", "Host": "evil.test"})[0], 403)
        self.assertEqual(self.fake.samples[1]["tests"], [])


class PasswordTest(AppTest):
    """The same checks signed in to the portable app, plus the password's own."""
    PASSWORD = "correct horse battery"

    def setUp(self):
        super().setUp()
        self.server.shutdown()
        self.server.server_close()
        self.values = {"base_url": self.fake.client().base, "client_id": "id-123", "client_secret": "s3cret"}
        self.blob = vault.lock(self.values, self.PASSWORD)
        self.server = app.make_server(None, 0, self.blob)
        threading.Thread(target=self.server.serve_forever, daemon=True).start()
        self.cookie = {}
        self.assertEqual(self.login(self.PASSWORD)[0], 200)
        self.cookie = {"Cookie": f"other=1; session={self.server.session}"}

    def api(self, path, body=None, headers=None):
        return super().api(path, body, ({"X-Test-Creator": "1"} if headers is None else headers) | self.cookie)

    def login(self, password):
        return self.api("/api/login", {"password": password})

    def test_needs_the_session_cookie(self):
        for cookie in ({}, {"Cookie": "session=guess"}, {"Cookie": "session=\u00e9"}):
            self.cookie = cookie
            self.assertEqual(self.api("/api/orders/100")[0], 401)
            self.assertEqual(self.create()[0], 401)
        self.assertEqual(self.fake.create_calls, 0)

    def test_wrong_password(self):
        for bad in ("", "correct horse batterY", None, 5):
            self.assertEqual(self.login(bad)[0], 403)

    def test_credentials_are_encrypted(self):
        self.assertEqual(vault.unlock(self.blob, self.PASSWORD), self.values)
        self.assertNotIn(b"s3cret", self.blob)
        self.assertNotEqual(self.blob, vault.lock(self.values, self.PASSWORD))
        for i in (0, 20, len(self.blob) - 1):
            changed = bytearray(self.blob)
            changed[i] ^= 1
            with self.assertRaises(ValueError):
                vault.unlock(bytes(changed), self.PASSWORD)
        with self.assertRaises(ValueError):
            vault.lock(self.values, "7 chars")
        self.assertEqual(vault.unlock(vault.lock(self.values, "8 chars!"), "8 chars!"), self.values)


class BuildTest(unittest.TestCase):
    def test_only_sandboxes(self):
        original = app.from_env
        self.addCleanup(setattr, app, "from_env", original)
        for url, allowed in (("https://ga-pa-sandbox.qbench.net", True), ("https://ga-pa.qbench.net", False),
                             ("https://ga-pa.qbench.net/sandbox", False)):
            app.from_env = lambda _, url=url: app.QBench(url, "a", "b")
            if allowed:
                self.assertEqual(build.sandbox_credentials("x")["base_url"], url)
            else:
                self.assertRaises(SystemExit, build.sandbox_credentials, "x")


if __name__ == "__main__":
    unittest.main()
