"""mac.py, cli.py and voice.py without a Mac: pyobjc modules are stubbed in sys.modules before import."""

import importlib
import io
import json
import os
import sys
import tempfile
import types
import unittest
from contextlib import redirect_stdout
from pathlib import Path
from unittest import mock

from kestrel import cli, voice
from kestrel.agent import Outcome
from kestrel.commands import Chord, parse
from kestrel.prompt import Rect, Snapshot

STUBS = {name: mock.MagicMock(name=name) for name in ("Quartz", "AppKit", "ApplicationServices")}
with mock.patch.dict(sys.modules, STUBS):
    sys.modules.pop("kestrel.mac", None)
    mac = importlib.import_module("kestrel.mac")


def quartz():
    q = mock.MagicMock(name="Quartz")
    q.kCGEventFlagMaskCommand, q.kCGEventFlagMaskShift = 1 << 20, 1 << 17
    q.kCGEventFlagMaskAlternate, q.kCGEventFlagMaskControl, q.kCGEventFlagMaskSecondaryFn = 1 << 19, 1 << 18, 1 << 23
    return q


def snap():
    return Snapshot(b"", 100, 100, Rect(0, 0, 1000, 1000), "Notes")


class MacTestCase(unittest.TestCase):
    def setUp(self):
        self.q = quartz()
        for p in (mock.patch.object(mac, "Quartz", self.q), mock.patch("kestrel.mac.time.sleep")):
            p.start()
            self.addCleanup(p.stop)
        self.desk = mac.MacDesktop()


class MacOpenTests(MacTestCase):
    def run_open(self, target, returncode=0):
        with mock.patch("kestrel.mac.subprocess.run") as run:
            run.return_value = types.SimpleNamespace(returncode=returncode)
            self.desk.open(target)
        return [c.args[0] for c in run.call_args_list]

    def test_links_open_with_open(self):
        self.assertEqual(self.run_open("https://example.com"), [["open", "https://example.com"]])
        self.assertEqual(self.run_open("mailto:a@b.c"), [["open", "mailto:a@b.c"]])
        # Opened as a link here, so the gate must treat it as one too (it confirms "s3:" links).
        self.assertEqual(self.run_open("s3:bucket"), [["open", "s3:bucket"]])

    def test_folders_paths_and_apps(self):
        self.assertEqual(self.run_open("Downloads"), [["open", os.path.expanduser("~/Downloads")]])
        self.assertEqual(self.run_open("home"), [["open", os.path.expanduser("~")]])
        with tempfile.TemporaryDirectory() as d:
            self.assertEqual(self.run_open(d), [["open", d]])
        with self.assertRaises(RuntimeError):
            self.run_open("/no/such/place/kestrel")
        self.assertEqual(self.run_open("  Safari "), [["open", "-a", "Safari"]])
        with self.assertRaises(RuntimeError) as cm:
            self.run_open("NoSuchApp", returncode=1)
        self.assertIn("Couldn't find the app NoSuchApp", str(cm.exception))


