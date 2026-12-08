"""Tests for tools/build/bundle.py (bundling, version stamp, reproducibility)."""

import hashlib
import json
import os
import shutil
import subprocess
import unittest

from helpers import ROOT, TempDir, quiet, read_bytes, write

import bundle

LUA = shutil.which("lua5.2")


def target_named(manifest, name):
    return next(t for t in manifest["targets"] if t["target"] == name)


def build_repo(out, version="0.0.0-dev", channel="dev", root=ROOT):
    return bundle.build(root, out, version, channel, log=quiet)


class ReproducibilityTest(unittest.TestCase):
    """Acceptance criterion: same commit + version -> byte-identical output."""

    def test_two_builds_are_byte_identical(self):
        with TempDir() as a, TempDir() as b:
            build_repo(a, "1.2.3", "stable")
            build_repo(b, "1.2.3", "stable")
            files_a, files_b = sorted(os.listdir(a)), sorted(os.listdir(b))
            self.assertEqual(files_a, files_b)
            self.assertEqual(["controller.lua", "global.lua", "global.xml", "manifest.json"], files_a)
            for name in files_a:
                self.assertEqual(read_bytes(os.path.join(a, name)), read_bytes(os.path.join(b, name)), name)

    def test_cli_builds_are_byte_identical_from_another_cwd(self):
        with TempDir() as a, TempDir() as b:
            script = os.path.join(ROOT, "tools", "build", "bundle.py")
            subprocess.run(["python3", script, "--root", ROOT, "--out", a, "--version", "2.0.0-beta.1",
                            "--channel", "beta"], check=True, stdout=subprocess.DEVNULL)
            subprocess.run(["python3", script, "--root", ROOT, "--out", b, "--version", "2.0.0-beta.1",
                            "--channel", "beta"], check=True, stdout=subprocess.DEVNULL, cwd=b)
            for name in ("controller.lua", "global.lua", "global.xml", "manifest.json"):
                self.assertEqual(read_bytes(os.path.join(a, name)), read_bytes(os.path.join(b, name)))

    def test_different_version_changes_output(self):
        with TempDir() as a, TempDir() as b:
            build_repo(a, "1.2.3", "stable")
            build_repo(b, "1.2.4", "stable")
            self.assertNotEqual(read_bytes(os.path.join(a, "global.lua")), read_bytes(os.path.join(b, "global.lua")))

    def test_output_has_no_build_machine_details(self):
        with TempDir() as out:
            build_repo(out, "1.2.3", "stable")
            text = read_bytes(os.path.join(out, "global.lua")).decode("utf-8")
            self.assertNotIn(ROOT, text)
            self.assertNotIn(out, text)
            self.assertNotIn("\r", text)


