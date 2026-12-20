/**
 * Kestrel command grammar: one command per line, coordinates on a 0-1000 grid.
 *
 * A TypeScript port of python/kestrel/commands.py (and swift/Sources/KestrelCore/Commands.swift).
 * Behaviour matches the Python version line for line, including Python's round-half-to-even
 * for fractional coordinates. No DOM access here, so the module imports cleanly in Node.
 *
 * Adapted from freefall's planner protocol (MIT, github.com/walidboulanouar/freefall).
 */

export const GRID_MAX = 1000;
export const MAX_TEXT = 2000;
export const MAX_OPEN = 500;
export const MAX_WAIT_MS = 10_000;
export const MAX_SCROLL = 5000;

export type Modifier = "ctrl" | "option" | "shift" | "cmd" | "fn";

export const MODIFIERS: Readonly<Record<string, Modifier>> = {
  cmd: "cmd", command: "cmd", meta: "cmd", super: "cmd",
  shift: "shift",
  option: "option", opt: "option", alt: "option",
  ctrl: "ctrl", control: "ctrl",
  fn: "fn",
};

export const PRINT_ORDER: readonly Modifier[] = ["ctrl", "option", "shift", "cmd", "fn"];

/** macOS virtual key codes (ANSI layout). */
export const KEY_CODES: Readonly<Record<string, number>> = {
  a: 0, s: 1, d: 2, f: 3, h: 4, g: 5, z: 6, x: 7, c: 8, v: 9,
  b: 11, q: 12, w: 13, e: 14, r: 15, y: 16, t: 17,
  "1": 18, "2": 19, "3": 20, "4": 21, "6": 22, "5": 23, "=": 24, "9": 25, "7": 26,
  "-": 27, "8": 28, "0": 29, "]": 30, o: 31, u: 32, "[": 33, i: 34, p: 35,
  return: 36, l: 37, j: 38, "'": 39, k: 40, ";": 41, "\\": 42, ",": 43,
  "/": 44, n: 45, m: 46, ".": 47, tab: 48, space: 49, "`": 50,
  delete: 51, escape: 53, enter: 76,
  f1: 122, f2: 120, f3: 99, f4: 118, f5: 96, f6: 97, f7: 98, f8: 100,
  f9: 101, f10: 109, f11: 103, f12: 111,
  home: 115, pageup: 116, forwarddelete: 117, end: 119, pagedown: 121,
  left: 123, right: 124, down: 125, up: 126,
};

export const KEY_ALIASES: Readonly<Record<string, string>> = {
  esc: "escape", backspace: "delete", del: "forwarddelete", ret: "return",
  comma: ",", period: ".", slash: "/", minus: "-", equal: "=", equals: "=",
  semicolon: ";", quote: "'", backslash: "\\", grave: "`",
  leftbracket: "[", rightbracket: "]", arrowleft: "left", arrowright: "right",
  arrowup: "up", arrowdown: "down", page_up: "pageup", page_down: "pagedown",
};

const has = (o: object, k: string): boolean => Object.prototype.hasOwnProperty.call(o, k);

export function canonicalKey(name: string): string | null {
  const n = name.toLowerCase();
  if (has(KEY_CODES, n)) return n;
  return has(KEY_ALIASES, n) ? (KEY_ALIASES[n] ?? null) : null;
}

/** A key with modifiers. `modifiers` is always sorted in PRINT_ORDER with no duplicates. */
export interface Chord {
  readonly key: string;
  readonly modifiers: readonly Modifier[];
}

export function makeChord(key: string, modifiers: Iterable<Modifier> = []): Chord {
  const set = new Set(modifiers);
  return { key, modifiers: PRINT_ORDER.filter((m) => set.has(m)) };
}

export function chordToString(c: Chord): string {
  return [...PRINT_ORDER.filter((m) => c.modifiers.includes(m)), c.key].join("+");
}

