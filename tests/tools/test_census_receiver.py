"""Tests for tools/probes/census_receiver.py (probe P11 helper, issue #13).

Mocked: the receiver runs on 127.0.0.1 inside the test with a temp output
folder; the census payload is a tiny made-up table, not a real mod.
"""

import json
import os
import sys
import threading
import unittest
import urllib.error
import urllib.request
from http.server import ThreadingHTTPServer

from helpers import ROOT, TempDir

sys.path.insert(0, os.path.join(ROOT, "tools", "probes"))
import census_receiver  # noqa: E402


class CensusReceiverTest(unittest.TestCase):
    def setUp(self):
        self.tmp = TempDir()
        self.out = os.path.join(self.tmp.__enter__(), "probes")
        self.server = ThreadingHTTPServer(("127.0.0.1", 0), census_receiver.make_handler(self.out))
        self.port = self.server.server_address[1]
        self.thread = threading.Thread(target=self.server.serve_forever, daemon=True)
        self.thread.start()

    def tearDown(self):
        self.server.shutdown()
        self.server.server_close()
        self.tmp.__exit__(None, None, None)

    def post(self, path, body, content_type="application/json"):
        req = urllib.request.Request("http://127.0.0.1:%d%s" % (self.port, path), data=body,
                                     headers={"Content-Type": content_type}, method="POST")
        try:
            with urllib.request.urlopen(req, timeout=5) as resp:
                return resp.status
        except urllib.error.HTTPError as err:
            return err.code
        except urllib.error.URLError:
            return None  # the server refused before reading the body (connection closed)

    def saved(self):
        return sorted(os.listdir(self.out)) if os.path.isdir(self.out) else []

    def test_saves_a_census_part(self):
        payload = {"probe": "P11", "part": 1, "parts": 1, "objects": [{"guid": "abc123", "name": "Token"}]}
        self.assertEqual(200, self.post("/census", json.dumps(payload).encode()))
        files = self.saved()
        self.assertEqual(1, len(files))
        with open(os.path.join(self.out, files[0]), encoding="utf-8") as fh:
            self.assertEqual("Token", json.load(fh)["objects"][0]["name"])

    def test_rejects_other_paths_and_payloads(self):
        self.assertEqual(404, self.post("/other", b"{}"))
        self.assertEqual(400, self.post("/census", b"not json"))
        self.assertEqual(400, self.post("/census", json.dumps({"probe": "P04"}).encode()))
        self.assertEqual([], self.saved())

    def test_rejects_oversized_bodies(self):
        big = b"x" * (census_receiver.MAX_BYTES + 1)
        status = self.post("/census", big)
        self.assertIn(status, (413, 400, None))
        self.assertEqual([], self.saved())

    def test_binds_loopback_by_default(self):
        with open(os.path.join(ROOT, "tools", "probes", "census_receiver.py"), encoding="utf-8") as fh:
            self.assertIn('ThreadingHTTPServer(("127.0.0.1", args.port)', fh.read())


if __name__ == "__main__":
    unittest.main()
