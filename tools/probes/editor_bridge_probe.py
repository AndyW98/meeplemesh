#!/usr/bin/env python3
"""MeepleMesh probe P08 helper: External Editor API round trip (issue #1).

Run on the machine where Tabletop Simulator is running, with a SEPARATE LOCAL
TEST SAVE loaded that uses tools/probes/p08_editor_bridge.lua as Global script.

What it does (standard library only, loopback only):
  1. Listens on 127.0.0.1:39998 (the port the docs say the editor listens on).
  2. Connects to 127.0.0.1:39999 (the port the docs say TTS listens on) and
     sends messageID 0 ("Get Lua Scripts").
  3. Sends messageID 2 (custom message) with a small table.
  4. Prints a summary of every message TTS sends back: messageID, and for
     script lists only object names, GUIDs and script/UI lengths. Script
     contents are never printed or stored.

It never sends messageID 1 (Save & Play) or messageID 3 (Execute Lua Code),
so it cannot change or run anything in the loaded game beyond the custom
message handler in the probe save.

Usage: python3 tools/probes/editor_bridge_probe.py [--wait 10]
Do not run another editor plugin (Atom, VS Code) at the same time: only one
process can listen on port 39998.
"""

import argparse
import json
import socket
import threading
import time

LISTEN = ("127.0.0.1", 39998)
TTS = ("127.0.0.1", 39999)


def summarize(msg):
    mid = msg.get("messageID")
    if mid in (0, 1):
        states = msg.get("scriptStates") or []
        rows = ["%s guid=%s script_len=%d ui_len=%d" % (
            s.get("name"), s.get("guid"), len(s.get("script") or ""), len(s.get("ui") or ""))
            for s in states]
        return "messageID %s with %d scriptStates: %s" % (mid, len(states), "; ".join(rows))
    if mid == 2:
        return "messageID 2 (print), message length %d" % len(str(msg.get("message", "")))
    if mid == 3:
        return "messageID 3 (error) guid=%s prefix=%r" % (msg.get("guid"), msg.get("errorMessagePrefix"))
    if mid == 4:
        return "messageID 4 (custom) %s" % json.dumps(msg.get("customMessage"))
    return "messageID %s keys=%s" % (mid, sorted(msg.keys()))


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


def serve(server, stop):
    server.settimeout(0.5)
    while not stop.is_set():
        try:
            conn, addr = server.accept()
        except socket.timeout:
            continue
        print("[listener] connection from %s:%d" % addr)
        buf = ""
        conn.settimeout(0.5)
        with conn:
            while not stop.is_set():
                try:
                    data = conn.recv(65536)
                except socket.timeout:
                    continue
                if not data:
                    break
                buf += data.decode("utf-8", errors="replace")
                msgs, buf = decode_stream(buf)
                for msg in msgs:
                    print("[listener] " + summarize(msg))


def send(payload):
    with socket.create_connection(TTS, timeout=5) as sock:
        sock.sendall(json.dumps(payload).encode("utf-8"))
    print("[sender] sent messageID %s" % payload["messageID"])


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--wait", type=float, default=10.0, help="seconds to keep listening")
    args = parser.parse_args()

    server = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    server.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    server.bind(LISTEN)
    server.listen(5)
    stop = threading.Event()
    thread = threading.Thread(target=serve, args=(server, stop), daemon=True)
    thread.start()
    print("[listener] listening on %s:%d" % LISTEN)

    try:
        send({"messageID": 0})
        time.sleep(1.0)
        send({"messageID": 2, "customMessage": {"probe": "P08", "n": 1}})
    except OSError as exc:
        print("[sender] could not reach TTS on %s:%d: %s" % (TTS[0], TTS[1], exc))

    time.sleep(args.wait)
    stop.set()
    thread.join(timeout=2)
    server.close()
    print("done")


if __name__ == "__main__":
    main()