class VersionStampTest(unittest.TestCase):
    def test_manifest_and_bundle_carry_version_and_channel(self):
        with TempDir() as out:
            manifest = build_repo(out, "1.4.0", "stable")
            self.assertEqual("1.4.0", manifest["version"])
            self.assertEqual("stable", manifest["channel"])
            on_disk = json.loads(read_bytes(os.path.join(out, "manifest.json")))
            self.assertEqual(manifest, on_disk)
            self.assertEqual(["controller", "global"], [t["target"] for t in on_disk["targets"]])
            target = target_named(on_disk, "global")
            modules = target["modules"]
            self.assertEqual(sorted(modules), modules)
            for required in ("sdk.build_info", "sdk.version", "sdk.providers", "sdk.ui.host_panel"):
                self.assertIn(required, modules)
            # Test-only mocks must never ship in the mod bundle.
            self.assertNotIn("sdk.providers.mock_transport", modules)
            self.assertEqual(os.path.getsize(os.path.join(out, "global.lua")), target["bytes"])
            text = read_bytes(os.path.join(out, "global.lua")).decode("utf-8")
            self.assertTrue(text.startswith("-- MeepleMesh 1.4.0 (stable): global script bundle.\n"))
            self.assertIn('version = "1.4.0"', text)

    def test_defaults_are_dev(self):
        with TempDir() as out:
            manifest = bundle.build(ROOT, out, log=quiet)
            self.assertEqual(("0.0.0-dev", "dev"), (manifest["version"], manifest["channel"]))

    def test_invalid_versions_and_channels_are_rejected(self):
        bad = [("v1.2.3", "stable"), ("1.2", "stable"), ("01.2.3", "stable"), ("1.2.3", "nightly"),
               ("1.2.3-beta.1", "stable"), ("1.2.3", "dev"), ("1.2.3\"; os.exit()", "stable"), ("", "dev")]
        for version, channel in bad:
            with self.subTest(version=version, channel=channel), self.assertRaises(bundle.BuildError):
                bundle.validate_version(version, channel)
        for version, channel in [("1.2.3", "stable"), ("1.3.0-beta.1", "beta"), ("1.2.3", "beta"),
                                 ("0.0.0-dev", "dev"), ("1.0.0+build.5", "stable")]:
            bundle.validate_version(version, channel)

    def test_source_has_no_hand_written_version(self):
        with open(os.path.join(ROOT, "sdk", "version.lua"), encoding="utf-8") as fh:
            src = fh.read()
        self.assertIn('pcall(require, "sdk.build_info")', src)
        self.assertFalse(os.path.exists(os.path.join(ROOT, "sdk", "build_info.lua")),
                         "sdk/build_info.lua must be generated by the build, never committed")


@unittest.skipUnless(LUA, "lua5.2 not installed")
class BundleRunsTest(unittest.TestCase):
    """Run the bundle on reference Lua 5.2 with a stubbed print (mocked TTS)."""

    def run_bundle(self, path, extra=""):
        code = ('local out = {}; print = function(...) out[#out+1] = table.concat({...}, "\\t") end; '
                'dofile(%s); %s; io.write(table.concat(out, "\\n"))' % (json.dumps(path), extra))
        result = subprocess.run([LUA, "-e", code], stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                                universal_newlines=True)
        return result

    def test_bundle_loads_and_reports_injected_version(self):
        with TempDir() as out:
            build_repo(out, "3.1.4", "stable")
            result = self.run_bundle(os.path.join(out, "global.lua"), 'onLoad("")')
            self.assertEqual(0, result.returncode, result.stderr)
            self.assertEqual("[MeepleMesh] MeepleMesh 3.1.4 (stable) loaded", result.stdout.split("\n")[0])  # then the #91 load notice

    def test_bundle_does_not_need_runtime_require(self):
        with TempDir() as out:
            build_repo(out, "3.1.4", "stable")
            code = 'require = nil; package = nil; load = nil; loadstring = nil; dofile = nil; loadfile = nil'
            path = os.path.join(out, "global.lua")
            with open(path, encoding="utf-8") as fh:
                bundle_src = fh.read()
            script = os.path.join(out, "run.lua")
            with open(script, "w", encoding="utf-8") as fh:
                fh.write("local out = {}\nprint = function(s) out[#out+1] = s end\n" + code + "\n"
                         + "do\n" + bundle_src + "\nend\nonLoad('')\nio.write(out[1])\n")
            result = subprocess.run([LUA, script], stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                                    universal_newlines=True)
            self.assertEqual(0, result.returncode, result.stderr)
            self.assertIn("3.1.4", result.stdout)

    def test_bundle_includes_the_tictactoe_adapter(self):
        """Issue #10: the Global bundle (and so the release ZIP) carries the reference adapter."""
        with TempDir() as out:
            manifest = build_repo(out)
            modules = [m for t in manifest["targets"] for m in t["modules"]]
            for name in ("adapters.tictactoe.adapter", "adapters.tictactoe.board", "adapters.tictactoe.rules",
                         "adapters.tictactoe.tts_board", "adapters.tictactoe.panel_section"):
                self.assertIn(name, modules)
            with open(os.path.join(out, "global.lua"), encoding="utf-8") as fh:
                text = fh.read()
            # Built-in TTS objects only: no Workshop/Steam asset URLs anywhere in the bundle.
            self.assertNotIn("steamusercontent", text)