class MacInputTests(MacTestCase):
    def test_perform_needs_accessibility_except_open(self):
        with mock.patch.object(mac, "AXIsProcessTrusted", return_value=False), \
                mock.patch.object(self.desk, "open") as op:
            self.desk.perform(parse('open "Notes"'), snap())
            op.assert_called_once_with("Notes")
            with self.assertRaises(RuntimeError) as cm:
                self.desk.perform(parse("click 1 1"), snap())
        self.assertIn("Accessibility", str(cm.exception))

    def test_perform_routes_and_maps_grid(self):
        with mock.patch.object(mac, "AXIsProcessTrusted", return_value=True):
            for name in ("click", "drag", "scroll", "type", "press"):
                setattr(self.desk, name, mock.MagicMock())
            self.desk.perform(parse("click 500 250 right x2"), snap())
            self.desk.click.assert_called_once_with((500.0, 250.0), "right", 2)
            self.desk.perform(parse("drag 0 0 1000 1000"), snap())
            self.desk.drag.assert_called_once_with((0.0, 0.0), (1000.0, 1000.0))
            self.desk.perform(parse("scroll 100 100 0 -300"), snap())
            self.desk.scroll.assert_called_once_with((100.0, 100.0), 0, -300)
            self.desk.perform(parse('type "hi"'), snap())
            self.desk.type.assert_called_once_with("hi")
            self.desk.perform(parse("press cmd+l"), snap())
            self.desk.press.assert_called_once_with(Chord("l", frozenset({"cmd"})))
            for line in ("press #1", 'type #1 "x"', "focus #1"):
                with self.assertRaises(RuntimeError):
                    self.desk.perform(parse(line), snap())

    def test_press_sets_flags_and_key_code(self):
        self.desk.press(Chord.parse("cmd+shift+t"))
        codes = [c.args[1:] for c in self.q.CGEventCreateKeyboardEvent.call_args_list]
        self.assertEqual(codes, [(17, True), (17, False)])
        flags = {c.args[1] for c in self.q.CGEventSetFlags.call_args_list}
        self.assertEqual(flags, {(1 << 20) | (1 << 17)})

    def test_type_chunks_and_newlines(self):
        self.desk.type("hello world!\nx\ty")
        strings = [c.args[2] for c in self.q.CGEventKeyboardSetUnicodeString.call_args_list]
        self.assertEqual(strings, ["hello wo", "hello wo", "rld!", "rld!", "x", "x", "y", "y"])
        keys = [c.args[1] for c in self.q.CGEventCreateKeyboardEvent.call_args_list if c.args[1] != 0]
        self.assertEqual(keys, [36, 36, 48, 48])  # return, tab

    def test_scroll_steps_and_click_count(self):
        self.desk.scroll((5, 5), 0, 300)
        steps = [c.args[3] for c in self.q.CGEventCreateScrollWheelEvent.call_args_list]
        self.assertEqual(steps, [-120, -120, -60])
        self.desk.click((1, 1), "left", 9)
        downs = [c for c in self.q.CGEventCreateMouseEvent.call_args_list if c.args[1] == self.q.kCGEventLeftMouseDown]
        self.assertEqual(len(downs), 3)


class MacAccessibilityTests(MacTestCase):
    def ax(self, el, attr):
        return el.get(attr) if isinstance(el, dict) else None

    def test_secure_field_value_never_read(self):
        with mock.patch.object(mac, "_ax", self.ax):
            info = mac._element_info({"AXRole": "AXSecureTextField", "AXValue": "hunter2"})
            self.assertEqual((info.secure, info.name), (True, ""))
            info = mac._element_info({"AXRole": "AXTextField", "AXValue": "draft text"})
            self.assertEqual((info.secure, info.name), (False, "draft text"))
            info = mac._element_info({"AXRole": "AXButton", "AXTitle": "  ", "AXDescription": "Send"})
            self.assertEqual(info.name, "Send")
            self.assertIsNone(mac._element_info(None))

    def test_gate_context_walks_up_to_named_control(self):
        button = {"AXRole": "AXButton", "AXTitle": "Send"}
        leaf = {"AXRole": "AXGroup", "AXParent": button}
        focused = {"AXRole": "AXTextArea", "AXValue": "hello"}
        app = mock.MagicMock()
        app.localizedName.return_value, app.bundleIdentifier.return_value = "Mail", "com.apple.mail"
        with mock.patch.object(mac, "_ax", self.ax), \
                mock.patch.object(mac, "NSWorkspace") as ws, \
                mock.patch.object(mac, "AXIsProcessTrusted", return_value=True), \
                mock.patch.object(mac, "AXUIElementCreateApplication", return_value={"AXFocusedUIElement": focused}), \
                mock.patch.object(mac, "AXUIElementCopyElementAtPosition", return_value=(0, leaf)) as hit:
            ws.sharedWorkspace.return_value.frontmostApplication.return_value = app
            ctx = self.desk.gate_context(parse("click 500 500"), snap())
            self.assertEqual((ctx.app_name, ctx.bundle_id, ctx.target.name, ctx.focused.role),
                             ("Mail", "com.apple.mail", "Send", "AXTextArea"))
            self.assertEqual(hit.call_args.args[1:3], (500.0, 500.0))
            self.assertIsNone(self.desk.gate_context(parse('type "x"'), snap()).target)

    def test_gate_context_without_accessibility(self):
        with mock.patch.object(mac, "NSWorkspace") as ws, mock.patch.object(mac, "AXIsProcessTrusted", return_value=False):
            ws.sharedWorkspace.return_value.frontmostApplication.return_value = None
            ctx = self.desk.gate_context(parse("click 1 1"), snap())
        self.assertEqual((ctx.app_name, ctx.focused, ctx.target), ("Notes", None, None))


class CliHelperTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        p = mock.patch.object(cli, "SETTINGS", Path(self.tmp.name) / ".kestrel" / "settings.json")
        p.start()
        self.addCleanup(p.stop)

    def test_settings_round_trip_and_bad_files(self):
        self.assertEqual(cli.load_settings(), {})
        cli.save_settings({"model": "gemini-2.0-flash", "speak": True})
        self.assertEqual(cli.load_settings(), {"model": "gemini-2.0-flash", "speak": True})
        self.assertEqual(cli.SETTINGS.parent.stat().st_mode & 0o777, 0o700)
        for text in ("{broken", "[1, 2]", '"text"', "null"):
            cli.SETTINGS.write_text(text)
            self.assertEqual(cli.load_settings(), {}, text)

    def test_max_steps(self):
        self.assertEqual(cli.max_steps({}), 25)
        self.assertEqual(cli.max_steps({"max_steps": "40"}), 40)
        self.assertEqual(cli.max_steps({"max_steps": "lots"}), 25)
        self.assertEqual(cli.max_steps({"max_steps": None}), 25)

    def test_keys(self):
        ring = types.SimpleNamespace(get_password=mock.Mock(return_value="from-keychain"), set_password=mock.Mock())
        with mock.patch.dict(os.environ, {"GEMINI_API_KEY": "from-env"}):
            self.assertEqual(cli.get_key(), "from-env")
        with mock.patch.dict(os.environ), mock.patch.dict(sys.modules, {"keyring": ring}):
            os.environ.pop("GEMINI_API_KEY", None)
            self.assertEqual(cli.get_key(), "from-keychain")
            ring.get_password.assert_called_with(cli.SERVICE, cli.ACCOUNT)
            self.assertTrue(cli.save_key("  new-key \n"))
            ring.set_password.assert_called_with(cli.SERVICE, cli.ACCOUNT, "new-key")
        with mock.patch.dict(os.environ), mock.patch.dict(sys.modules, {"keyring": None}):
            os.environ.pop("GEMINI_API_KEY", None)
            self.assertIsNone(cli.get_key())
            with redirect_stdout(io.StringIO()) as out:
                self.assertFalse(cli.save_key("k"))
            self.assertIn("Couldn't save to the Keychain", out.getvalue())

    def test_confirm(self):
        for answer, want in (("yes", True), (" Y ", True), ("YES", True), ("no", False), ("", False), ("sure", False)):
            with mock.patch("builtins.input", return_value=answer), redirect_stdout(io.StringIO()) as out:
                self.assertEqual(cli.confirm("Click \u201cSend\u201d", "It can send."), want, answer)
            self.assertIn("Allow this step?", out.getvalue())
            self.assertIn("It can send.", out.getvalue())
        with mock.patch("builtins.input", side_effect=EOFError), redirect_stdout(io.StringIO()):
            self.assertFalse(cli.confirm("a", "b"))

    def test_show(self):
        with redirect_stdout(io.StringIO()) as out:
            cli.show("say", "Hello")
            cli.show("status", "Thinking")
            cli.show("action", "Click")
            cli.show("weird", "x")
        text = out.getvalue()
        self.assertIn("Kestrel: Hello", text)
        self.assertIn("\u2026 Thinking", text)
        self.assertIn("\u00b7 Click", text)
        self.assertIn("\u00b7 x", text)

    def test_failsafe_stops_agent_in_corner(self):
        frame = types.SimpleNamespace(size=types.SimpleNamespace(height=900.0))
        appkit = types.SimpleNamespace(
            NSScreen=types.SimpleNamespace(screens=lambda: [types.SimpleNamespace(frame=lambda: frame)]),
            NSEvent=types.SimpleNamespace(mouseLocation=lambda: types.SimpleNamespace(x=1.0, y=899.0)))
        agent = mock.Mock()
        with mock.patch.dict(sys.modules, {"AppKit": appkit}):
            cli.Failsafe(agent).run()
        agent.stop.assert_called_once()


class CliMainTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        fake_mac = types.ModuleType("kestrel.mac")
        fake_mac.MacDesktop = mock.Mock(name="MacDesktop")
        for p in (mock.patch.object(cli, "SETTINGS", Path(self.tmp.name) / ".kestrel" / "settings.json"),
                  mock.patch.dict(sys.modules, {"kestrel.mac": fake_mac, "keyring": None}),
                  mock.patch.dict(os.environ, {"GEMINI_API_KEY": "AIza-test"}),
                  mock.patch.object(cli, "Failsafe")):
            p.start()
            self.addCleanup(p.stop)

    def main(self, *lines):
        with mock.patch("builtins.input", side_effect=list(lines)), redirect_stdout(io.StringIO()) as out:
            code = cli.main()
        return code, out.getvalue()

    def test_slash_commands(self):
        with mock.patch.object(cli.GeminiClient, "list_models", return_value=["gemini-a", "gemini-b"]) as lm:
            code, out = self.main("/models", "/model gemini-2.0-flash", "/model bad/name", "/lang Tamil",
                                  "/speak", "/help", "", "/quit")
        self.assertEqual(code, 0)
        lm.assert_called_once()
        self.assertIn("gemini-a\ngemini-b", out)
        self.assertIn("Model: gemini-2.0-flash", out)
        self.assertIn("(use /model NAME to change)", out)
        self.assertIn("Language hint: Tamil", out)
        self.assertIn("Spoken replies on.", out)
        self.assertIn("/v   talk", out)
        saved = json.loads(cli.SETTINGS.read_text())
        self.assertEqual(saved, {"model": "gemini-2.0-flash", "language": "Tamil", "speak": True})

    def test_eof_and_ctrl_c_exit(self):
        self.assertEqual(self.main(EOFError())[0], 0)
        self.assertEqual(self.main(KeyboardInterrupt())[0], 0)

    def test_task_runs_agent_and_keeps_conversation(self):
        runs = []

        class FakeAgent:
            def __init__(self, client, desktop, confirm, on_event, config):
                self.config = config

            def run(self, task, conversation):
                runs.append((task, list(conversation), self.config.max_turns))
                return Outcome("done", "Opened Notes") if task == "open notes" else Outcome("out_of_steps", "3")

            def stop(self):
                pass

        cli.save_settings({"max_steps": "3"})
        with mock.patch.object(cli, "Agent", FakeAgent):
            code, out = self.main("open notes", "keep going", "/quit")
        self.assertEqual(code, 0)
        self.assertEqual(runs[0], ("open notes", [], 3))
        self.assertEqual(runs[1][1], ["User: open notes", "Kestrel (done): Opened Notes"])
        self.assertIn("Kestrel: Opened Notes", out)
        self.assertIn("I stopped after 3 steps without finishing.", out)

    def test_no_key(self):
        os.environ.pop("GEMINI_API_KEY")
        with mock.patch.object(cli, "Agent") as agent:
            _, out = self.main("open notes", "/quit")
        agent.assert_not_called()
        self.assertIn("No Gemini key yet.", out)
        self.assertIn("Add your Gemini key first: /key", out)


class VoiceTests(unittest.TestCase):
    def test_speak_uses_say_and_swallows_errors(self):
        with mock.patch("kestrel.voice.subprocess.Popen") as popen:
            voice.speak("x" * 1500)
        self.assertEqual(popen.call_args.args[0], ["say", "x" * 1000])
        with mock.patch("kestrel.voice.subprocess.Popen", side_effect=OSError("no say")):
            voice.speak("hi")  # no exception


if __name__ == "__main__":
    unittest.main()
