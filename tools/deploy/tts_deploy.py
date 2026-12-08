#!/usr/bin/env python3
"""Push the MeepleMesh Global bundle into a LOCAL DEVELOPMENT SAVE in TTS.

Uses the Tabletop Simulator External Editor API (audit section 3, decision
D4). Safety rules, enforced in code:

* Loopback only: the target host must be exactly 127.0.0.1 or ::1. Anything
  else (LAN addresses, host names, 0.0.0.0) is refused before any socket is
  opened. The reply listener binds to the same loopback address.
* Messages 0 (Get Lua Scripts) and 1 (Save & Play) only. Message 3 (Execute
  Lua Code) and every other ID are refused by `send_message` (decision D5).
* Only one target is sent: the Global script (GUID "-1"), or with
  --controller the MeepleMesh controller object. Other objects are not listed,
  so TTS leaves them untouched (EE-7).
* Save & Play ignores an object that has no script yet (owner's in-game test,
  issue #92; UNVERIFIED beyond that one observation), so a brand-new block is
  absent from the reply to Get Lua Scripts. With --controller the tool then
  stops and prints how to give the block a one-line placeholder script. It
  never creates objects and never uses Execute Lua (D5).
* The existing Global UI XML is sent back unchanged, because Save & Play
  deletes the UI of a listed object whose `ui` key is missing (EE-7).
* The current Global script is fetched first. If it is non-empty and was not
  written by a MeepleMesh build, the deploy stops unless --allow-replace is
  given. This protects a subscribed mod's own Global script: always load your
  own local copy of a save first (Games > Save & Load > Create).
* Script contents are never printed.

The tool cannot tell which save is loaded (the API does not say), and whether
Save & Play writes the save file on disk is unverified (SP-10): save manually
in TTS afterwards.

Standard library only. Unit tests (tests/tools/test_deploy.py) run against a
fake local TTS server; this tool has NOT been run against real TTS yet.

Usage:
  python3 tools/deploy/tts_deploy.py [--bundle build/mod/global.lua] [--dry-run]
"""

import argparse
import json
import queue
import re
import socket
import sys
import threading
import time

ALLOWED_HOSTS = ("127.0.0.1", "::1")
ALLOWED_MESSAGE_IDS = frozenset({0, 1})  # never 3 (Execute Lua Code), audit D5
TTS_PORT = 39999      # TTS listens here (EE-2)
EDITOR_PORT = 39998   # we listen here for TTS's replies (EE-2)
GLOBAL_GUID = "-1"    # SP-2
BUNDLE_MARKER = "-- MeepleMesh "  # first line written by tools/build/bundle.py
# One-line script the user pastes into a fresh block so TTS lists it (#92). It
# starts with the bundle marker, so the replace guard treats it as ours.
PLACEHOLDER_SCRIPT = "-- MeepleMesh controller"


class DeployError(Exception):
    pass


def check_host(host):
    """Return the socket family for an allowed loopback host or raise."""
    if host == "127.0.0.1":
        return socket.AF_INET
    if host == "::1":
        return socket.AF_INET6
    raise DeployError("refusing non-loopback target %r: only %s are allowed" % (host, " and ".join(ALLOWED_HOSTS)))


def decode_stream(buffer):
    """Split concatenated JSON documents; returns (messages, remainder)."""
    decoder = json.JSONDecoder()
    messages, idx = [], 0
    text = buffer.lstrip()
    while idx < len(text):
        try:
            obj, end = decoder.raw_decode(text, idx)
        except ValueError:
            break
        messages.append(obj)
        idx = end
        while idx < len(text) and text[idx].isspace():
            idx += 1
    return messages, text[idx:]


