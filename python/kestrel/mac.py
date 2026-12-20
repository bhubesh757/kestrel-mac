"""The real Mac for the Python version: screenshots (screencapture + sips), input (Quartz CGEvent),
accessibility facts (ApplicationServices) and opening apps (`open -a`).

Needs: pip install pyobjc-framework-Quartz pyobjc-framework-ApplicationServices
Permissions: the terminal app you run Kestrel from needs Accessibility and Screen Recording.
"""

from __future__ import annotations

import os
import re
import subprocess
import tempfile
import time
from pathlib import Path

import Quartz  # type: ignore
from AppKit import NSEvent, NSScreen, NSWorkspace  # type: ignore
from ApplicationServices import (  # type: ignore
    AXIsProcessTrusted,
    AXUIElementCopyAttributeValue,
    AXUIElementCopyElementAtPosition,
    AXUIElementCreateApplication,
    AXUIElementCreateSystemWide,
)

from .commands import KEY_CODES, Chord
from .gate import Element, GateContext, url_scheme
from .prompt import Rect, Snapshot

MAX_SIDE = 1366
FOLDERS = {"downloads": "~/Downloads", "documents": "~/Documents", "desktop": "~/Desktop",
           "applications": "/Applications", "pictures": "~/Pictures", "movies": "~/Movies",
           "music": "~/Music", "home": "~"}


def _ax(el, attr):
    err, value = AXUIElementCopyAttributeValue(el, attr, None)
    return value if err == 0 else None


def _element_info(el) -> Element | None:
    if el is None:
        return None
    role = _ax(el, "AXRole") or ""
    subrole = _ax(el, "AXSubrole")
    secure = role == "AXSecureTextField" or subrole == "AXSecureTextField"
    name = ""
    for attr in ("AXTitle", "AXDescription", "AXPlaceholderValue", "AXHelp"):
        v = _ax(el, attr)
        if isinstance(v, str) and v.strip():
            name = v
            break
    if not name and not secure:  # never read a password field's value
        v = _ax(el, "AXValue")
        if isinstance(v, str):
            name = v
    return Element(role=role, name=name[:200], subrole=subrole, secure=secure)


