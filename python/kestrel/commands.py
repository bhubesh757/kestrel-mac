"""Command grammar (same as the Swift app): one command per line, 0-1000 grid coordinates.

Adapted from freefall's planner protocol (MIT, github.com/walidboulanouar/freefall).
"""

from __future__ import annotations

import math
from dataclasses import dataclass, field

GRID_MAX = 1000
MAX_TEXT = 2000

MODIFIERS = {
    "cmd": "cmd", "command": "cmd", "meta": "cmd", "super": "cmd",
    "shift": "shift",
    "option": "option", "opt": "option", "alt": "option",
    "ctrl": "ctrl", "control": "ctrl",
    "fn": "fn",
}
PRINT_ORDER = ["ctrl", "option", "shift", "cmd", "fn"]

# macOS virtual key codes (ANSI).
KEY_CODES = {
    "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9,
    "b": 11, "q": 12, "w": 13, "e": 14, "r": 15, "y": 16, "t": 17,
    "1": 18, "2": 19, "3": 20, "4": 21, "6": 22, "5": 23, "=": 24, "9": 25, "7": 26,
    "-": 27, "8": 28, "0": 29, "]": 30, "o": 31, "u": 32, "[": 33, "i": 34, "p": 35,
    "return": 36, "l": 37, "j": 38, "'": 39, "k": 40, ";": 41, "\\": 42, ",": 43,
    "/": 44, "n": 45, "m": 46, ".": 47, "tab": 48, "space": 49, "`": 50,
    "delete": 51, "escape": 53, "enter": 76,
    "f1": 122, "f2": 120, "f3": 99, "f4": 118, "f5": 96, "f6": 97, "f7": 98, "f8": 100,
    "f9": 101, "f10": 109, "f11": 103, "f12": 111,
    "home": 115, "pageup": 116, "forwarddelete": 117, "end": 119, "pagedown": 121,
    "left": 123, "right": 124, "down": 125, "up": 126,
}
KEY_ALIASES = {
    "esc": "escape", "backspace": "delete", "del": "forwarddelete", "ret": "return",
    "comma": ",", "period": ".", "slash": "/", "minus": "-", "equal": "=", "equals": "=",
    "semicolon": ";", "quote": "'", "backslash": "\\", "grave": "`",
    "leftbracket": "[", "rightbracket": "]", "arrowleft": "left", "arrowright": "right",
    "arrowup": "up", "arrowdown": "down", "page_up": "pageup", "page_down": "pagedown",
}


def canonical_key(name: str) -> str | None:
    n = name.lower()
    if n in KEY_CODES:
        return n
    return KEY_ALIASES.get(n)


@dataclass(frozen=True)
class Chord:
    key: str
    modifiers: frozenset = field(default_factory=frozenset)

    def __str__(self) -> str:
        return "+".join([m for m in PRINT_ORDER if m in self.modifiers] + [self.key])

    @staticmethod
    def parse(text: str) -> "Chord | None":
        parts = text.lower().split("+")
        if not parts or any(p == "" for p in parts):
            return None
        mods = set()
        for p in parts[:-1]:
            m = MODIFIERS.get(p)
            if m is None:
                return None
            mods.add(m)
        key = canonical_key(parts[-1])
        if key is None:
            return None
        return Chord(key, frozenset(mods))