class EditorBridge:
    """Loopback-only client for TTS's editor port plus the reply listener."""

    def __init__(self, host="127.0.0.1", tts_port=TTS_PORT, listen_port=EDITOR_PORT, timeout=10.0):
        self.family = check_host(host)
        self.host = host
        self.tts_port = tts_port
        self.listen_port = listen_port
        self.timeout = timeout
        self.messages = queue.Queue()
        self._stop = threading.Event()
        self._server = None
        self._thread = None

    def __enter__(self):
        self.start()
        return self

    def __exit__(self, *exc):
        self.close()

    def start(self):
        server = socket.socket(self.family, socket.SOCK_STREAM)
        server.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        try:
            server.bind((self.host, self.listen_port))
        except OSError as exc:
            server.close()
            raise DeployError("cannot listen on %s:%d (%s). Close other TTS editor plugins "
                              "(Atom, VS Code) first." % (self.host, self.listen_port, exc))
        server.listen(5)
        server.settimeout(0.2)
        self._server = server
        self._thread = threading.Thread(target=self._serve, daemon=True)
        self._thread.start()

    def close(self):
        self._stop.set()
        if self._thread:
            self._thread.join(timeout=2)
        if self._server:
            self._server.close()

    def _serve(self):
        while not self._stop.is_set():
            try:
                conn, _addr = self._server.accept()
            except socket.timeout:
                continue
            except OSError:
                return
            buf = ""
            conn.settimeout(0.2)
            with conn:
                while not self._stop.is_set():
                    try:
                        data = conn.recv(65536)
                    except socket.timeout:
                        continue
                    except OSError:
                        break
                    if not data:
                        break
                    buf += data.decode("utf-8", errors="replace")
                    msgs, buf = decode_stream(buf)
                    for msg in msgs:
                        self.messages.put(msg)

    def send_message(self, payload):
        message_id = payload.get("messageID")
        if message_id not in ALLOWED_MESSAGE_IDS:
            raise DeployError("refusing to send editor API messageID %r; only 0 and 1 are allowed" % (message_id,))
        data = json.dumps(payload).encode("utf-8")
        try:
            with socket.create_connection((self.host, self.tts_port), timeout=self.timeout) as sock:
                sock.sendall(data)
        except OSError as exc:
            raise DeployError("cannot reach TTS on %s:%d (%s). Is TTS running with a game loaded?"
                              % (self.host, self.tts_port, exc))

    def wait_for(self, message_id, timeout=None, on_other=None):
        """Wait for a message with the given ID; other messages go to on_other."""
        deadline = time.monotonic() + (self.timeout if timeout is None else timeout)
        while True:
            remaining = deadline - time.monotonic()
            if remaining <= 0:
                return None
            try:
                msg = self.messages.get(timeout=remaining)
            except queue.Empty:
                return None
            if msg.get("messageID") == message_id:
                return msg
            if on_other:
                on_other(msg)

    def drain(self, seconds, on_message):
        deadline = time.monotonic() + seconds
        while True:
            remaining = deadline - time.monotonic()
            if remaining <= 0:
                return
            try:
                on_message(self.messages.get(timeout=remaining))
            except queue.Empty:
                return


def find_global(script_states):
    for state in script_states or []:
        if str(state.get("guid")) == GLOBAL_GUID:
            return state
    return None


# A new table's Global script in TTS v20.0.2: comments and empty event handlers.
# After comments are removed and whitespace collapsed, it is one of these.
STOCK_SCRIPTS = ("function onLoad() end function onUpdate() end",)


def strip_lua_comments(text):
    """Remove Lua comments (--[[ ]], --[==[ ]==] and -- to end of line)."""
    text = re.sub(r"--\[(?P<eq>=*)\[.*?\](?P=eq)\]", " ", text, flags=re.S)
    return re.sub(r"--[^\n]*", " ", text)


def is_stock_script(script):
    """True for TTS's stock new-table Global script; any added code makes it False."""
    code = " ".join(strip_lua_comments(script or "").split())
    return code in STOCK_SCRIPTS


def is_replaceable(script):
    text = (script or "").strip()
    return text == "" or text.startswith(BUNDLE_MARKER.strip()) or is_stock_script(text)


def missing_controller_help():
    return (
        "no MeepleMesh controller object found: TTS only lists objects that already have a script, and "
        "Save & Play ignores the rest (#92). Fix: in TTS right-click the block > Scripting > Scripting "
        "Editor, type exactly the one line\n    %s\ninto it, click Save & Play (or save), then run this "
        "again. For several controller-like objects, pass --object-guid." % PLACEHOLDER_SCRIPT)


def find_controller(script_states, guid=None):
    """Pick the controller object among the listed states (never Global).

    With a GUID: that state, or a DeployError saying how to make it listed.
    Without: the one object whose script starts with the MeepleMesh marker.
    """
    others = [st for st in script_states or [] if str(st.get("guid")) != GLOBAL_GUID]
    if guid is not None:
        for st in others:
            if str(st.get("guid")) == guid:
                return st
        raise DeployError("object %s is not in the list TTS returned. %s" % (guid, missing_controller_help()))
    ours = [st for st in others if (st.get("script") or "").lstrip().startswith(BUNDLE_MARKER.strip())]
    if not ours:
        raise DeployError(missing_controller_help())
    if len(ours) > 1:
        raise DeployError("several objects carry a MeepleMesh script (%s); pass --object-guid"
                          % ", ".join(str(st.get("guid")) for st in ours))
    return ours[0]


def report_message(msg, out):
    mid = msg.get("messageID")
    if mid == 2:
        out("[tts print] %s" % msg.get("message", ""))
    elif mid == 3:
        out("[tts error] %s%s" % (msg.get("errorMessagePrefix", ""), msg.get("error", "")))
    elif mid == 1:
        out("[tts] game reloaded with %d script state(s)" % len(msg.get("scriptStates") or []))
    else:
        out("[tts] messageID %s" % mid)


