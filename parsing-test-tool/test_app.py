"""Checks for the app's server, against the fake QBench. Run: python test_app.py"""
import json
import threading
import unittest
import urllib.error
import urllib.request

import app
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

    def test_create(self):
        ids = [self.api("/api/tests", {"sample_id": 202, "assay_id": 7})[1]["test_id"] for _ in range(3)]
        self.assertEqual(ids, [5002, 5003, 5004])
        _, order = self.api("/api/orders/100")
        self.assertEqual([t["id"] for t in order["samples"][1]["tests"]], ids)

    def test_rate_limit_is_retried_without_duplicates(self):
        self.fake.failures = [429, 429]
        self.assertEqual(self.api("/api/tests", {"sample_id": 202, "assay_id": 7}), (200, {"test_id": 5002}))
        self.assertEqual(len(self.fake.samples[1]["tests"]), 1)

    def test_refusal_is_certain(self):
        status, res = self.api("/api/tests", {"sample_id": 202, "assay_id": 999})
        self.assertEqual((status, res["uncertain"]), (502, False))

    def test_server_error_is_uncertain_and_not_retried(self):
        self.fake.failures = ["lost"]
        status, res = self.api("/api/tests", {"sample_id": 202, "assay_id": 7})
        self.assertEqual((status, res["uncertain"]), (502, True))
        self.assertEqual(len(self.fake.samples[1]["tests"]), 1)

    def test_bad_input(self):
        for body in ([], {}, {"sample_id": "202", "assay_id": 7}, {"sample_id": 202, "assay_id": True}):
            self.assertEqual(self.api("/api/tests", body)[0], 400, body)

    def test_other_sites_are_refused(self):
        body = {"sample_id": 202, "assay_id": 7}
        self.assertEqual(self.api("/api/tests", body, headers={})[0], 403)
        self.assertEqual(self.api("/api/tests", body, headers={"X-Test-Creator": "1", "Host": "evil.test"})[0], 403)
        self.assertEqual(self.fake.samples[1]["tests"], [])


if __name__ == "__main__":
    unittest.main()
