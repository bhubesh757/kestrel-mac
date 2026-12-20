import { test } from "node:test";
import assert from "node:assert/strict";
import {
  parse, formatLine, tokenize, quote, parseChord, chordToString, makeChord, canonicalKey,
  isAction, elementId, targetPoint, describe, swiftDouble, swiftInt, toInt, roundHalfAway, MAX_TEXT,
} from "../dist/grammar.js";

const cmd = (line) => {
  const r = parse(line);
  assert.equal(r.kind, "command", `${line} should parse, got ${JSON.stringify(r)}`);
  return r.command;
};
const invalid = (line) => {
  const r = parse(line);
  assert.equal(r.kind, "invalid", `${line} should be invalid, got ${JSON.stringify(r)}`);
  return r.reason;
};

test("click parses with defaults", () => {
  assert.deepEqual(cmd("click 500 300"), { verb: "click", args: [500, 300, "left", 1], text: "" });
});

test("click options: button and count", () => {
  assert.deepEqual(cmd("click 10 20 right").args, [10, 20, "right", 1]);
  assert.deepEqual(cmd("click 5 6 middle x3").args, [5, 6, "middle", 3]);
  assert.deepEqual(cmd("Click 1 2 RIGHT X2").args, [1, 2, "right", 2]);
  assert.deepEqual(cmd("click 1 2 x+1").args, [1, 2, "left", 1]);
  assert.equal(invalid("click 1 2 x4"), "unknown click option x4");
  assert.equal(invalid("click 1 2 twice"), "unknown click option twice");
  assert.equal(invalid("click 1"), "click needs X Y");
});

test("double is a two-count left click", () => {
  assert.deepEqual(cmd("double 1 2"), { verb: "click", args: [1, 2, "left", 2], text: "" });
});

test("coordinates round half away from zero, like Swift", () => {
  assert.deepEqual(cmd("move 999.6 0").args, [1000, 0]);
  assert.deepEqual(cmd("move 2.5 3.5").args, [3, 4]);
  assert.deepEqual(cmd("move 0.49999999999999994 1").args, [1, 1]);
  assert.equal(roundHalfAway(-2.5), -3);
  assert.equal(Object.is(roundHalfAway(-0.2), 0), true);
});

test("coordinates must be on the 0-1000 grid", () => {
  assert.equal(invalid("click 1200 10"), "coordinates must be on the 0-1000 grid");
  assert.equal(invalid("move -1 0"), "coordinates must be on the 0-1000 grid");
  assert.equal(invalid("drag 0 0 0 1001"), "coordinates must be on the 0-1000 grid");
  assert.equal(invalid("move 1 2 3"), "move needs X Y");
});

test("numbers follow Swift Double: hex yes, underscores and inf no", () => {
  assert.deepEqual(cmd("move 0x10 0X1p3").args, [16, 8]);
  assert.deepEqual(cmd("move 1e2 .5").args, [100, 1]);
  assert.equal(invalid("move 1_000 2"), "move needs X Y");
  assert.equal(invalid("move inf 1"), "move needs X Y");
  assert.equal(invalid("move nan 1"), "move needs X Y");
  assert.equal(swiftDouble("0x"), null);
  assert.equal(swiftDouble("-0x1.8p1"), -3);
  assert.equal(toInt("4611686018427387904"), null);
  assert.equal(swiftInt("+7"), 7);
  assert.equal(swiftInt("7.0"), null);
});

test("drag and scroll", () => {
  assert.deepEqual(cmd("drag 1 2 3 4").args, [1, 2, 3, 4]);
  assert.equal(invalid("drag 1 2 3"), "drag needs X1 Y1 X2 Y2");
  assert.deepEqual(cmd("scroll 500 500 0 -400").args, [500, 500, 0, -400]);
  assert.deepEqual(cmd("scroll 1 1 -5000 5000").args, [1, 1, -5000, 5000]);
  assert.equal(invalid("scroll 1 1 6000 0"), "scroll amount too large");
  assert.equal(invalid("scroll 1 2 3"), "scroll needs X Y DX DY");
});

test("type unescapes text", () => {
  assert.equal(cmd(String.raw`type "Hello \"Sam\"\nBye"`).text, 'Hello "Sam"\nBye');
  assert.equal(cmd(String.raw`type "a\tb \\ \q"`).text, "a\tb \\ \\q");
});

test("type into an element", () => {
  assert.deepEqual(cmd('type #4 "milk"'), { verb: "type_el", args: [4], text: "milk" });
  assert.equal(invalid('type #x "milk"'), 'type needs "text"');
  assert.equal(invalid("type hello"), 'type needs "text"');
  assert.equal(invalid('type "a" "b"'), 'type needs "text"');
});