def deploy(bundle_text, host="127.0.0.1", tts_port=TTS_PORT, listen_port=EDITOR_PORT, timeout=10.0,
           allow_replace=False, dry_run=False, ui_override=None, settle=2.0, out=print,
           controller=False, object_guid=None):
    """Run the deploy. Returns a dict summary. Raises DeployError on refusal."""
    check_host(host)
    if not bundle_text.startswith(BUNDLE_MARKER):
        raise DeployError("bundle does not look like a MeepleMesh build (missing %r header); "
                          "run `make build`" % BUNDLE_MARKER.strip())
    with EditorBridge(host, tts_port, listen_port, timeout) as bridge:
        out("requesting current scripts from TTS at %s:%d (messageID 0)" % (host, tts_port))
        bridge.send_message({"messageID": 0})
        reply = bridge.wait_for(1, on_other=lambda m: report_message(m, out))
        if reply is None:
            raise DeployError("no reply to Get Lua Scripts within %.0fs" % timeout)
        if object_guid is not None:
            controller = True
            if str(object_guid) == GLOBAL_GUID or not re.fullmatch(r"[0-9A-Za-z]{1,32}", str(object_guid)):
                raise DeployError("--object-guid must be an object's GUID (letters and digits), not Global")
        if controller:
            current = find_controller(reply.get("scriptStates"), object_guid)
            target_guid, what = str(current.get("guid")), "object %s" % current.get("guid")
        else:
            current = find_global(reply.get("scriptStates"))
            if current is None:
                raise DeployError("TTS reply has no Global script state (guid -1)")
            target_guid, what = GLOBAL_GUID, "Global script"
        if not is_replaceable(current.get("script")) and not allow_replace:
            raise DeployError(
                "the loaded game's %s (%d chars) was not written by MeepleMesh. Refusing to "
                "replace it. Load your own local dev save, or pass --allow-replace if this IS your dev "
                "save." % (what, len(current.get("script") or "")))
        ui = (current.get("ui") or "") if ui_override is None else ui_override
        summary = {"previous_script_chars": len(current.get("script") or ""), "ui_chars": len(ui),
                   "bundle_chars": len(bundle_text), "sent": False, "reloaded": False}
        if dry_run:
            out("dry run: would replace %s (%d -> %d chars), keep UI (%d chars)"
                % (what, summary["previous_script_chars"], summary["bundle_chars"], summary["ui_chars"]))
            return summary
        payload = {"messageID": 1, "scriptStates": [{"guid": target_guid, "script": bundle_text, "ui": ui}]}
        out("sending Save & Play for the %s only (messageID 1, %d chars)" % (what, len(bundle_text)))
        bridge.send_message(payload)
        summary["sent"] = True
        reloaded = bridge.wait_for(1, on_other=lambda m: report_message(m, out))
        if reloaded is None:
            out("warning: TTS did not confirm the reload within %.0fs" % timeout)
        else:
            summary["reloaded"] = True
            report_message(reloaded, out)
            bridge.drain(settle, lambda m: report_message(m, out))
        out("done. Save the game in TTS now (Games > Save & Load > Save); whether Save & Play "
            "writes the save file is unverified (audit SP-10).")
        return summary


def main(argv=None):
    parser = argparse.ArgumentParser(description="Deploy the MeepleMesh Global bundle to a local TTS dev save.")
    parser.add_argument("--bundle", default="build/mod/global.lua")
    parser.add_argument("--ui", help="Global UI XML file to send instead of keeping the current UI")
    parser.add_argument("--host", default="127.0.0.1", help="127.0.0.1 or ::1 only")
    parser.add_argument("--tts-port", type=int, default=TTS_PORT)
    parser.add_argument("--listen-port", type=int, default=EDITOR_PORT)
    parser.add_argument("--timeout", type=float, default=10.0)
    parser.add_argument("--allow-replace", action="store_true",
                        help="replace a Global script not written by MeepleMesh (only in your own dev save)")
    parser.add_argument("--controller", action="store_true",
                        help="deploy to the MeepleMesh controller object (give it --bundle build/mod/controller.lua); "
                             "the block needs a one-line placeholder script first, see the error text")
    parser.add_argument("--object-guid", help="GUID of the controller object (implies --controller)")
    parser.add_argument("--dry-run", action="store_true", help="fetch and check only; send nothing")
    args = parser.parse_args(argv)
    try:
        check_host(args.host)
        with open(args.bundle, encoding="utf-8") as fh:
            bundle_text = fh.read()
        ui = None
        if args.ui:
            with open(args.ui, encoding="utf-8") as fh:
                ui = fh.read()
        deploy(bundle_text, args.host, args.tts_port, args.listen_port, args.timeout,
               args.allow_replace, args.dry_run, ui,
               controller=args.controller, object_guid=args.object_guid)
    except (DeployError, OSError) as exc:
        print("deploy error: %s" % exc, file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