@unittest.skipUnless(LUA, "lua5.2 not installed")
class ControllerTargetTest(unittest.TestCase):
    """Issue #66: the controller object script for an existing mod."""

    def test_controller_is_generic_and_carries_the_panel(self):
        with TempDir() as out:
            manifest = build_repo(out, "1.2.3", "stable")
            controller = target_named(manifest, "controller")
            self.assertEqual("mod/controller.lua", controller["entry"])
            self.assertNotIn("ui", controller)  # nothing to paste into the mod's Global UI
            self.assertFalse(os.path.exists(os.path.join(out, "controller.xml")))
            modules = controller["modules"]
            self.assertFalse([m for m in modules if m.startswith("adapters.")], modules)
            for required in ("sdk.build_ui", "sdk.host.runtime", "sdk.host.generic_mode", "sdk.sandbox.adapter",
                             "sdk.ui.target"):
                self.assertIn(required, modules)
            self.assertNotIn("sdk.build_ui", target_named(manifest, "global")["modules"])
            self.assertNotIn("sdk.providers.mock_transport", modules)

    def test_build_ui_embeds_every_mod_xml_byte_for_byte(self):
        with TempDir() as root, TempDir() as out:
            xml = '<Panel id="mm_x">]] ]=] tricky</Panel>\n'
            write(root, "mod/global.lua", "function onLoad() end\n")
            write(root, "mod/global.xml", xml)
            write(root, "mod/controller.lua", 'local ui = require("sdk.build_ui")\n'
                                              'function onLoad() io.write(ui.global) end\n')
            bundle.build(root, out, syntax="off", log=quiet)
            result = subprocess.run([LUA, "-e", 'dofile(%s); onLoad()' % json.dumps(os.path.join(out, "controller.lua"))],
                                    stdout=subprocess.PIPE, stderr=subprocess.PIPE, universal_newlines=True)
            self.assertEqual(0, result.returncode, result.stderr)
            self.assertEqual(xml, result.stdout)

    def test_controller_bundle_runs_and_shows_the_panel_on_its_object(self):
        """Smoke run on Lua 5.2 (MOCK TTS: print, self and self.UI stubs; no Global UI to merge into)."""
        with TempDir() as out:
            build_repo(out, "3.1.4", "stable")
            code = (
                'local out, tables, attrs = {}, {}, {}\n'
                'print = function(s) out[#out+1] = s end\n'
                'local object_ui = { setXmlTable = function(t) tables[#tables+1] = t end,\n'
                '  setAttribute = function(id, a, v) attrs[#attrs+1] = id end, setValue = function() end }\n'
                'self = { getGUID = function() return "abc123" end, UI = object_ui }\n'
                'dofile(%s)\n'
                'onLoad("")\n'
                'local found = false\n'
                'local function walk(l) for _, e in ipairs(l) do\n'
                '  if e.attributes.id == "mm_toggle" then found = true end; walk(e.children) end end\n'
                'walk(tables[1])\n'
                'local loaded = nil; for _, l in ipairs(out) do if l:find("loaded$") then loaded = l end end\n'
                'io.write(loaded, "\\n", tostring(found), "\\n", tostring(#attrs > 0), "\\n", tostring(#onSave()), "\\n", table.concat(out, "|"))\n'
            ) % json.dumps(os.path.join(out, "controller.lua"))
            result = subprocess.run([LUA, "-e", code], stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                                    universal_newlines=True)
            self.assertEqual(0, result.returncode, result.stderr)
            lines = result.stdout.split("\n")
            self.assertEqual("[MeepleMesh] MeepleMesh 3.1.4 (stable) loaded", lines[0])
            self.assertEqual(["true", "true", "0"], lines[1:4])  # panel shown and updated; no JSON -> empty save
            self.assertIn("shown on the controller object instead", result.stdout + "".join(lines))