test("unbalanced quotes are invalid", () => {
  assert.equal(invalid('type "unclosed'), "unbalanced quotes");
  assert.equal(tokenize('say "x'), null);
});

test("curly quotes: a curly opener closes on either, a straight one only on straight", () => {
  assert.equal(cmd("type \u201csmart\u201d").text, "smart");
  assert.equal(cmd("type \u201cmix\"").text, "mix");
  assert.equal(cmd('type "a \u201d b"').text, "a \u201d b");
  assert.equal(invalid('type "never \u201d'), "unbalanced quotes");
});

test("press parses chords with aliases in canonical order", () => {
  const c = cmd("press cmd+shift+t");
  assert.deepEqual(c.args[0], { key: "t", modifiers: ["shift", "cmd"] });
  assert.equal(formatLine(c), "press shift+cmd+t");
  assert.equal(formatLine(cmd("press Command+Option+Escape")), "press option+cmd+escape");
  assert.equal(formatLine(cmd("press control+alt+meta+super+fn+a")), "press ctrl+option+cmd+fn+a");
});

test("key aliases map to canonical keys", () => {
  assert.equal(canonicalKey("ESC"), "escape");
  assert.equal(canonicalKey("backspace"), "delete");
  assert.equal(canonicalKey("del"), "forwarddelete");
  assert.equal(canonicalKey("page_up"), "pageup");
  assert.equal(canonicalKey("ArrowLeft"), "left");
  assert.equal(canonicalKey("banana"), null);
  assert.equal(canonicalKey("constructor"), null);
});

test("press errors", () => {
  assert.equal(invalid("press cmd+banana"), "unknown key cmd+banana");
  assert.equal(invalid("press cmd++"), "unknown key cmd++");
  assert.equal(invalid("press hyper+a"), "unknown key hyper+a");
  assert.equal(invalid("press a b"), "press needs one key or #N");
  assert.equal(invalid("press"), "press needs one key or #N");
  assert.equal(parseChord("shift+"), null);
});

test("press, focus and element ids", () => {
  assert.deepEqual(cmd("press #12"), { verb: "press_el", args: [12], text: "" });
  assert.deepEqual(cmd("press #+5").args, [5]);
  assert.deepEqual(cmd("focus #3"), { verb: "focus_el", args: [3], text: "" });
  assert.equal(invalid("press #-1"), "unknown key #-1");
  assert.equal(invalid("focus 3"), "focus needs #N");
  assert.equal(invalid("focus #3 #4"), "focus needs #N");
});

test("open trims spaces and tabs and checks length", () => {
  assert.deepEqual(cmd('open " Notes\t"'), { verb: "open", args: [], text: "Notes" });
  assert.equal(invalid("open Safari"), 'open needs "Name"');
  assert.equal(invalid('open "   "'), "open needs a name or link");
  assert.equal(invalid(`open "${"a".repeat(501)}"`), "open needs a name or link");
  assert.equal(cmd(`open "${"a".repeat(500)}"`).text.length, 500);
});

test("wait accepts 0-10000 ms", () => {
  assert.deepEqual(cmd("wait 500").args, [500]);
  assert.deepEqual(cmd("wait 0").args, [0]);
  assert.deepEqual(cmd("wait 1e4").args, [10000]);
  assert.equal(invalid("wait 10001"), "wait needs 0-10000 ms");
  assert.equal(invalid("wait -1"), "wait needs 0-10000 ms");
  assert.equal(invalid("wait soon"), "wait needs 0-10000 ms");
});

test("say, ask, note and done", () => {
  assert.deepEqual(cmd('say "hi"'), { verb: "say", args: [], text: "hi" });
  assert.equal(cmd('ask "Which one?"').verb, "ask");
  assert.equal(cmd('note "remember"').verb, "note");
  assert.deepEqual(cmd("done"), { verb: "done", args: [], text: "" });
  assert.equal(cmd('done "ok"').text, "ok");
  assert.equal(invalid("done ok"), 'done needs "text"');
  assert.equal(invalid("say"), 'say needs "text"');
});

test("text is limited to 2000 characters, counted as code points", () => {
  assert.equal(cmd(`say "${"x".repeat(MAX_TEXT)}"`).text.length, MAX_TEXT);
  assert.equal(invalid(`say "${"x".repeat(MAX_TEXT + 1)}"`), "text longer than 2000 characters");
  assert.equal(cmd(`type "${"\u{1F985}".repeat(MAX_TEXT)}"`).verb, "type");
});

test("blank lines, fences and comments are skipped", () => {
  for (const l of ["", "   ", "```", "```bash", "// thinking", "\t"]) assert.deepEqual(parse(l), { kind: "skip" });
});

