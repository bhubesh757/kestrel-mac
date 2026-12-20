"""Safety gate (same rules as the Swift app), after freefall's safety/gate.py (MIT).

Verdicts: ("allow", "") | ("confirm", reason) | ("deny", reason). Deterministic: no model can lower a verdict.
"""

from __future__ import annotations

import re
from dataclasses import dataclass

from .commands import Command


@dataclass
class Element:
    role: str
    name: str = ""
    subrole: str | None = None
    secure: bool = False
    x: float = 0.0
    y: float = 0.0
    id: int = 0
    in_dialog: bool = False
    enabled: bool = True


@dataclass
class GateContext:
    app_name: str
    bundle_id: str | None = None
    focused: Element | None = None
    target: Element | None = None


ALLOW = ("allow", "")

CLOSE = {"cmd+q", "option+cmd+q", "cmd+w", "shift+cmd+w", "option+cmd+w", "ctrl+cmd+q", "option+cmd+escape"}
DELETE = {"cmd+delete", "option+cmd+delete", "shift+cmd+delete", "option+shift+cmd+delete", "cmd+forwarddelete"}
SEND = {"cmd+return", "shift+cmd+return", "option+cmd+return", "cmd+enter", "ctrl+return", "shift+cmd+d"}

RISK_WORDS = re.compile(
    r"\b(send|send now|delete|delete account|remove|erase|trash|move to trash|empty trash|pay|pay now|payment|"
    r"purchase|buy|buy now|order|place order|checkout|check out|submit|post|publish|transfer|sign in|log in|login|"
    r"sign out|log out|unsubscribe|uninstall|format|reset|approve|accept|agree|install|share|reply|reply all|"
    r"forward|tweet|withdraw|don't save|discard|confirm|authorize|allow|subscribe)\b",
    re.I,
)
BACK_OUT = {"cancel", "close", "back", "not now", "no", "later", "dismiss", "go back", "keep", "don't allow", "deny", "skip"}
TEXT_ROLES = {"AXTextField", "AXTextArea", "AXComboBox", "AXSecureTextField", "AXSearchField"}
TERMINAL_BUNDLES = {"com.apple.Terminal", "com.googlecode.iterm2", "dev.warp.Warp-Stable", "com.mitchellh.ghostty",
                    "net.kovidgoyal.kitty", "org.alacritty", "com.github.wez.wezterm", "co.zeit.hyper"}
TERMINAL_NAMES = ("terminal", "iterm", "warp", "ghostty", "kitty", "alacritty", "wezterm")
MESSAGING = ("messages", "mail", "slack", "whatsapp", "discord", "telegram", "teams", "outlook", "signal",
             "messenger", "skype", "zoom", "spark", "airmail")
SENSITIVE_APPS = ("system settings", "system preferences", "terminal", "keychain access", "disk utility", "iterm",
                  "migration assistant", "boot camp")
DANGEROUS_SHELL = re.compile(
    r"(\brm\s+-[a-z]*[rf])|(\bsudo\b)|(\bmkfs)|(\bdd\s+if=)|(\bdiskutil\s+(erase|zero|secure|partition|reformat))|"
    r"(:\(\)\s*\{)|((curl|wget)\b[^|\n]*\|\s*(ba|z|da)?sh\b)|(\bchmod\s+-R\s+[0-7]{3,4}\s+/)|(\bcsrutil\b)|"
    r"(\bshutdown\b)|(\breboot\b)|(\blaunchctl\s+(unload|remove|bootout|disable))|(>\s*/dev/(r?disk|sd))|"
    r"(\bkillall\b)|(\bsecurity\s+(delete|dump|find-generic-password|find-internet-password))|(\bspctl\s+--master-disable)|"
    r"(\bgit\s+push\s+.*--force)|(\bdefaults\s+delete\b)",
    re.I,
)
CARD = re.compile(r"(?<!\d)(?:\d[ -]?){13,19}(?!\d)")


def is_text_input(e: Element) -> bool:
    return e.role in TEXT_ROLES or e.subrole == "AXSearchField"


