"""Tests for tools/probes/probe_server.py's redirect endpoint (audit SA-7, #73)."""

import http.client
import json
import os
import subprocess
import sys
import time
import unittest

from helpers import ROOT

SERVER = os.path.join(ROOT, "tools", "probes", "probe_server.py")
PORT = 18765


class ProbeServerRedirectTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.proc = subprocess.Popen([sys.executable, SERVER, "--port", str(PORT)],
                                    stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
        for _ in range(50):
            try:
                http.client.HTTPConnection("127.0.0.1", PORT, timeout=1).request("GET", "/inspect")
                break
            except OSError:
                time.sleep(0.1)

    @classmethod
    def tearDownClass(cls):
        cls.proc.terminate()
        cls.proc.wait(5)
        cls.proc.stdout.close()

    def get(self, path, host="127.0.0.1", headers=None):
        conn = http.client.HTTPConnection(host, PORT, timeout=5)
        conn.request("POST", path, body=b"{}", headers=headers or {})
        resp = conn.getresponse()
        body = resp.read()
        conn.close()
        return resp, body

    def test_redirects_to_the_same_or_the_other_loopback_name(self):
        resp, _ = self.get("/redirect/307/same")
        self.assertEqual(307, resp.status)
        self.assertEqual("http://127.0.0.1:%d/inspect?after_redirect=307" % PORT, resp.getheader("Location"))
        resp, _ = self.get("/redirect/302/other")
        self.assertEqual(302, resp.status)
        self.assertEqual("http://localhost:%d/inspect?after_redirect=302" % PORT, resp.getheader("Location"))

    def test_inspect_reports_authorization_presence_never_its_value(self):
        dummy = "Bearer mm-probe-dummy-not-a-key"
        resp, body = self.get("/inspect?after_redirect=307", headers={"Authorization": dummy})
        data = json.loads(body)
        self.assertTrue(data["authorization_present"])
        self.assertEqual(len(dummy), data["authorization_length"])
        self.assertNotIn(b"mm-probe-dummy", body)

    def test_refuses_other_codes_and_targets(self):
        for path in ("/redirect/200/same", "/redirect/307/evil.example", "/redirect/x/same"):
            self.assertEqual(400, self.get(path)[0].status, path)


if __name__ == "__main__":
    unittest.main()