test("bullets are stripped", () => {
  assert.deepEqual(cmd("- click 1 2").args, [1, 2, "left", 1]);
  assert.equal(cmd("* press return").verb, "press");
  assert.equal(cmd("\u2022 wait 10").verb, "wait");
  assert.equal(cmd("- * click 3 4").verb, "click");
});

test("prose and unknown words are invalid", () => {
  assert.equal(invalid("Sure! I'll open Safari."), "unknown command sure!");
  assert.equal(invalid("jump 1 2"), "unknown command jump");
  assert.equal(invalid('"quoted" first'), "a line must start with a command word");
});

test("verbs are case-insensitive", () => {
  assert.equal(cmd("CLICK 1 2").verb, "click");
  assert.equal(cmd('OPEN "Notes"').verb, "open");
});

test("formatLine round-trips canonical lines", () => {
  const lines = ["click 1 2", "double 3 4", "click 5 6 right", "click 5 6 middle x3", "click 7 8 x3", String.raw`type "a\nb"`,
    "press cmd+l", "wait 500", 'open "Notes"', "move 0 1000", "drag 1 2 3 4", "scroll 1 2 -3 4", "press #3", "focus #9",
    'type #4 "milk"', 'say "hi"', 'ask "q?"', 'note "n"', 'done "ok"', String.raw`say "tab\there \"q\" \\"`];
  for (const s of lines) assert.equal(formatLine(cmd(s)), s);
});

test("parse(formatLine(c)) gives c back for generated commands", () => {
  let seed = 42;
  const rnd = (n) => ((seed = (seed * 1103515245 + 12345) % 2147483648), seed % n);
  const texts = ["", "plain", 'quo"te', "back\\slash", "new\nline", "tab\there", "\u201ccurly\u201d", "\u{1F985}"];
  for (let i = 0; i < 300; i++) {
    const kind = rnd(8);
    let c;
    if (kind === 0) c = { verb: "click", args: [rnd(1001), rnd(1001), ["left", "right", "middle"][rnd(3)], 1 + rnd(3)], text: "" };
    else if (kind === 1) c = { verb: "move", args: [rnd(1001), rnd(1001)], text: "" };
    else if (kind === 2) c = { verb: "scroll", args: [rnd(1001), rnd(1001), rnd(10001) - 5000, rnd(10001) - 5000], text: "" };
    else if (kind === 3) c = { verb: "type", args: [], text: texts[rnd(texts.length)] };
    else if (kind === 4) c = { verb: "type_el", args: [rnd(500)], text: texts[rnd(texts.length)] };
    else if (kind === 5) c = { verb: "wait", args: [rnd(10001)], text: "" };
    else if (kind === 6) c = { verb: ["say", "ask", "note", "done"][rnd(4)], args: [], text: texts[rnd(texts.length)] };
    else c = { verb: "press", args: [makeChord(["a", "return", "f5", "left", ","][rnd(5)], ["cmd", "shift", "ctrl", "option", "fn"].filter(() => rnd(2)))], text: "" };
    assert.deepEqual(cmd(formatLine(c)), c, formatLine(c));
  }
});

test("quote escapes backslashes, quotes, newlines and tabs", () => {
  assert.equal(quote('a"b\\c\nd\te'), String.raw`"a\"b\\c\nd\te"`);
});

test("chords print in ctrl, option, shift, cmd, fn order without duplicates", () => {
  assert.equal(chordToString(makeChord("w", ["cmd", "shift", "cmd"])), "shift+cmd+w");
  assert.deepEqual(parseChord("cmd+command+q"), { key: "q", modifiers: ["cmd"] });
});

test("helpers: isAction, elementId, targetPoint", () => {
  assert.equal(isAction(cmd('say "x"')), false);
  assert.equal(isAction(cmd("wait 1")), false);
  assert.equal(isAction(cmd("click 1 2")), true);
  assert.equal(elementId(cmd('type #7 "x"')), 7);
  assert.equal(elementId(cmd("click 1 2")), null);
  assert.deepEqual(targetPoint(cmd("click 1 2")), [1, 2]);
  assert.deepEqual(targetPoint(cmd("drag 1 2 3 4")), [3, 4]);
  assert.equal(targetPoint(cmd("move 1 2")), null);
});

test("describe gives plain English", () => {
  assert.equal(describe(cmd("click 1 2")), "Click at (1, 2)");
  assert.equal(describe(cmd("double 1 2")), "Double-click at (1, 2)");
  assert.equal(describe(cmd("click 1 2 right")), "Right-click at (1, 2)");
  assert.equal(describe(cmd("press cmd+q")), "Press cmd+q");
  assert.equal(describe(cmd('open "Notes"')), "Open Notes");
  assert.equal(describe(cmd("done")), "Finish");
});