def risky_name(e: Element) -> str | None:
    name = e.name.strip()
    if not name or name.lower() in BACK_OUT or is_text_input(e):
        return None
    if not RISK_WORDS.search(name):
        return None
    shown = name if len(name) <= 60 else name[:60] + "\u2026"
    return f"\u201c{shown}\u201d can send, delete, pay, sign in or change settings."


def is_terminal(ctx: GateContext) -> bool:
    if ctx.bundle_id in TERMINAL_BUNDLES:
        return True
    n = ctx.app_name.lower()
    return any(t in n for t in TERMINAL_NAMES)


def is_messaging(ctx: GateContext) -> bool:
    n = ctx.app_name.lower()
    return any(m in n for m in MESSAGING)


def check(cmd: Command, ctx: GateContext) -> tuple[str, str]:
    v = cmd.verb
    if v in ("say", "ask", "note", "done", "wait", "move", "scroll", "focus_el"):
        return ALLOW
    if v == "type":
        return _typing(cmd.text, ctx.focused, ctx)
    if v == "type_el":
        return _typing(cmd.text, ctx.target, ctx)
    if v == "press":
        return _chord(cmd.args[0], ctx)
    if v == "click" and cmd.args[2] == "right":
        return ALLOW
    if v in ("click", "press_el", "drag"):
        reason = risky_name(ctx.target) if ctx.target else None
        return ("confirm", reason) if reason else ALLOW
    if v == "open":
        return _open(cmd.text)
    return ("deny", f"unknown action {v}")


def _typing(text: str, field: Element | None, ctx: GateContext):
    if field is not None and field.secure:
        return ("deny", "That's a password field. Passwords are yours to type.")
    if is_terminal(ctx):
        if DANGEROUS_SHELL.search(text):
            return ("deny", "That text is a risky shell command, so I won't type it into the terminal.")
        if "\n" in text:
            return ("confirm", f"This runs a command in {ctx.app_name}.")
    if CARD.search(text):
        return ("confirm", "This looks like a card number.")
    if "\n" in text:
        return ("confirm", "The text has a line break, which presses Return and can send a message.")
    return ALLOW


def _chord(chord, ctx: GateContext):
    s = str(chord)
    if s in CLOSE:
        return ("confirm", f"This closes a window or quits {ctx.app_name}. Unsaved work could be lost.")
    if s in DELETE:
        return ("confirm", "This shortcut deletes or moves items to the Trash.")
    if s in SEND:
        return ("confirm", f"This shortcut can send a message in {ctx.app_name}.")
    plain = not chord.modifiers
    if plain and chord.key in ("return", "enter"):
        if is_terminal(ctx):
            return ("confirm", f"This runs a command in {ctx.app_name}.")
        if ctx.focused is not None:
            reason = risky_name(ctx.focused)
            if reason:
                return ("confirm", reason)
            if is_messaging(ctx) and is_text_input(ctx.focused):
                return ("confirm", f"Return in {ctx.app_name} can send a message.")
    if plain and chord.key == "space" and ctx.focused is not None and not is_text_input(ctx.focused):
        reason = risky_name(ctx.focused)
        if reason:
            return ("confirm", reason)
    return ALLOW


_SCHEME = re.compile(r"([a-z][a-z0-9+.\-]*):.", re.I | re.S)


def url_scheme(target: str) -> str | None:
    """The lower-cased scheme when the target is a link ("https:...", "ssh:..."), else None.

    mac.MacDesktop.open uses this same test, so whatever it opens as a link was checked as one here.
    """
    m = _SCHEME.match(target)
    return m.group(1).lower() if m else None


def _open(target: str):
    t = target.lower()
    if t.startswith("x-apple.systempreferences"):
        return ("confirm", "This opens System Settings.")
    scheme = url_scheme(t)
    if scheme is not None:
        if scheme in ("http", "https", "mailto"):
            return ALLOW
        return ("confirm", f"This opens a {scheme}: link, which hands off to another app.")
    if any(a in t for a in SENSITIVE_APPS):
        return ("confirm", f"This opens {target}, which can change your system.")
    return ALLOW