export function parseChord(text: string): Chord | null {
  const parts = text.toLowerCase().split("+");
  if (parts.some((p) => p === "")) return null;
  const mods = new Set<Modifier>();
  for (const p of parts.slice(0, -1)) {
    const m = has(MODIFIERS, p) ? MODIFIERS[p] : undefined;
    if (m === undefined) return null;
    mods.add(m);
  }
  const key = canonicalKey(parts[parts.length - 1] ?? "");
  if (key === null) return null;
  return makeChord(key, mods);
}

export type MouseButton = "left" | "right" | "middle";

export type Command =
  | { readonly verb: "move"; readonly args: readonly [number, number]; readonly text: "" }
  | { readonly verb: "click"; readonly args: readonly [number, number, MouseButton, number]; readonly text: "" }
  | { readonly verb: "drag"; readonly args: readonly [number, number, number, number]; readonly text: "" }
  | { readonly verb: "scroll"; readonly args: readonly [number, number, number, number]; readonly text: "" }
  | { readonly verb: "type"; readonly args: readonly []; readonly text: string }
  | { readonly verb: "type_el"; readonly args: readonly [number]; readonly text: string }
  | { readonly verb: "press"; readonly args: readonly [Chord]; readonly text: "" }
  | { readonly verb: "press_el"; readonly args: readonly [number]; readonly text: "" }
  | { readonly verb: "focus_el"; readonly args: readonly [number]; readonly text: "" }
  | { readonly verb: "open"; readonly args: readonly []; readonly text: string }
  | { readonly verb: "wait"; readonly args: readonly [number]; readonly text: "" }
  | { readonly verb: "say" | "ask" | "note" | "done"; readonly args: readonly []; readonly text: string };

export type Verb = Command["verb"];

export type ParseResult =
  | { readonly kind: "command"; readonly command: Command }
  | { readonly kind: "skip" }
  | { readonly kind: "invalid"; readonly reason: string };

export const ACTIONLESS: readonly Verb[] = ["say", "ask", "note", "done", "wait"];

export function isAction(c: Command): boolean {
  return !ACTIONLESS.includes(c.verb);
}

export function elementId(c: Command): number | null {
  return c.verb === "press_el" || c.verb === "type_el" || c.verb === "focus_el" ? c.args[0] : null;
}

export function targetPoint(c: Command): [number, number] | null {
  if (c.verb === "click") return [c.args[0], c.args[1]];
  if (c.verb === "drag") return [c.args[2], c.args[3]];
  return null;
}

