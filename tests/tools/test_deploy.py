"""Tests for tools/deploy/tts_deploy.py against a FAKE local TTS server.

Mocked: nothing here talks to Tabletop Simulator. FakeTTS imitates the
documented External Editor API (audit EE-1..EE-7): it listens on a loopback
port, answers messageID 0 by connecting back to the editor port with
messageID 1, and answers Save & Play (1) with a reload (1) and a print (2).
"""

import json
import socket
import threading
import unittest

from helpers import TempDir, quiet, write

import tts_deploy

BUNDLE = "-- MeepleMesh 1.2.3 (stable): global script bundle.\nprint('hi')\n"


def free_port(family=socket.AF_INET, host="127.0.0.1"):
    with socket.socket(family, socket.SOCK_STREAM) as s:
        s.bind((host, 0))
        return s.getsockname()[1]


def ipv6_available():
    try:
        with socket.socket(socket.AF_INET6, socket.SOCK_STREAM) as s:
            s.bind(("::1", 0))
        return True
    except OSError:
        return False


class FakeTTS:
    def __init__(self, editor_port, global_script="", global_ui="<Panel/>", host="127.0.0.1",
                 reply_to_get=True, reply_to_save=True, family=socket.AF_INET, extra_states=()):
        self.host, self.family = host, family
        self.editor_port = editor_port
        self.states = [
            {"name": "Global", "guid": "-1", "script": global_script, "ui": global_ui},
            {"name": "Card", "guid": "abc123", "script": "-- card script", "ui": ""},
        ]
        self.states.extend(extra_states)  # e.g. a controller block that already has a script
        self.reply_to_get, self.reply_to_save = reply_to_get, reply_to_save
        self.received = []
        self.server = socket.socket(family, socket.SOCK_STREAM)
        self.server.bind((host, 0))
        self.port = self.server.getsockname()[1]
        self.server.listen(5)
        self.server.settimeout(0.1)
        self.stop = threading.Event()
        self.thread = threading.Thread(target=self.serve, daemon=True)

    def __enter__(self):
        self.thread.start()
        return self

    def __exit__(self, *exc):
        self.stop.set()
        self.thread.join(timeout=2)
        self.server.close()

    def push(self, message):
        with socket.create_connection((self.host, self.editor_port), timeout=2) as sock:
            sock.sendall(json.dumps(message).encode("utf-8"))

    def serve(self):
        while not self.stop.is_set():
            try:
                conn, _ = self.server.accept()
            except socket.timeout:
                continue
            chunks = []
            with conn:
                conn.settimeout(2)
                while True:
                    data = conn.recv(65536)
                    if not data:
                        break
                    chunks.append(data)
            msg = json.loads(b"".join(chunks).decode("utf-8"))
            self.received.append(msg)
            if msg["messageID"] == 0 and self.reply_to_get:
                self.push({"messageID": 2, "message": "unrelated print before reply"})
                self.push({"messageID": 1, "scriptStates": self.states})
            elif msg["messageID"] == 1 and self.reply_to_save:
                for new in msg["scriptStates"]:
                    for state in self.states:
                        if state["guid"] == new["guid"]:
                            state.update(new)
                self.push({"messageID": 1, "scriptStates": self.states})
                self.push({"messageID": 2, "message": "[MeepleMesh] loaded"})
                self.push({"messageID": 3, "error": "oops", "errorMessagePrefix": "Global:"})


class HostCheckTest(unittest.TestCase):
    def test_only_exact_loopback_addresses_are_allowed(self):
        self.assertEqual(socket.AF_INET, tts_deploy.check_host("127.0.0.1"))
        self.assertEqual(socket.AF_INET6, tts_deploy.check_host("::1"))
        for host in ("localhost", "0.0.0.0", "192.168.1.10", "10.0.0.2", "127.0.0.2", "::", "example.com",
                     "", "127.0.0.1 ", "::ffff:127.0.0.1"):
            with self.subTest(host=host), self.assertRaises(tts_deploy.DeployError):
                tts_deploy.check_host(host)

    def test_deploy_refuses_remote_host_before_opening_sockets(self):
        with self.assertRaises(tts_deploy.DeployError) as ctx:
            tts_deploy.deploy(BUNDLE, host="192.168.1.10", out=quiet)
        self.assertIn("non-loopback", str(ctx.exception))

    def test_cli_refuses_remote_host(self):
        self.assertEqual(1, tts_deploy.main(["--host", "10.1.2.3", "--bundle", "/nonexistent"]))


