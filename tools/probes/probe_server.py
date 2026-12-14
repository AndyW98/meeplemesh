#!/usr/bin/env python3
"""Local HTTP target for the MeepleMesh TTS WebRequest probes (issue #1).

Standard library only. Binds to 127.0.0.1 by default and refuses any other
address unless --allow-lan is given (used only for probe WR-LAN). It never
echoes request header values or request bodies back to the caller and never
logs them: it reports header *names*, lengths and a SHA-256 of the body only,
so a real credential sent by mistake is not reflected or written anywhere.

Endpoints (all methods accepted unless noted):
  /inspect                 JSON summary of the request (names/lengths only)
  /status/<code>           responds with that HTTP status and a small JSON body
  /delay/<ms>              waits <ms> milliseconds, then responds 200
  /size/<bytes>            responds with exactly <bytes> bytes of ASCII text
  /stream/<n>/<ms>         chunked response: n chunks, one every <ms> ms
  /chat                    fixed OpenAI-style chat-completion JSON (no model call)
  /utf8                    fixed UTF-8 JSON body containing non-ASCII text
  /redirect/<code>/<to>    redirects (301, 302, 303, 307 or 308) to /inspect on the same
                           host name (<to> = same) or on the other loopback name
                           (<to> = other: 127.0.0.1 <-> localhost, a different host for
                           the client). /inspect then shows whether Authorization was
                           re-sent after the redirect (audit SA-7, #73).

Usage:
  python3 tools/probes/probe_server.py [--port 8765] [--allow-lan --host <LAN IP>]
"""

import argparse
import hashlib
import ipaddress
import json
import sys
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

MAX_DELAY_MS = 600_000
MAX_SIZE = 256 * 1024 * 1024
MAX_CHUNKS = 1000
MAX_BODY = 64 * 1024 * 1024

CHAT_RESPONSE = {
    "id": "probe-chat-1",
    "object": "chat.completion",
    "model": "probe-model",
    "choices": [
        {
            "index": 0,
            "message": {"role": "assistant", "content": "{\"action\":\"probe\"}"},
            "finish_reason": "stop",
        }
    ],
    "usage": {"prompt_tokens": 1, "completion_tokens": 1, "total_tokens": 2},
}

REDIRECT_CODES = (301, 302, 303, 307, 308)

UTF8_TEXT = "caf\u00e9 \u00fcber \u65e5\u672c \u2713"
UTF8_RESPONSE = {"text": UTF8_TEXT, "chars": len(UTF8_TEXT), "utf8_bytes": len(UTF8_TEXT.encode("utf-8"))}


def log(msg):
    sys.stdout.write("[%s] %s\n" % (time.strftime("%H:%M:%S"), msg))
    sys.stdout.flush()


def bounded_int(text, upper):
    value = int(text)
    if value < 0 or value > upper:
        raise ValueError("out of range")
    return value