export function quote(s: string): string {
  const out = s.replace(/\\/g, "\\\\").replace(/"/g, '\\"').replace(/\n/g, "\\n").replace(/\t/g, "\\t");
  return `"${out}"`;
}

/** The canonical one-line form of a command; parse(formatLine(c)) gives c back. */
export function formatLine(c: Command): string {
  switch (c.verb) {
    case "click": {
      const [x, y, button, count] = c.args;
      if (count === 2 && button === "left") return `double ${x} ${y}`;
      let s = `click ${x} ${y}`;
      if (button !== "left") s += ` ${button}`;
      if (count > 1) s += ` x${count}`;
      return s;
    }
    case "move":
    case "drag":
    case "scroll":
      return [c.verb, ...c.args.map(String)].join(" ");
    case "wait":
      return `wait ${c.args[0]}`;
    case "press":
      return `press ${chordToString(c.args[0])}`;
    case "press_el":
      return `press #${c.args[0]}`;
    case "focus_el":
      return `focus #${c.args[0]}`;
    case "type_el":
      return `type #${c.args[0]} ${quote(c.text)}`;
    default:
      return `${c.verb} ${quote(c.text)}`;
  }
}

export type Token = { readonly kind: "w" | "q"; readonly text: string };

const OPEN_QUOTES = new Set(['"', "\u201c"]);
// A straight quote closes only on a straight quote, so curly quotes inside "..." are text;
// a curly open quote closes on either.
const STRAIGHT_CLOSERS = new Set(['"']);
const CURLY_CLOSERS = new Set(['"', "\u201d"]);
const ESCAPES: Readonly<Record<string, string>> = { n: "\n", t: "\t", '"': '"', "\\": "\\" };

/** Split a line into words and quoted strings. Returns null on unbalanced quotes. */
export function tokenize(line: string): Token[] | null {
  const tokens: Token[] = [];
  let i = 0;
  const n = line.length;
  while (i < n) {
    const c = line[i] as string;
    if (c === " " || c === "\t") {
      i += 1;
      continue;
    }
    if (OPEN_QUOTES.has(c)) {
      const closers = c === '"' ? STRAIGHT_CLOSERS : CURLY_CLOSERS;
      i += 1;
      let buf = "";
      let closed = false;
      while (i < n) {
        const d = line[i] as string;
        if (d === "\\" && i + 1 < n) {
          const e = line[i + 1] as string;
          buf += has(ESCAPES, e) ? ESCAPES[e] : "\\" + e;
          i += 2;
          continue;
        }
        if (closers.has(d)) {
          closed = true;
          i += 1;
          break;
        }
        buf += d;
        i += 1;
      }
      if (!closed) return null;
      tokens.push({ kind: "q", text: buf });
      continue;
    }
    let j = i;
    while (j < n && line[j] !== " " && line[j] !== "\t") j += 1;
    tokens.push({ kind: "w", text: line.slice(i, j) });
    i = j;
  }
  return tokens;
}

const DEC_RE = /^[+-]?(?:\d+(?:\.\d*)?|\.\d+)(?:[eE][+-]?\d+)?$/;
const NONFINITE_RE = /^[+-]?(?:inf|infinity|nan)$/i;
const HEX_RE = /^[+-]?0x([0-9a-f]*)(?:\.([0-9a-f]*))?(?:p([+-]?\d+))?$/i;
const INT_RE = /^[+-]?[0-9]+$/;
const INT64_MIN = -(2n ** 63n);
const INT64_MAX = 2n ** 63n - 1n;

/**
 * Swift's Int(String): optional sign, ASCII digits only, 64-bit range; null otherwise.
 * One deliberate difference: values past JavaScript's safe-integer range (2^53) are also null,
 * because they cannot be held exactly. No real element id or click count is that large.
 */
export function swiftInt(t: string): number | null {
  if (!INT_RE.test(t)) return null;
  const v = BigInt(t);
  if (v < INT64_MIN || v > INT64_MAX) return null;
  return v >= BigInt(Number.MIN_SAFE_INTEGER) && v <= BigInt(Number.MAX_SAFE_INTEGER) ? Number(v) : null;
}

function hexValue(m: RegExpExecArray): number | null {
  const whole = m[1] ?? "";
  const frac = m[2] ?? "";
  if (!whole && !frac) return null;
  let mant = BigInt("0x" + (whole + frac || "0"));
  let exp = (m[3] !== undefined ? Number(m[3]) : 0) - 4 * frac.length;
  if (mant === 0n) return 0;
  const bits = mant.toString(2).length;
  if (bits > 64) {
    const shift = bits - 64;
    mant >>= BigInt(shift);
    exp += shift;
  }
  const v = Number(mant) * 2 ** exp;
  return Number.isNaN(v) ? null : v;
}

/** Swift's Double(String) for a finite number (decimal or 0x hex); null otherwise. */
export function swiftDouble(t: string): number | null {
  // eslint-disable-next-line no-control-regex
  if (!t || !/^[\x00-\x7f]*$/.test(t) || t !== t.trim() || t.includes("_")) return null;
  let d: number | null = null;
  if (DEC_RE.test(t)) d = Number(t);
  else if (NONFINITE_RE.test(t)) d = null;
  else if (t.toLowerCase().includes("0x")) {
    const m = HEX_RE.exec(t);
    if (m) {
      const v = hexValue(m);
      d = v === null ? null : t.startsWith("-") ? -v : v;
    }
  }
  return d !== null && Number.isFinite(d) ? d : null;
}

/** Swift's .rounded(): halves go away from zero. */
export function roundHalfAway(d: number): number {
  const r = Math.floor(Math.abs(d) + 0.5);
  return r === 0 ? 0 : d < 0 ? -r : r;
}

const LIMIT = 2 ** 62;

/** A coordinate-style integer: Swift Double, finite, |d| < 2^62, rounded half away from zero. */
export function toInt(t: string): number | null {
  const d = swiftDouble(t);
  if (d === null || Math.abs(d) >= LIMIT) return null;
  return roundHalfAway(d);
}

function ints(args: readonly Token[], n: number): number[] | null {
  if (args.length !== n) return null;
  const out: number[] = [];
  for (const tok of args) {
    if (tok.kind !== "w") return null;
    const v = toInt(tok.text);
    if (v === null) return null;
    out.push(v);
  }
  return out;
}

const onGrid = (vals: readonly number[]): boolean => vals.every((v) => v >= 0 && v <= GRID_MAX);

function element(tok: Token | undefined): number | null {
  if (tok && tok.kind === "w" && tok.text.startsWith("#")) {
    const n = swiftInt(tok.text.slice(1));
    if (n !== null && n >= 0) return n;
  }
  return null;
}

/** Length in code points, as Python's len(). */
export const codePoints = (s: string): number => Array.from(s).length;

const ok = (command: Command): ParseResult => ({ kind: "command", command });
const bad = (reason: string): ParseResult => ({ kind: "invalid", reason });
const SKIP: ParseResult = Object.freeze({ kind: "skip" });
const OFF_GRID = "coordinates must be on the 0-1000 grid";

function textOk(t: string): ParseResult | null {
  return codePoints(t) <= MAX_TEXT ? null : bad(`text longer than ${MAX_TEXT} characters`);
}

/** Parse one line: a command, "skip" for blank/noise lines, or "invalid" with a reason. */
export function parse(raw: string): ParseResult {
  let line = raw.trim();
  if (!line || line.startsWith("```") || line.startsWith("//")) return SKIP;
  for (const bullet of ["- ", "* ", "\u2022 "]) {
    if (line.startsWith(bullet)) line = line.slice(bullet.length).trim();
  }
  const toks = tokenize(line);
  if (toks === null) return bad("unbalanced quotes");
  const first = toks[0];
  if (!first || first.kind !== "w") return bad("a line must start with a command word");
  const verb = first.text.toLowerCase();
  const args = toks.slice(1);
  const a0 = args[0];

  switch (verb) {
    case "move": {
      const p = ints(args, 2);
      if (p === null) return bad("move needs X Y");
      return onGrid(p) ? ok({ verb: "move", args: [p[0]!, p[1]!], text: "" }) : bad(OFF_GRID);
    }
    case "click": {
      const p = args.length >= 2 ? ints(args.slice(0, 2), 2) : null;
      if (p === null) return bad("click needs X Y");
      if (!onGrid(p)) return bad(OFF_GRID);
      let button: MouseButton = "left";
      let count = 1;
      for (const tok of args.slice(2)) {
        const w = tok.text.toLowerCase();
        if (w === "left" || w === "right" || w === "middle") button = w;
        else if (w.startsWith("x") && [1, 2, 3].includes(swiftInt(w.slice(1)) ?? 0)) count = swiftInt(w.slice(1)) ?? 1;
        else return bad(`unknown click option ${w}`);
      }
      return ok({ verb: "click", args: [p[0]!, p[1]!, button, count], text: "" });
    }
    case "double": {
      const p = ints(args, 2);
      if (p === null) return bad("double needs X Y");
      return onGrid(p) ? ok({ verb: "click", args: [p[0]!, p[1]!, "left", 2], text: "" }) : bad(OFF_GRID);
    }
    case "drag": {
      const p = ints(args, 4);
      if (p === null) return bad("drag needs X1 Y1 X2 Y2");
      return onGrid(p) ? ok({ verb: "drag", args: [p[0]!, p[1]!, p[2]!, p[3]!], text: "" }) : bad(OFF_GRID);
    }
    case "scroll": {
      const p = ints(args, 4);
      if (p === null) return bad("scroll needs X Y DX DY");
      if (!onGrid(p.slice(0, 2))) return bad(OFF_GRID);
      if (Math.abs(p[2]!) > MAX_SCROLL || Math.abs(p[3]!) > MAX_SCROLL) return bad("scroll amount too large");
      return ok({ verb: "scroll", args: [p[0]!, p[1]!, p[2]!, p[3]!], text: "" });
    }
    case "type": {
      const el = element(a0);
      if (args.length === 2 && el !== null && args[1]!.kind === "q") {
        const t = args[1]!.text;
        return textOk(t) ?? ok({ verb: "type_el", args: [el], text: t });
      }
      if (args.length !== 1 || a0!.kind !== "q") return bad('type needs "text"');
      return textOk(a0!.text) ?? ok({ verb: "type", args: [], text: a0!.text });
    }
    case "press": {
      if (args.length !== 1) return bad("press needs one key or #N");
      const el = element(a0);
      if (el !== null) return ok({ verb: "press_el", args: [el], text: "" });
      const chord = parseChord(a0!.text);
      return chord ? ok({ verb: "press", args: [chord], text: "" }) : bad(`unknown key ${a0!.text}`);
    }
    case "focus": {
      const el = args.length === 1 ? element(a0) : null;
      return el !== null ? ok({ verb: "focus_el", args: [el], text: "" }) : bad("focus needs #N");
    }
    case "open": {
      if (args.length !== 1 || a0!.kind !== "q") return bad('open needs "Name"');
      const name = a0!.text.replace(/^[ \t]+|[ \t]+$/g, "");
      if (!name || codePoints(name) > MAX_OPEN) return bad("open needs a name or link");
      return ok({ verb: "open", args: [], text: name });
    }
    case "wait": {
      const p = ints(args, 1);
      if (p === null || p[0]! < 0 || p[0]! > MAX_WAIT_MS) return bad("wait needs 0-10000 ms");
      return ok({ verb: "wait", args: [p[0]!], text: "" });
    }
    case "say":
    case "ask":
    case "note":
    case "done": {
      if (args.length === 0 && verb === "done") return ok({ verb: "done", args: [], text: "" });
      if (args.length !== 1 || a0!.kind !== "q") return bad(`${verb} needs "text"`);
      return textOk(a0!.text) ?? ok({ verb, args: [], text: a0!.text });
    }
    default:
      return bad(`unknown command ${verb}`);
  }
}

/** A short, plain-English description of a command, for the page. */
export function describe(c: Command): string {
  switch (c.verb) {
    case "move":
      return `Move the pointer to (${c.args[0]}, ${c.args[1]})`;
    case "click": {
      const [x, y, button, count] = c.args;
      const times = count === 1 ? "" : count === 2 ? "Double-" : "Triple-";
      const what = button === "left" ? "click" : `${button}-click`;
      const verb = times ? `${times}${what}` : what.charAt(0).toUpperCase() + what.slice(1);
      return `${verb} at (${x}, ${y})`;
    }
    case "drag":
      return `Drag from (${c.args[0]}, ${c.args[1]}) to (${c.args[2]}, ${c.args[3]})`;
    case "scroll":
      return `Scroll at (${c.args[0]}, ${c.args[1]}) by ${c.args[2]}, ${c.args[3]}`;
    case "type":
      return `Type ${quote(c.text)}`;
    case "type_el":
      return `Type ${quote(c.text)} into element #${c.args[0]}`;
    case "press":
      return `Press ${chordToString(c.args[0])}`;
    case "press_el":
      return `Press element #${c.args[0]}`;
    case "focus_el":
      return `Focus element #${c.args[0]}`;
    case "open":
      return `Open ${c.text}`;
    case "wait":
      return `Wait ${c.args[0]} ms`;
    case "say":
      return `Say: ${c.text}`;
    case "ask":
      return `Ask you: ${c.text}`;
    case "note":
      return `Note to self: ${c.text}`;
    case "done":
      return c.text ? `Finish: ${c.text}` : "Finish";
  }
}