class UiXmlTest(unittest.TestCase):
    """mod/<target>.xml is copied next to the bundle and listed in the manifest."""

    def test_repo_global_xml_is_bundled_byte_for_byte(self):
        with TempDir() as out:
            manifest = build_repo(out, "1.2.3", "stable")
            ui = target_named(manifest, "global")["ui"]
            self.assertEqual({"source": "mod/global.xml", "file": "global.xml"},
                             {"source": ui["source"], "file": ui["file"]})
            data = read_bytes(os.path.join(out, "global.xml"))
            self.assertEqual(read_bytes(os.path.join(ROOT, "mod", "global.xml")).replace(b"\r\n", b"\n"), data)
            self.assertEqual(len(data), ui["bytes"])
            self.assertEqual(hashlib.sha256(data).hexdigest(), ui["sha256"])
            self.assertIn(b'visibility="Host"', data)

    def test_xml_is_normalised_and_reproducible(self):
        with TempDir() as root, TempDir() as a, TempDir() as b:
            write(root, "mod/global.lua", "function onLoad() end\n")
            write(root, "mod/global.xml", "<Panel id=\"p\"/>\r\n<Text/>")
            bundle.build(root, a, syntax="off", log=quiet)
            bundle.build(root, b, syntax="off", log=quiet)
            self.assertEqual(b'<Panel id="p"/>\n<Text/>\n', read_bytes(os.path.join(a, "global.xml")))
            for name in ("global.lua", "global.xml", "manifest.json"):
                self.assertEqual(read_bytes(os.path.join(a, name)), read_bytes(os.path.join(b, name)), name)

    def test_target_without_xml_has_no_ui_entry(self):
        with TempDir() as root, TempDir() as out:
            write(root, "mod/global.lua", "function onLoad() end\n")
            manifest = bundle.build(root, out, syntax="off", log=quiet)
            self.assertNotIn("ui", manifest["targets"][0])
            self.assertFalse(os.path.exists(os.path.join(out, "global.xml")))

    def test_xml_with_bom_is_rejected(self):
        with TempDir() as root, TempDir() as out:
            write(root, "mod/global.lua", "function onLoad() end\n")
            write(root, "mod/global.xml", "\ufeff<Panel/>\n")
            with self.assertRaises(bundle.BuildError):
                bundle.build(root, out, syntax="off", log=quiet)