class MacDesktop:
    def __init__(self) -> None:
        self.src = Quartz.CGEventSourceCreate(Quartz.kCGEventSourceStateHIDSystemState)

    # Snapshot ---------------------------------------------------------------

    def snapshot(self) -> Snapshot:
        if hasattr(Quartz, "CGPreflightScreenCaptureAccess") and not Quartz.CGPreflightScreenCaptureAccess():
            raise RuntimeError("Allow Screen Recording for your terminal app in System Settings › Privacy & Security, "
                               "then restart the terminal.")
        b = Quartz.CGDisplayBounds(Quartz.CGMainDisplayID())
        display = Rect(b.origin.x, b.origin.y, b.size.width, b.size.height)
        with tempfile.TemporaryDirectory() as d:
            path = Path(d) / "shot.jpg"
            subprocess.run(["screencapture", "-x", "-m", "-C", "-t", "jpg", str(path)], check=True, timeout=15)
            subprocess.run(["sips", "-Z", str(MAX_SIDE), "-s", "formatOptions", "65", str(path)],
                           check=True, timeout=15, capture_output=True)
            out = subprocess.run(["sips", "-g", "pixelWidth", "-g", "pixelHeight", str(path)],
                                 check=True, capture_output=True, text=True).stdout
            w = int(re.search(r"pixelWidth: (\d+)", out).group(1))
            h = int(re.search(r"pixelHeight: (\d+)", out).group(1))
            jpeg = path.read_bytes()
        app = NSWorkspace.sharedWorkspace().frontmostApplication()
        focused = None
        if AXIsProcessTrusted() and app is not None:
            ax_app = AXUIElementCreateApplication(app.processIdentifier())
            focused = _element_info(_ax(ax_app, "AXFocusedUIElement"))
        loc = NSEvent.mouseLocation()
        primary_h = NSScreen.screens()[0].frame().size.height
        return Snapshot(jpeg, w, h, display, app.localizedName() if app else "unknown",
                        app.bundleIdentifier() if app else None, focused, [], (loc.x, primary_h - loc.y))

    # Gate context -----------------------------------------------------------

    def gate_context(self, cmd, snap: Snapshot) -> GateContext:
        app = NSWorkspace.sharedWorkspace().frontmostApplication()
        ctx = GateContext(app.localizedName() if app else snap.app_name, app.bundleIdentifier() if app else None)
        if not AXIsProcessTrusted():
            return ctx
        if app is not None:
            ctx.focused = _element_info(_ax(AXUIElementCreateApplication(app.processIdentifier()), "AXFocusedUIElement"))
        p = cmd.target_point
        if p is not None:
            x, y = snap.mapper.to_screen(*p)
            err, hit = AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(), x, y, None)
            el = hit if err == 0 else None
            for _ in range(4):  # walk up to a named control
                info = _element_info(el)
                if info is None:
                    break
                if info.name and info.role in ("AXButton", "AXLink", "AXMenuItem", "AXCheckBox", "AXRadioButton",
                                               "AXPopUpButton", "AXMenuButton", "AXStaticText", "AXImage"):
                    ctx.target = info
                    break
                el = _ax(el, "AXParent")
        return ctx

    # Perform ----------------------------------------------------------------

    def perform(self, cmd, snap: Snapshot) -> None:
        v, m = cmd.verb, snap.mapper
        if v == "open":
            return self.open(cmd.text)
        if not AXIsProcessTrusted():
            raise RuntimeError("Allow Accessibility for your terminal app in System Settings › Privacy & Security.")
        if v == "move":
            self._mouse(Quartz.kCGEventMouseMoved, m.to_screen(*cmd.args), Quartz.kCGMouseButtonLeft)
        elif v == "click":
            x, y, button, count = cmd.args
            self.click(m.to_screen(x, y), button, count)
        elif v == "drag":
            self.drag(m.to_screen(*cmd.args[:2]), m.to_screen(*cmd.args[2:]))
        elif v == "scroll":
            x, y, dx, dy = cmd.args
            self.scroll(m.to_screen(x, y), dx, dy)
        elif v == "type":
            self.type(cmd.text)
        elif v == "press":
            self.press(cmd.args[0])
        else:
            raise RuntimeError("element commands need the Swift app; use coordinates here")

    def _mouse(self, kind, p, button, click_state=None):
        e = Quartz.CGEventCreateMouseEvent(self.src, kind, p, button)
        if click_state:
            Quartz.CGEventSetIntegerValueField(e, Quartz.kCGMouseEventClickState, click_state)
        Quartz.CGEventPost(Quartz.kCGHIDEventTap, e)

    def click(self, p, button="left", count=1):
        down, up, b = {
            "left": (Quartz.kCGEventLeftMouseDown, Quartz.kCGEventLeftMouseUp, Quartz.kCGMouseButtonLeft),
            "right": (Quartz.kCGEventRightMouseDown, Quartz.kCGEventRightMouseUp, Quartz.kCGMouseButtonRight),
            "middle": (Quartz.kCGEventOtherMouseDown, Quartz.kCGEventOtherMouseUp, Quartz.kCGMouseButtonCenter),
        }[button]
        self._mouse(Quartz.kCGEventMouseMoved, p, b)
        time.sleep(0.04)
        for i in range(1, max(1, min(count, 3)) + 1):
            self._mouse(down, p, b, i)
            self._mouse(up, p, b, i)
            time.sleep(0.045)

    def drag(self, a, b):
        self._mouse(Quartz.kCGEventMouseMoved, a, Quartz.kCGMouseButtonLeft)
        self._mouse(Quartz.kCGEventLeftMouseDown, a, Quartz.kCGMouseButtonLeft)
        time.sleep(0.08)
        for i in range(1, 17):
            t = i / 16
            p = (a[0] + (b[0] - a[0]) * t, a[1] + (b[1] - a[1]) * t)
            self._mouse(Quartz.kCGEventLeftMouseDragged, p, Quartz.kCGMouseButtonLeft)
            time.sleep(0.015)
        self._mouse(Quartz.kCGEventLeftMouseUp, b, Quartz.kCGMouseButtonLeft)

    def scroll(self, p, dx, dy):
        self._mouse(Quartz.kCGEventMouseMoved, p, Quartz.kCGMouseButtonLeft)
        while dx or dy:
            sx, sy = max(-120, min(120, dx)), max(-120, min(120, dy))
            e = Quartz.CGEventCreateScrollWheelEvent(self.src, Quartz.kCGScrollEventUnitPixel, 2, -sy, -sx)
            Quartz.CGEventPost(Quartz.kCGHIDEventTap, e)
            dx, dy = dx - sx, dy - sy
            time.sleep(0.016)

    def press(self, chord: Chord):
        flags = 0
        for mod, mask in (("cmd", Quartz.kCGEventFlagMaskCommand), ("shift", Quartz.kCGEventFlagMaskShift),
                          ("option", Quartz.kCGEventFlagMaskAlternate), ("ctrl", Quartz.kCGEventFlagMaskControl),
                          ("fn", Quartz.kCGEventFlagMaskSecondaryFn)):
            if mod in chord.modifiers:
                flags |= mask
        code = KEY_CODES[chord.key]
        for down in (True, False):
            e = Quartz.CGEventCreateKeyboardEvent(self.src, code, down)
            Quartz.CGEventSetFlags(e, flags)
            Quartz.CGEventPost(Quartz.kCGHIDEventTap, e)
            time.sleep(0.02)

    def type(self, text: str):
        chunk = ""

        def flush():
            nonlocal chunk
            if chunk:
                for down in (True, False):
                    e = Quartz.CGEventCreateKeyboardEvent(self.src, 0, down)
                    Quartz.CGEventSetFlags(e, 0)
                    Quartz.CGEventKeyboardSetUnicodeString(e, len(chunk.encode("utf-16-le")) // 2, chunk)
                    Quartz.CGEventPost(Quartz.kCGHIDEventTap, e)
                time.sleep(0.012)
                chunk = ""

        for ch in text:
            if ch == "\n":
                flush()
                self.press(Chord("return"))
            elif ch == "\t":
                flush()
                self.press(Chord("tab"))
            else:
                chunk += ch
                if len(chunk) >= 8:
                    flush()
        flush()

    def open(self, target: str):
        t = target.strip()
        key = t.lower()
        if url_scheme(t) is not None and not t.startswith("/"):
            subprocess.run(["open", t], check=True, timeout=15)
        elif key in FOLDERS:
            subprocess.run(["open", os.path.expanduser(FOLDERS[key])], check=True, timeout=15)
        elif t.startswith(("/", "~")):
            path = os.path.expanduser(t)
            if not os.path.exists(path):
                raise RuntimeError(f"{t} doesn't exist")
            subprocess.run(["open", path], check=True, timeout=15)
        else:
            r = subprocess.run(["open", "-a", t], capture_output=True, text=True, timeout=15)
            if r.returncode != 0:
                raise RuntimeError(f"Couldn't find the app {t}")
        time.sleep(0.6)
