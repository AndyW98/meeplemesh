#!/usr/bin/env python3
"""Loopback receiver for probe P11 (object metadata census, issue #13).

Saves each POSTed census part to build/probes/census-<timestamp>-<part>.json
on THIS computer. Binds to 127.0.0.1 only, accepts only POST /census with a
JSON body up to MAX_BYTES, and logs sizes, never contents (the census names
hidden cards). The files are git-ignored (build/); never commit or share them.

Usage:
  python3 tools/probes/census_receiver.py [--port 8766] [--out build/probes]
Stop with Ctrl+C.
"""

import argparse
import json
import os
import sys
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

MAX_BYTES = 4 * 1024 * 1024


def make_handler(out_dir):
    class Handler(BaseHTTPRequestHandler):
        server_version = "mm-census-receiver"

        def log_message(self, fmt, *args):  # quiet default logging
            return

        def _reply(self, code, text):
            body = text.encode("utf-8")
            self.send_response(code)
            self.send_header("Content-Type", "text/plain; charset=utf-8")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)

        def do_GET(self):
            self._reply(404, "POST /census only")

        def do_POST(self):
            if self.path != "/census":
                self._reply(404, "POST /census only")
                return
            try:
                length = int(self.headers.get("Content-Length", "0"))
            except ValueError:
                length = -1
            if length <= 0 or length > MAX_BYTES:
                self._reply(413, "body missing or too large")
                return
            raw = self.rfile.read(length)
            try:
                data = json.loads(raw.decode("utf-8"))
            except (UnicodeDecodeError, ValueError):
                self._reply(400, "not JSON")
                return
            if not isinstance(data, dict) or data.get("probe") != "P11":
                self._reply(400, "not a P11 census part")
                return
            part = data.get("part")
            part = part if isinstance(part, int) and 0 < part < 10000 else 0
            os.makedirs(out_dir, exist_ok=True)
            name = "census-%s-%04d.json" % (time.strftime("%Y%m%d-%H%M%S"), part)
            path = os.path.join(out_dir, name)
            with open(path, "w", encoding="utf-8") as fh:
                json.dump(data, fh, indent=1, sort_keys=True)
            sys.stdout.write("saved part %s (%d bytes) -> %s\n" % (part, length, path))
            sys.stdout.flush()
            self._reply(200, "saved")

    return Handler


def main(argv=None):
    parser = argparse.ArgumentParser(description="Loopback receiver for MeepleMesh probe P11")
    parser.add_argument("--port", type=int, default=8766)
    parser.add_argument("--out", default=os.path.join("build", "probes"))
    args = parser.parse_args(argv)
    server = ThreadingHTTPServer(("127.0.0.1", args.port), make_handler(args.out))
    sys.stdout.write("P11 census receiver on http://127.0.0.1:%d/census -> %s\n" % (args.port, args.out))
    sys.stdout.flush()
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        pass
    finally:
        server.server_close()
    return 0


if __name__ == "__main__":
    sys.exit(main())