class MessageWhitelistTest(unittest.TestCase):
    def test_execute_lua_and_other_ids_are_refused(self):
        bridge = tts_deploy.EditorBridge(tts_port=free_port(), listen_port=free_port())
        for mid in (2, 3, 4, None, "1", -1):
            with self.subTest(mid=mid), self.assertRaises(tts_deploy.DeployError) as ctx:
                bridge.send_message({"messageID": mid, "script": "print(1)"})
            self.assertIn("only 0 and 1", str(ctx.exception))

    def test_source_never_builds_message_3(self):
        with open(tts_deploy.__file__, encoding="utf-8") as fh:
            src = fh.read()
        self.assertNotIn('"messageID": 3', src)
        self.assertNotIn("'messageID': 3", src)
        self.assertEqual(frozenset({0, 1}), tts_deploy.ALLOWED_MESSAGE_IDS)


class DeployFlowTest(unittest.TestCase):
    def run_deploy(self, fake_kwargs=None, **deploy_kwargs):
        editor_port = free_port()
        lines = []
        with FakeTTS(editor_port, **(fake_kwargs or {})) as fake:
            kwargs = dict(tts_port=fake.port, listen_port=editor_port, timeout=2.0, settle=0.3, out=lines.append)
            kwargs.update(deploy_kwargs)
            summary = tts_deploy.deploy(BUNDLE, **kwargs)
        return summary, fake, lines

    def test_fresh_save_gets_global_script_and_keeps_ui(self):
        summary, fake, lines = self.run_deploy()
        self.assertEqual([0, 1], [m["messageID"] for m in fake.received])
        save = fake.received[1]
        self.assertEqual([{"guid": "-1", "script": BUNDLE, "ui": "<Panel/>"}], save["scriptStates"])
        self.assertTrue(summary["sent"])
        self.assertTrue(summary["reloaded"])
        self.assertEqual("-- card script", fake.states[1]["script"])  # other objects untouched
        output = "\n".join(lines)
        self.assertIn("[tts print] [MeepleMesh] loaded", output)
        self.assertIn("[tts error] Global:oops", output)
        self.assertIn("Save the game in TTS now", output)
        self.assertNotIn("print('hi')", output)  # script contents are never printed

    def test_previous_meeplemesh_bundle_is_replaced(self):
        summary, fake, _ = self.run_deploy({"global_script": "-- MeepleMesh 1.0.0 (stable): old\n"})
        self.assertTrue(summary["sent"])
        self.assertEqual(BUNDLE, fake.states[0]["script"])

    # Global script of a new table in TTS v20.0.2 (public beta), as returned by
    # Get Lua Scripts. Only comments and empty onLoad/onUpdate.
    STOCK_SCRIPT = (
        "--[[ Lua code. See documentation: https://api.tabletopsimulator.com/ --]]\n\n"
        "--[[ The onLoad event is called after the game save finishes loading. --]]\n"
        "function onLoad()\n    --[[ print('onLoad!') --]]\nend\n\n"
        "--[[ The onUpdate event is called once per frame. --]]\n"
        "function onUpdate()\n    --[[ print('onUpdate loop!') --]]\nend"
    )

    def test_stock_new_table_script_is_replaced(self):
        summary, fake, _ = self.run_deploy({"global_script": self.STOCK_SCRIPT})
        self.assertTrue(summary["sent"])
        self.assertEqual(BUNDLE, fake.states[0]["script"])

    def test_stock_script_with_added_code_is_protected(self):
        edited = self.STOCK_SCRIPT.replace("--[[ print('onLoad!') --]]", "print('mine')")
        with self.assertRaises(tts_deploy.DeployError):
            self.run_deploy({"global_script": edited})
        with self.assertRaises(tts_deploy.DeployError):
            self.run_deploy({"global_script": self.STOCK_SCRIPT + "\nx = 1"})

    def test_foreign_global_script_is_protected(self):
        with self.assertRaises(tts_deploy.DeployError) as ctx:
            self.run_deploy({"global_script": "-- some Workshop mod's own scripting\nfunction onLoad() end\n"})
        self.assertIn("not written by MeepleMesh", str(ctx.exception))

    def test_foreign_global_script_is_protected_and_nothing_is_sent(self):
        editor_port = free_port()
        with FakeTTS(editor_port, global_script="x = 1") as fake:
            with self.assertRaises(tts_deploy.DeployError):
                tts_deploy.deploy(BUNDLE, tts_port=fake.port, listen_port=editor_port, timeout=2.0, out=quiet)
        self.assertEqual([0], [m["messageID"] for m in fake.received])

    def test_allow_replace_overrides_protection(self):
        summary, fake, _ = self.run_deploy({"global_script": "x = 1"}, allow_replace=True)
        self.assertTrue(summary["sent"])
        self.assertEqual(BUNDLE, fake.states[0]["script"])

    def test_dry_run_sends_only_get_scripts(self):
        summary, fake, lines = self.run_deploy(dry_run=True)
        self.assertEqual([0], [m["messageID"] for m in fake.received])
        self.assertFalse(summary["sent"])
        self.assertIn("dry run", "\n".join(lines))

    def test_ui_override(self):
        _summary, fake, _ = self.run_deploy(ui_override="<Text>new</Text>")
        self.assertEqual("<Text>new</Text>", fake.received[1]["scriptStates"][0]["ui"])

    def test_missing_ui_is_sent_as_empty_string_not_omitted(self):
        _summary, fake, _ = self.run_deploy({"global_ui": None})
        self.assertIn("ui", fake.received[1]["scriptStates"][0])
        self.assertEqual("", fake.received[1]["scriptStates"][0]["ui"])

    def test_no_reply_to_get_scripts_times_out(self):
        with self.assertRaises(tts_deploy.DeployError) as ctx:
            self.run_deploy({"reply_to_get": False}, timeout=0.5)
        self.assertIn("no reply", str(ctx.exception))

    def test_missing_reload_confirmation_is_a_warning(self):
        summary, _fake, lines = self.run_deploy({"reply_to_save": False}, timeout=0.5)
        self.assertTrue(summary["sent"])
        self.assertFalse(summary["reloaded"])
        self.assertIn("did not confirm", "\n".join(lines))

    def test_reply_without_global_is_an_error(self):
        editor_port = free_port()
        with FakeTTS(editor_port) as fake:
            fake.states = [s for s in fake.states if s["guid"] != "-1"]
            with self.assertRaises(tts_deploy.DeployError) as ctx:
                tts_deploy.deploy(BUNDLE, tts_port=fake.port, listen_port=editor_port, timeout=2.0, out=quiet)
        self.assertIn("no Global", str(ctx.exception))

    def test_tts_not_running(self):
        with self.assertRaises(tts_deploy.DeployError) as ctx:
            tts_deploy.deploy(BUNDLE, tts_port=free_port(), listen_port=free_port(), timeout=0.5, out=quiet)
        self.assertIn("cannot reach TTS", str(ctx.exception))

    def test_editor_port_in_use(self):
        with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as busy:
            busy.bind(("127.0.0.1", 0))
            busy.listen(1)
            port = busy.getsockname()[1]
            with self.assertRaises(tts_deploy.DeployError) as ctx:
                tts_deploy.deploy(BUNDLE, tts_port=free_port(), listen_port=port, timeout=0.5, out=quiet)
        self.assertIn("Close other TTS editor plugins", str(ctx.exception))

    def test_non_bundle_input_is_refused(self):
        with self.assertRaises(tts_deploy.DeployError):
            tts_deploy.deploy("print('not a build')\n", out=quiet)

    @unittest.skipUnless(ipv6_available(), "IPv6 loopback not available")
    def test_ipv6_loopback(self):
        editor_port = free_port(socket.AF_INET6, "::1")
        with FakeTTS(editor_port, host="::1", family=socket.AF_INET6) as fake:
            summary = tts_deploy.deploy(BUNDLE, host="::1", tts_port=fake.port, listen_port=editor_port,
                                        timeout=2.0, settle=0.2, out=quiet)
        self.assertTrue(summary["reloaded"])

    def test_cli_end_to_end(self):
        editor_port = free_port()
        with TempDir() as tmp, FakeTTS(editor_port) as fake:
            path = write(tmp, "global.lua", BUNDLE)
            code = tts_deploy.main(["--bundle", path, "--tts-port", str(fake.port), "--listen-port",
                                    str(editor_port), "--timeout", "2"])
        self.assertEqual(0, code)
        self.assertEqual([0, 1], [m["messageID"] for m in fake.received])