class ResolutionTest(unittest.TestCase):
    """Bundler behaviour on small synthetic source trees."""

    def make_tree(self, root, files):
        for rel, text in files.items():
            write(root, rel, text)

    def test_resolves_nested_requires_sorted_and_once(self):
        with TempDir() as root, TempDir() as out:
            self.make_tree(root, {
                "mod/global.lua": 'local b = require("sdk.b")\nlocal a = require "sdk.a"\nfunction onLoad() end\n',
                "sdk/a.lua": "local b = require('sdk.b')\nreturn { b = b }\n",
                "sdk/b.lua": "-- require(\"sdk.not_real\") in a comment\nlocal s = [[require('x')]]\n"
                             "return { s = s }",
            })
            manifest = bundle.build(root, out, syntax="off", log=quiet)
            self.assertEqual(["sdk.a", "sdk.b"], manifest["targets"][0]["modules"])
            text = read_bytes(os.path.join(out, "global.lua")).decode("utf-8")
            self.assertLess(text.index('__mm_modules["sdk.a"]'), text.index('__mm_modules["sdk.b"]'))
            self.assertEqual(1, text.count('__mm_modules["sdk.b"] ='))
            self.assertIn("return { s = s }\nend\n", text)  # missing final newline is added

    def test_crlf_is_normalised(self):
        with TempDir() as root, TempDir() as out:
            self.make_tree(root, {"mod/global.lua": "local x = 1\r\nprint(x)\r\n"})
            bundle.build(root, out, syntax="off", log=quiet)
            self.assertNotIn(b"\r", read_bytes(os.path.join(out, "global.lua")))

    def assert_build_error(self, files, message):
        with TempDir() as root, TempDir() as out:
            self.make_tree(root, files)
            with self.assertRaises(bundle.BuildError) as ctx:
                bundle.build(root, out, syntax="off", log=quiet)
            self.assertIn(message, str(ctx.exception))

    def test_dynamic_require_is_rejected(self):
        self.assert_build_error({"mod/global.lua": 'local n = "sdk.a"\nlocal a = require(n)\n'},
                                "string literal")

    def test_missing_module_is_reported_with_location(self):
        self.assert_build_error({"mod/global.lua": '\nlocal a = require("sdk.missing")\n'},
                                "mod/global.lua:2: module 'sdk.missing' not found")

    def test_modules_outside_sdk_and_adapters_are_rejected(self):
        self.assert_build_error({"mod/global.lua": 'local a = require("socket")\n'}, "outside")

    def test_sdk_must_not_require_adapters(self):
        self.assert_build_error({
            "mod/global.lua": 'local a = require("sdk.a")\n',
            "sdk/a.lua": 'return require("adapters.root.rules")\n',
            "adapters/root/rules.lua": "return {}\n",
        }, "game-independent")

    def test_redefining_require_is_rejected(self):
        self.assert_build_error({"mod/global.lua": "local function require(x) return x end\n"},
                                "redefining require")

    def test_bom_and_shebang_are_rejected(self):
        self.assert_build_error({"mod/global.lua": "﻿print(1)\n"}, "byte order mark")
        self.assert_build_error({"mod/global.lua": "#!/usr/bin/lua\nprint(1)\n"}, "shebang")

    def test_unterminated_string_is_reported(self):
        self.assert_build_error({"mod/global.lua": 'local s = "abc\n'}, "unterminated string")

    def test_optional_missing_module_is_skipped(self):
        with TempDir() as root, TempDir() as out:
            self.make_tree(root, {"mod/global.lua": 'local ok, m = pcall(require, "sdk.optional")\n'})
            manifest = bundle.build(root, out, syntax="off", log=quiet)
            self.assertEqual([], manifest["targets"][0]["modules"])

    def test_no_entry_scripts(self):
        self.assert_build_error({"sdk/a.lua": "return {}\n"}, "no mod/ directory")
        self.assert_build_error({"mod/README.md": "x\n"}, "no entry scripts")

    @unittest.skipUnless(bundle.find_luac(), "luac5.2 not installed")
    def test_syntax_errors_fail_the_build(self):
        with TempDir() as root, TempDir() as out:
            # TTS lambda syntax (LUA-10) is not standard Lua and must not ship.
            self.make_tree(root, {"mod/global.lua": "local f = |x| x + 1\n"})
            with self.assertRaises(bundle.BuildError) as ctx:
                bundle.build(root, out, syntax="on", log=quiet)
            self.assertIn("syntax check failed", str(ctx.exception))

    def test_runtime_cycle_guard_is_in_prelude(self):
        self.assertIn("circular require", bundle.PRELUDE)


class CliTest(unittest.TestCase):
    def test_cli_reports_errors_without_traceback(self):
        script = os.path.join(ROOT, "tools", "build", "bundle.py")
        with TempDir() as out:
            result = subprocess.run(["python3", script, "--root", ROOT, "--out", out, "--version", "bad",
                                     "--channel", "stable"], stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                                    universal_newlines=True)
        self.assertEqual(1, result.returncode)
        self.assertIn("build error: version 'bad'", result.stderr)
        self.assertNotIn("Traceback", result.stderr)

    def test_cli_prints_bundle_size(self):
        script = os.path.join(ROOT, "tools", "build", "bundle.py")
        with TempDir() as out:
            result = subprocess.run(["python3", script, "--root", ROOT, "--out", out], stdout=subprocess.PIPE,
                                    universal_newlines=True, check=True)
        self.assertRegex(result.stdout, r"bundle size: \d+ bytes total in 2 target")


if __name__ == "__main__":
    unittest.main()