class ProbeHandler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"
    server_version = "MeepleMeshProbe/1"

    # Silence the default access log: it would print the full request line,
    # and we log our own redacted line instead.
    def log_message(self, fmt, *args):  # noqa: N802 (stdlib name)
        return

    def _read_body(self):
        length = int(self.headers.get("Content-Length") or 0)
        if length > MAX_BODY:
            raise ValueError("body too large")
        return self.rfile.read(length) if length else b""

    def _send(self, code, payload, content_type="application/json"):
        body = payload if isinstance(payload, bytes) else json.dumps(payload, ensure_ascii=False).encode("utf-8")
        self.send_response(code)
        self.send_header("Content-Type", content_type)
        self.send_header("Content-Length", str(len(body)))
        self.send_header("X-Probe", "meeplemesh")
        self.end_headers()
        if self.command != "HEAD":
            self.wfile.write(body)

    def _handle(self):
        started = time.time()
        path = self.path.split("?", 1)[0]
        parts = [p for p in path.split("/") if p]
        try:
            body = self._read_body()
        except ValueError:
            self._send(413, {"error": "body too large"})
            return
        log("%s %s from %s body=%dB" % (self.command, path, self.client_address[0], len(body)))
        try:
            if not parts or parts[0] == "inspect":
                auth = self.headers.get("Authorization")
                self._send(200, {
                    "method": self.command,
                    "path": path,
                    "header_names": sorted(self.headers.keys()),
                    "authorization_present": auth is not None,
                    "authorization_length": len(auth) if auth is not None else 0,
                    "content_type": self.headers.get("Content-Type"),
                    # User-Agent is not secret and shows what TTS sends by default.
                    "user_agent": self.headers.get("User-Agent"),
                    "body_length": len(body),
                    "body_sha256": hashlib.sha256(body).hexdigest(),
                })
            elif parts[0] == "status" and len(parts) == 2:
                code = bounded_int(parts[1], 599)
                self._send(code, {"status": code, "error": {"message": "probe status %d" % code}})
            elif parts[0] == "delay" and len(parts) == 2:
                ms = bounded_int(parts[1], MAX_DELAY_MS)
                time.sleep(ms / 1000.0)
                self._send(200, {"delayed_ms": ms})
            elif parts[0] == "size" and len(parts) == 2:
                size = bounded_int(parts[1], MAX_SIZE)
                self._send(200, b"x" * size, "text/plain")
            elif parts[0] == "stream" and len(parts) == 3:
                self._stream(bounded_int(parts[1], MAX_CHUNKS), bounded_int(parts[2], 60_000))
            elif parts[0] == "chat":
                self._send(200, CHAT_RESPONSE)
            elif parts[0] == "redirect" and len(parts) == 3:
                code = bounded_int(parts[1], 599)
                if code not in REDIRECT_CODES or parts[2] not in ("same", "other"):
                    raise ValueError("bad redirect")
                self._redirect(code, parts[2])
            elif parts[0] == "utf8":
                self._send(200, UTF8_RESPONSE, "application/json; charset=utf-8")
            else:
                self._send(404, {"error": "unknown probe endpoint"})
        except (ValueError, IndexError):
            self._send(400, {"error": "bad probe parameters"})
        except (BrokenPipeError, ConnectionResetError):
            log("client disconnected early on %s after %.2fs" % (path, time.time() - started))
            return
        log("done %s in %.2fs" % (path, time.time() - started))

    def _redirect(self, code, to):
        port = self.server.server_address[1]
        here = (self.headers.get("Host") or "").split(":", 1)[0]
        if to == "same":
            host = here or "127.0.0.1"
        else:
            host = "localhost" if here != "localhost" else "127.0.0.1"
        body = json.dumps({"redirect": code, "to": to}).encode("utf-8")
        self.send_response(code)
        self.send_header("Location", "http://%s:%d/inspect?after_redirect=%d" % (host, port, code))
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        if self.command != "HEAD":
            self.wfile.write(body)

    def _stream(self, chunks, interval_ms):
        self.send_response(200)
        self.send_header("Content-Type", "text/event-stream")
        self.send_header("Transfer-Encoding", "chunked")
        self.end_headers()
        for i in range(chunks):
            data = ("data: chunk %d of %d\n\n" % (i + 1, chunks)).encode("ascii")
            self.wfile.write(b"%x\r\n%s\r\n" % (len(data), data))
            self.wfile.flush()
            time.sleep(interval_ms / 1000.0)
        self.wfile.write(b"0\r\n\r\n")
        self.wfile.flush()

    do_GET = do_POST = do_PUT = do_DELETE = do_HEAD = do_PATCH = do_OPTIONS = _handle


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--host", default="127.0.0.1")
    parser.add_argument("--port", type=int, default=8765)
    parser.add_argument("--allow-lan", action="store_true",
                        help="permit a non-loopback bind address (probe WR-LAN only)")
    args = parser.parse_args()

    addr = ipaddress.ip_address(args.host)
    if not addr.is_loopback and not args.allow_lan:
        parser.error("refusing non-loopback bind address without --allow-lan")
    if not addr.is_loopback and not addr.is_private:
        parser.error("refusing public bind address; use a loopback or private LAN address")

    server = ThreadingHTTPServer((args.host, args.port), ProbeHandler)
    server.daemon_threads = True
    log("MeepleMesh probe server on http://%s:%d (Ctrl+C to stop)" % (args.host, args.port))
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        log("stopped")


if __name__ == "__main__":
    main()
