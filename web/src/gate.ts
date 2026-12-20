/**
 * Kestrel safety gate: a deterministic check on every command before it runs.
 *
 * A TypeScript port of python/kestrel/gate.py (and swift/Sources/KestrelCore/SafetyGate.swift),
 * after freefall's safety/gate.py (MIT). Verdicts: allow | confirm (ask the person) | deny.
 * No model output can lower a verdict. No DOM access here.
 */

import { type Chord, type Command, chordToString } from "./grammar.js";

export interface Element {
  readonly role: string;
  readonly name?: string;
  readonly subrole?: string | null;
  readonly secure?: boolean;
}

export interface GateContext {
  readonly appName: string;
  readonly bundleId?: string | null;
  /** The element with keyboard focus (used by type and press). */
  readonly focused?: Element | null;
  /** The element under a click, drag or #N action. */
  readonly target?: Element | null;
}

export type VerdictKind = "allow" | "confirm" | "deny";

export interface Verdict {
  readonly kind: VerdictKind;
  readonly reason: string;
}

export const ALLOW: Verdict = Object.freeze({ kind: "allow", reason: "" });
const confirm = (reason: string): Verdict => ({ kind: "confirm", reason });
const deny = (reason: string): Verdict => ({ kind: "deny", reason });

export const CLOSE = new Set(["cmd+q", "option+cmd+q", "cmd+w", "shift+cmd+w", "option+cmd+w", "ctrl+cmd+q", "option+cmd+escape"]);
export const DELETE = new Set(["cmd+delete", "option+cmd+delete", "shift+cmd+delete", "option+shift+cmd+delete", "cmd+forwarddelete"]);
export const SEND = new Set(["cmd+return", "shift+cmd+return", "option+cmd+return", "cmd+enter", "ctrl+return", "shift+cmd+d"]);

// Python's \b and \d are Unicode-aware for str patterns; these helpers give JS the same behaviour.
const W = String.raw`[\p{L}\p{N}_]`;
const B = `(?:(?<=${W})(?!${W})|(?<!${W})(?=${W}))`;
const unicodeRe = (src: string, flags = "iu"): RegExp => new RegExp(src.replace(/\\b/g, B), flags);

export const RISK_WORDS = unicodeRe(
  String.raw`\b(send|send now|delete|delete account|remove|erase|trash|move to trash|empty trash|pay|pay now|payment|` +
    String.raw`purchase|buy|buy now|order|place order|checkout|check out|submit|post|publish|transfer|sign in|log in|login|` +
    String.raw`sign out|log out|unsubscribe|uninstall|format|reset|approve|accept|agree|install|share|reply|reply all|` +
    String.raw`forward|tweet|withdraw|don't save|discard|confirm|authorize|allow|subscribe)\b`,
);

export const BACK_OUT = new Set(["cancel", "close", "back", "not now", "no", "later", "dismiss", "go back", "keep", "don't allow", "deny", "skip"]);
export const TEXT_ROLES = new Set(["AXTextField", "AXTextArea", "AXComboBox", "AXSecureTextField", "AXSearchField"]);
export const TERMINAL_BUNDLES = new Set([
  "com.apple.Terminal", "com.googlecode.iterm2", "dev.warp.Warp-Stable", "com.mitchellh.ghostty",
  "net.kovidgoyal.kitty", "org.alacritty", "com.github.wez.wezterm", "co.zeit.hyper",
]);
export const TERMINAL_NAMES = ["terminal", "iterm", "warp", "ghostty", "kitty", "alacritty", "wezterm"];
export const MESSAGING = ["messages", "mail", "slack", "whatsapp", "discord", "telegram", "teams", "outlook", "signal",
  "messenger", "skype", "zoom", "spark", "airmail"];
export const SENSITIVE_APPS = ["system settings", "system preferences", "terminal", "keychain access", "disk utility", "iterm",
  "migration assistant", "boot camp"];

export const DANGEROUS_SHELL = unicodeRe(
  String.raw`(\brm\s+-[a-z]*[rf])|(\bsudo\b)|(\bmkfs)|(\bdd\s+if=)|(\bdiskutil\s+(erase|zero|secure|partition|reformat))|` +
    String.raw`(:\(\)\s*\{)|((curl|wget)\b[^|\n]*\|\s*(ba|z|da)?sh\b)|(\bchmod\s+-R\s+[0-7]{3,4}\s+/)|(\bcsrutil\b)|` +
    String.raw`(\bshutdown\b)|(\breboot\b)|(\blaunchctl\s+(unload|remove|bootout|disable))|(>\s*/dev/(r?disk|sd))|` +
    String.raw`(\bkillall\b)|(\bsecurity\s+(delete|dump|find-generic-password|find-internet-password))|(\bspctl\s+--master-disable)|` +
    String.raw`(\bgit\s+push\s+.*--force)|(\bdefaults\s+delete\b)`,
);

