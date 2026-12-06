#!/usr/bin/env python3
"""One HTTP POST for the owner-run live-model harness (issue #11).

NOT part of the mod, never used in CI or `make check`, and not run by any
test against a real endpoint. tests/harness/live_tictactoe.lua calls it to give
the headless harness an HTTP transport outside Tabletop Simulator.

The API key is read from the environment variable NAMED by --key-env. It is
never accepted on the command line, never written to the output file and
never printed: it is replaced by "[redacted]" in every message. Redirects are
not followed (a redirect could carry the key to another host).

Usage:
  python3 tools/live/http_post.py --url URL --body-file F --out-file O
          [--key-env NAME] [--timeout SECONDS]

Writes one JSON object to --out-file:
  { "status": int, "body": str|null, "elapsed_ms": int, "error": str|null,
    "retry_after": number|null }
Exit code 0 whenever a result file was written (HTTP errors included), 2 for
bad arguments. Standard library only.
"""

import argparse
import json
import os
import re
import sys
import time
import urllib.error
import urllib.parse
import urllib.request

MAX_BODY_BYTES = 4 * 1024 * 1024
MAX_RESPONSE_BYTES = 8 * 1024 * 1024
KEY_LIKE = re.compile(r"(?i)(bearer\s+)[A-Za-z0-9._~+/=-]{8,}|\bsk-[A-Za-z0-9_-]{8,}")


def redact(text, key=None):
    """Remove the key and anything shaped like one from `text`."""
    text = str(text)
    if key:
        text = text.replace(key, "[redacted]")
    return KEY_LIKE.sub(lambda m: (m.group(1) or "") + "[redacted]", text)


def check_url(url):
    """Return an error text, or None when the URL is acceptable."""
    parts = urllib.parse.urlsplit(url)
    if parts.scheme not in ("http", "https") or not parts.hostname:
        return "the URL must start with http:// or https://"
    if parts.username or parts.password:
        return "the URL must not contain credentials"
    if parts.query or parts.fragment:
        return "the URL must not contain a query or fragment"
    return None


class NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, *_args, **_kwargs):
        return None


def post(url, body, key=None, timeout=60.0):
    """POST `body` (bytes) as JSON. Returns the result dict described above."""
    result = {"status": 0, "body": None, "elapsed_ms": 0, "error": None, "retry_after": None}
    problem = check_url(url)
    if problem:
        result["error"] = problem
        return result
    headers = {"Content-Type": "application/json", "Accept": "application/json",
               "User-Agent": "meeplemesh-live-harness"}
    if key:
        headers["Authorization"] = "Bearer " + key
    request = urllib.request.Request(url, data=body, headers=headers, method="POST")
    opener = urllib.request.build_opener(NoRedirect)
    started = time.monotonic()
    try:
        with opener.open(request, timeout=timeout) as response:
            result["status"] = response.status
            result["body"] = response.read(MAX_RESPONSE_BYTES).decode("utf-8", "replace")
    except urllib.error.HTTPError as err:
        result["status"] = err.code
        try:
            result["body"] = err.read(MAX_RESPONSE_BYTES).decode("utf-8", "replace")
        except Exception:  # noqa: BLE001 - body is optional
            result["body"] = None
        retry = err.headers.get("Retry-After") if err.headers else None
        try:
            result["retry_after"] = float(retry) if retry is not None else None
        except ValueError:
            result["retry_after"] = None
    except Exception as err:  # noqa: BLE001 - every failure is reported, not raised
        result["error"] = redact(getattr(err, "reason", err), key)[:300]
    result["elapsed_ms"] = int((time.monotonic() - started) * 1000)
    if result["body"] is not None:
        result["body"] = redact(result["body"], key) if key and key in result["body"] else result["body"]
    return result


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    parser.add_argument("--url", required=True)
    parser.add_argument("--body-file", required=True)
    parser.add_argument("--out-file", required=True)
    parser.add_argument("--key-env", default=None, help="NAME of an environment variable holding the API key")
    parser.add_argument("--timeout", type=float, default=60.0)
    args = parser.parse_args(argv)
    key = None
    if args.key_env:
        key = os.environ.get(args.key_env)
        if not key:
            sys.stderr.write("environment variable %s is not set\n" % args.key_env)
            return 2
    with open(args.body_file, "rb") as fh:
        body = fh.read(MAX_BODY_BYTES + 1)
    if len(body) > MAX_BODY_BYTES:
        sys.stderr.write("request body too large\n")
        return 2
    result = post(args.url, body, key, args.timeout)
    with open(args.out_file, "w", encoding="utf-8") as fh:
        json.dump(result, fh)
    return 0


if __name__ == "__main__":
    sys.exit(main())