@dataclass(frozen=True)
class Command:
    """verb is one of: move click drag scroll type press press_el type_el focus_el open wait say ask note done."""

    verb: str
    args: tuple = ()
    text: str = ""

    ACTIONLESS = ("say", "ask", "note", "done", "wait")

    @property
    def is_action(self) -> bool:
        return self.verb not in self.ACTIONLESS

    @property
    def element_id(self) -> int | None:
        return self.args[0] if self.verb in ("press_el", "type_el", "focus_el") else None

    @property
    def target_point(self) -> tuple[int, int] | None:
        if self.verb == "click":
            return self.args[0], self.args[1]
        if self.verb == "drag":
            return self.args[2], self.args[3]
        return None

    @property
    def line(self) -> str:
        v, a = self.verb, self.args
        if v == "click":
            x, y, button, count = a
            if count == 2 and button == "left":
                return f"double {x} {y}"
            s = f"click {x} {y}"
            if button != "left":
                s += f" {button}"
            if count > 1:
                s += f" x{count}"
            return s
        if v in ("move", "drag", "scroll"):
            return " ".join([v, *map(str, a)])
        if v == "wait":
            return f"wait {a[0]}"
        if v == "press":
            return f"press {a[0]}"
        if v == "press_el":
            return f"press #{a[0]}"
        if v == "focus_el":
            return f"focus #{a[0]}"
        if v == "type_el":
            return f"type #{a[0]} {quote(self.text)}"
        return f"{v} {quote(self.text)}"


def quote(s: str) -> str:
    out = s.replace("\\", "\\\\").replace('"', '\\"').replace("\n", "\\n").replace("\t", "\\t")
    return f'"{out}"'


class Invalid(str):
    """A line that could not be parsed; the string is the reason."""


SKIP = None


def tokenize(line: str) -> list[tuple[str, str]] | None:
    """Tokens as (kind, text) with kind 'w' (word) or 'q' (quoted). None on unbalanced quotes."""
    tokens: list[tuple[str, str]] = []
    i, n = 0, len(line)
    while i < n:
        c = line[i]
        if c in " \t":
            i += 1
            continue
        if c in '"\u201c':
            # A straight quote closes only on a straight quote, so curly quotes inside "..." are text;
            # a curly open quote closes on either.
            closers = '"' if c == '"' else '"\u201d'
            i += 1
            buf = []
            closed = False
            while i < n:
                d = line[i]
                if d == "\\" and i + 1 < n:
                    e = line[i + 1]
                    buf.append({"n": "\n", "t": "\t", '"': '"', "\\": "\\"}.get(e, "\\" + e))
                    i += 2
                    continue
                if d in closers:
                    closed = True
                    i += 1
                    break
                buf.append(d)
                i += 1
            if not closed:
                return None
            tokens.append(("q", "".join(buf)))
            continue
        j = i
        while j < n and line[j] not in " \t":
            j += 1
        tokens.append(("w", line[i:j]))
        i = j
    return tokens


def _swift_int(t: str) -> int | None:
    """Swift's Int(String): optional sign, ASCII digits only, 64-bit range; None otherwise."""
    body = t[1:] if t[:1] in ("+", "-") else t
    if not body or not body.isascii() or not body.isdigit():
        return None
    v = int(t)
    return v if -(2**63) <= v < 2**63 else None


def _swift_double(t: str) -> float | None:
    """Swift's Double(String) for a finite number (decimal or 0x hex), None otherwise."""
    if not t or not t.isascii() or t != t.strip() or "_" in t:
        return None
    try:
        d = float(t)
    except ValueError:
        try:
            d = float.fromhex(t) if "0x" in t.lower() else None
        except (ValueError, OverflowError):
            d = None
    return d if d is not None and math.isfinite(d) else None


def _round(d: float) -> int:
    """Swift's .rounded(): halves go away from zero (Python's round() goes to even)."""
    return int(math.copysign(math.floor(abs(d) + 0.5), d))


def _ints(args, n):
    if len(args) != n:
        return None
    out = []
    for kind, t in args:
        d = _swift_double(t) if kind == "w" else None
        if d is None or abs(d) >= 2**62:
            return None
        out.append(_round(d))
    return out


def _on_grid(vals) -> bool:
    return all(0 <= v <= GRID_MAX for v in vals)


def _element(tok) -> int | None:
    kind, t = tok
    if kind == "w" and t.startswith("#"):
        n = _swift_int(t[1:])
        if n is not None and n >= 0:
            return n
    return None