export const CARD = new RegExp(String.raw`(?<!\p{Nd})(?:\p{Nd}[ -]?){13,19}(?!\p{Nd})`, "u");

export function isTextInput(e: Element): boolean {
  return TEXT_ROLES.has(e.role) || e.subrole === "AXSearchField";
}

/** Why pressing this element needs a yes, or null when its name is harmless. */
export function riskyName(e: Element): string | null {
  const name = (e.name ?? "").trim();
  if (!name || BACK_OUT.has(name.toLowerCase()) || isTextInput(e)) return null;
  if (!RISK_WORDS.test(name)) return null;
  const chars = Array.from(name);
  const shown = chars.length <= 60 ? name : chars.slice(0, 60).join("") + "\u2026";
  return `\u201c${shown}\u201d can send, delete, pay, sign in or change settings.`;
}

export function isTerminal(ctx: GateContext): boolean {
  if (ctx.bundleId && TERMINAL_BUNDLES.has(ctx.bundleId)) return true;
  const n = ctx.appName.toLowerCase();
  return TERMINAL_NAMES.some((t) => n.includes(t));
}

export function isMessaging(ctx: GateContext): boolean {
  const n = ctx.appName.toLowerCase();
  return MESSAGING.some((m) => n.includes(m));
}

/** The gate. Same verdicts as the Python and Swift editions. */
export function check(cmd: Command, ctx: GateContext): Verdict {
  switch (cmd.verb) {
    case "say":
    case "ask":
    case "note":
    case "done":
    case "wait":
    case "move":
    case "scroll":
    case "focus_el":
      return ALLOW;
    case "type":
      return typing(cmd.text, ctx.focused ?? null, ctx);
    case "type_el":
      return typing(cmd.text, ctx.target ?? null, ctx);
    case "press":
      return chord(cmd.args[0], ctx);
    case "click":
    case "press_el":
    case "drag": {
      if (cmd.verb === "click" && cmd.args[2] === "right") return ALLOW;
      const reason = ctx.target ? riskyName(ctx.target) : null;
      return reason ? confirm(reason) : ALLOW;
    }
    case "open":
      return open(cmd.text);
    default: {
      const never: never = cmd;
      return deny(`unknown action ${(never as { verb: string }).verb}`);
    }
  }
}

function typing(text: string, field: Element | null, ctx: GateContext): Verdict {
  if (field && field.secure) return deny("That's a password field. Passwords are yours to type.");
  if (isTerminal(ctx)) {
    if (DANGEROUS_SHELL.test(text)) return deny("That text is a risky shell command, so I won't type it into the terminal.");
    if (text.includes("\n")) return confirm(`This runs a command in ${ctx.appName}.`);
  }
  if (CARD.test(text)) return confirm("This looks like a card number.");
  if (text.includes("\n")) return confirm("The text has a line break, which presses Return and can send a message.");
  return ALLOW;
}

function chord(c: Chord, ctx: GateContext): Verdict {
  const s = chordToString(c);
  if (CLOSE.has(s)) return confirm(`This closes a window or quits ${ctx.appName}. Unsaved work could be lost.`);
  if (DELETE.has(s)) return confirm("This shortcut deletes or moves items to the Trash.");
  if (SEND.has(s)) return confirm(`This shortcut can send a message in ${ctx.appName}.`);
  const plain = c.modifiers.length === 0;
  const focused = ctx.focused ?? null;
  if (plain && (c.key === "return" || c.key === "enter")) {
    if (isTerminal(ctx)) return confirm(`This runs a command in ${ctx.appName}.`);
    if (focused) {
      const reason = riskyName(focused);
      if (reason) return confirm(reason);
      if (isMessaging(ctx) && isTextInput(focused)) return confirm(`Return in ${ctx.appName} can send a message.`);
    }
  }
  if (plain && c.key === "space" && focused && !isTextInput(focused)) {
    const reason = riskyName(focused);
    if (reason) return confirm(reason);
  }
  return ALLOW;
}

const SCHEME = /^([a-z][a-z0-9+.\-]*):[\s\S]/iu;

/** The lower-cased scheme when the target is a link ("https:...", "ssh:..."), else null. */
export function urlScheme(target: string): string | null {
  const m = SCHEME.exec(target);
  return m ? (m[1] ?? "").toLowerCase() : null;
}

function open(target: string): Verdict {
  const t = target.toLowerCase();
  if (t.startsWith("x-apple.systempreferences")) return confirm("This opens System Settings.");
  const scheme = urlScheme(t);
  if (scheme !== null) {
    if (scheme === "http" || scheme === "https" || scheme === "mailto") return ALLOW;
    return confirm(`This opens a ${scheme}: link, which hands off to another app.`);
  }
  if (SENSITIVE_APPS.some((a) => t.includes(a))) return confirm(`This opens ${target}, which can change your system.`);
  return ALLOW;
}