CONTROLLER = "-- MeepleMesh 1.2.3 (stable): controller script bundle.\nprint('c')\n"
PLACEHOLDER = tts_deploy.PLACEHOLDER_SCRIPT


class ControllerDeployTest(unittest.TestCase):
    """Issue #92: Save & Play ignores objects without a script, so a fresh block must be primed."""

    def run_deploy(self, extra, **kwargs):
        editor_port = free_port()
        lines = []
        with FakeTTS(editor_port, extra_states=extra) as fake:
            args = dict(tts_port=fake.port, listen_port=editor_port, timeout=2.0, settle=0.2, out=lines.append,
                        controller=True)
            args.update(kwargs)
            try:
                result = tts_deploy.deploy(CONTROLLER, **args)
            except tts_deploy.DeployError as exc:
                result = exc
        return result, fake, lines

    def block(self, script=PLACEHOLDER, guid="blk001"):
        return {"name": "Block", "guid": guid, "script": script, "ui": ""}

    def test_placeholder_block_gets_controller_script_and_nothing_else(self):
        summary, fake, _ = self.run_deploy([self.block()])
        self.assertTrue(summary["sent"])
        save = fake.received[1]
        self.assertEqual([{"guid": "blk001", "script": CONTROLLER, "ui": ""}], save["scriptStates"])
        self.assertEqual("", fake.states[0]["script"])  # Global untouched
        self.assertEqual([0, 1], [m["messageID"] for m in fake.received])

    def test_fresh_block_absent_from_reply_prints_exact_instruction_and_sends_nothing(self):
        result, fake, _ = self.run_deploy([])
        self.assertIsInstance(result, tts_deploy.DeployError)
        text = str(result)
        self.assertIn("Scripting", text)
        self.assertIn(PLACEHOLDER, text)
        self.assertIn("Save & Play", text)
        self.assertEqual([0], [m["messageID"] for m in fake.received])

    def test_named_guid_missing_is_the_same_instruction(self):
        result, fake, _ = self.run_deploy([self.block()], object_guid="nope99")
        self.assertIsInstance(result, tts_deploy.DeployError)
        self.assertIn("nope99", str(result))
        self.assertIn(PLACEHOLDER, str(result))
        self.assertEqual([0], [m["messageID"] for m in fake.received])

    def test_foreign_object_script_is_protected(self):
        result, fake, _ = self.run_deploy([self.block("function onLoad() end\n-- mine")], object_guid="blk001")
        self.assertIsInstance(result, tts_deploy.DeployError)
        self.assertIn("not written by MeepleMesh", str(result))
        self.assertEqual([0], [m["messageID"] for m in fake.received])

    def test_several_candidates_need_a_guid(self):
        result, fake, _ = self.run_deploy([self.block(guid="a1"), self.block(guid="b2")])
        self.assertIsInstance(result, tts_deploy.DeployError)
        self.assertIn("--object-guid", str(result))
        self.assertEqual([0], [m["messageID"] for m in fake.received])

    def test_global_guid_is_refused_as_object_target(self):
        for guid in ("-1", "a b", ""):
            result, fake, _ = self.run_deploy([self.block()], object_guid=guid)
            self.assertIsInstance(result, tts_deploy.DeployError, guid)
            self.assertEqual([0], [m["messageID"] for m in fake.received])

    def test_dry_run_sends_only_get_scripts(self):
        summary, fake, _ = self.run_deploy([self.block()], dry_run=True)
        self.assertFalse(summary["sent"])
        self.assertEqual([0], [m["messageID"] for m in fake.received])

    def test_cli_controller_flag(self):
        editor_port = free_port()
        with TempDir() as tmp, FakeTTS(editor_port, extra_states=[self.block()]) as fake:
            path = write(tmp, "controller.lua", CONTROLLER)
            code = tts_deploy.main(["--controller", "--bundle", path, "--tts-port", str(fake.port),
                                    "--listen-port", str(editor_port), "--timeout", "2"])
        self.assertEqual(0, code)
        self.assertEqual("blk001", fake.received[1]["scriptStates"][0]["guid"])


class DecodeStreamTest(unittest.TestCase):
    def test_concatenated_and_partial_documents(self):
        msgs, rest = tts_deploy.decode_stream('{"a": 1}{"b": 2}\n{"c"')
        self.assertEqual([{"a": 1}, {"b": 2}], msgs)
        self.assertEqual('{"c"', rest)


if __name__ == "__main__":
    unittest.main()