def parse(raw: str):
    """Returns a Command, SKIP (None) for blank/noise lines, or Invalid(reason)."""
    line = raw.strip()
    if not line or line.startswith("```") or line.startswith("//"):
        return SKIP
    for bullet in ("- ", "* ", "\u2022 "):
        if line.startswith(bullet):
            line = line[len(bullet):].strip()
    toks = tokenize(line)
    if toks is None:
        return Invalid("unbalanced quotes")
    if not toks or toks[0][0] != "w":
        return Invalid("a line must start with a command word")
    verb, args = toks[0][1].lower(), toks[1:]

    def text_ok(t):
        return None if len(t) <= MAX_TEXT else Invalid(f"text longer than {MAX_TEXT} characters")

    if verb == "move":
        p = _ints(args, 2)
        if p is None:
            return Invalid("move needs X Y")
        return Command("move", tuple(p)) if _on_grid(p) else Invalid("coordinates must be on the 0-1000 grid")
    if verb == "click":
        p = _ints(args[:2], 2) if len(args) >= 2 else None
        if p is None:
            return Invalid("click needs X Y")
        if not _on_grid(p):
            return Invalid("coordinates must be on the 0-1000 grid")
        button, count = "left", 1
        for kind, w in args[2:]:
            w = w.lower()
            if w in ("left", "right", "middle"):
                button = w
            elif w.startswith("x") and _swift_int(w[1:]) in (1, 2, 3):
                count = _swift_int(w[1:])
            else:
                return Invalid(f"unknown click option {w}")
        return Command("click", (p[0], p[1], button, count))
    if verb == "double":
        p = _ints(args, 2)
        if p is None:
            return Invalid("double needs X Y")
        return Command("click", (p[0], p[1], "left", 2)) if _on_grid(p) else Invalid("coordinates must be on the 0-1000 grid")
    if verb == "drag":
        p = _ints(args, 4)
        if p is None:
            return Invalid("drag needs X1 Y1 X2 Y2")
        return Command("drag", tuple(p)) if _on_grid(p) else Invalid("coordinates must be on the 0-1000 grid")
    if verb == "scroll":
        p = _ints(args, 4)
        if p is None:
            return Invalid("scroll needs X Y DX DY")
        if not _on_grid(p[:2]):
            return Invalid("coordinates must be on the 0-1000 grid")
        if abs(p[2]) > 5000 or abs(p[3]) > 5000:
            return Invalid("scroll amount too large")
        return Command("scroll", tuple(p))
    if verb == "type":
        if len(args) == 2 and _element(args[0]) is not None and args[1][0] == "q":
            return text_ok(args[1][1]) or Command("type_el", (_element(args[0]),), args[1][1])
        if len(args) != 1 or args[0][0] != "q":
            return Invalid('type needs "text"')
        return text_ok(args[0][1]) or Command("type", (), args[0][1])
    if verb == "press":
        if len(args) != 1:
            return Invalid("press needs one key or #N")
        el = _element(args[0])
        if el is not None:
            return Command("press_el", (el,))
        chord = Chord.parse(args[0][1])
        return Command("press", (chord,)) if chord else Invalid(f"unknown key {args[0][1]}")
    if verb == "focus":
        el = _element(args[0]) if len(args) == 1 else None
        return Command("focus_el", (el,)) if el is not None else Invalid("focus needs #N")
    if verb == "open":
        if len(args) != 1 or args[0][0] != "q":
            return Invalid('open needs "Name"')
        name = args[0][1].strip(" \t")
        if not name or len(name) > 500:
            return Invalid("open needs a name or link")
        return Command("open", (), name)
    if verb == "wait":
        p = _ints(args, 1)
        if p is None or not 0 <= p[0] <= 10_000:
            return Invalid("wait needs 0-10000 ms")
        return Command("wait", (p[0],))
    if verb in ("say", "ask", "note", "done"):
        if not args and verb == "done":
            return Command("done", (), "")
        if len(args) != 1 or args[0][0] != "q":
            return Invalid(f'{verb} needs "text"')
        return text_ok(args[0][1]) or Command(verb, (), args[0][1])
    return Invalid(f"unknown command {verb}")
