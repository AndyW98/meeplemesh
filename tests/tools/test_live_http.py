"""Tests for tools/live/http_post.py (owner-run live harness helper, issue #11).

Mocked: the "endpoint" is a throwaway HTTP server on 127.0.0.1 inside the
test. No real model, key or network is involved; the key is a dummy.
"""

import contextlib
import io
import json
import os
import sys
import threading
import unittest
from http.server import BaseHTTPRequestHandler, HTTPServer

from helpers import ROOT, TempDir, write

sys.path.insert(0, os.path.join(ROOT, "tools", "live"))
import http_post  # noqa: E402

DUMMY = "dummy-key-0123456789"


class Recorder(BaseHTTPRequestHandler):
    seen = []

    def do_POST(self):
        body = self.rfile.read(int(self.headers.get("Content-Length", 0)))
        Recorder.seen.append({"auth": self.headers.get("Authorization"), "path": self.path, "body": body})
        if self.path == "/redirect":
            self.send_response(302)
            self.send_header("Location", "http://127.0.0.1:1/elsewhere")
            self.end_headers()
            return
        if self.path == "/limited":
            self.send_response(429)
            self.send_header("Retry-After", "7")
            self.end_headers()
            self.wfile.write(b'{"error":"slow down"}')
            return
        data = b'{"echo":"' + (self.headers.get("Authorization") or "").encode() + b'"}' if self.path == "/echo" \
            else b'{"ok":true}'
        self.send_response(200)
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def log_message(self, *_args):
        pass


class Server:
    def __enter__(self):
        Recorder.seen = []
        self.httpd = HTTPServer(("127.0.0.1", 0), Recorder)
        self.port = self.httpd.server_address[1]
        threading.Thread(target=self.httpd.serve_forever, daemon=True).start()
        return self

    def __exit__(self, *exc):
        self.httpd.shutdown()
        self.httpd.server_close()

    def url(self, path="/v1/chat/completions"):
        return "http://127.0.0.1:%d%s" % (self.port, path)


def run_main(args, env=None):
    saved = dict(os.environ)
    os.environ.update(env or {})
    err = io.StringIO()
    try:
        with contextlib.redirect_stderr(err):
            code = http_post.main(args)
    finally:
        os.environ.clear()
        os.environ.update(saved)
    return code, err.getvalue()


class PostTests(unittest.TestCase):
    def test_sends_key_from_environment_as_bearer_and_never_writes_it(self):
        with Server() as srv, TempDir() as tmp:
            body = write(tmp, "body.json", '{"model":"m"}')
            out = os.path.join(tmp, "out.json")
            code, stderr = run_main(["--url", srv.url("/echo"), "--body-file", body, "--out-file", out,
                                     "--key-env", "MM_TEST_KEY"], {"MM_TEST_KEY": DUMMY})
            self.assertEqual(0, code)
            self.assertEqual("Bearer " + DUMMY, Recorder.seen[0]["auth"])
            self.assertEqual(b'{"model":"m"}', Recorder.seen[0]["body"])
            with open(out, encoding="utf-8") as fh:
                text = fh.read()
            result = json.loads(text)
            self.assertEqual(200, result["status"])
            self.assertNotIn(DUMMY, text)  # the echo of the header is redacted
            self.assertNotIn(DUMMY, stderr)
            self.assertIn("redacted", result["body"])

    def test_no_authorization_header_without_key_env(self):
        with Server() as srv, TempDir() as tmp:
            body = write(tmp, "body.json", "{}")
            out = os.path.join(tmp, "out.json")
            self.assertEqual(0, run_main(["--url", srv.url(), "--body-file", body, "--out-file", out])[0])
            self.assertIsNone(Recorder.seen[0]["auth"])

    def test_missing_key_variable_is_an_error_and_sends_nothing(self):
        with Server() as srv, TempDir() as tmp:
            body = write(tmp, "body.json", "{}")
            code, stderr = run_main(["--url", srv.url(), "--body-file", body,
                                     "--out-file", os.path.join(tmp, "o.json"), "--key-env", "MM_NOT_SET"])
            self.assertEqual(2, code)
            self.assertIn("MM_NOT_SET", stderr)
            self.assertEqual([], Recorder.seen)

    def test_http_errors_are_results_with_retry_after(self):
        with Server() as srv:
            result = http_post.post(srv.url("/limited"), b"{}", DUMMY)
            self.assertEqual(429, result["status"])
            self.assertEqual(7.0, result["retry_after"])
            self.assertIsNone(result["error"])

    def test_redirects_are_not_followed(self):
        with Server() as srv:
            result = http_post.post(srv.url("/redirect"), b"{}", DUMMY)
            self.assertEqual(302, result["status"])
            self.assertEqual(1, len(Recorder.seen))

    def test_connection_failure_is_an_error_text_without_the_key(self):
        result = http_post.post("http://127.0.0.1:1/v1", b"{}", DUMMY, timeout=2)
        self.assertEqual(0, result["status"])
        self.assertTrue(result["error"])
        self.assertNotIn(DUMMY, result["error"])

    def test_refuses_unsafe_urls_before_any_request(self):
        with Server() as srv:
            host = "127.0.0.1:%d" % srv.port
            for url in ("ftp://%s/x" % host, "http://user:pw@%s/x" % host, "http://%s/x?k=v" % host,
                        "http://%s/x#frag" % host, "file:///etc/passwd"):
                result = http_post.post(url, b"{}", DUMMY)
                self.assertEqual(0, result["status"], url)
                self.assertTrue(result["error"], url)
            self.assertEqual([], Recorder.seen)  # nothing reached the server

    def test_redact_removes_key_and_key_shapes(self):
        text = http_post.redact("x Bearer abcdefgh12345 y sk-abcdefgh1234 z %s" % DUMMY, DUMMY)
        self.assertNotIn("abcdefgh", text)
        self.assertNotIn(DUMMY, text)


if __name__ == "__main__":
    unittest.main()
