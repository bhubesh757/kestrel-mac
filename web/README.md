# Kestrel web page

The product page for Kestrel, written in plain TypeScript with no frameworks and no npm dependencies. It includes a live "Try the safety gate" playground that runs TypeScript ports of Kestrel's command parser and safety gate in the browser.

## Layout

```
web/
  index.html          the page (loads dist/main.js as an ES module)
  styles.css          styles, light and dark
  favicon.svg
  src/grammar.ts      command grammar: parse, formatLine, chords (port of python/kestrel/commands.py)
  src/gate.ts         safety gate: check() -> allow | confirm | deny (port of python/kestrel/gate.py)
  src/replay.ts       sample tasks and the replay logic (mirrors the agent's per-line handling)
  src/lab.ts          playground model: form fields -> gate context -> verdict
  src/main.ts         DOM wiring only (playground, replay, tabs, nav, copy buttons)
  dist/*.js           compiled output (committed so the page works without a build step)
  test/*.test.mjs     node:test suites against dist/
  test/helpers/       a tiny DOM stand-in for testing main.js in Node
```

`grammar.ts`, `gate.ts`, `replay.ts` and `lab.ts` never touch the DOM, so they import cleanly in Node.

## Build

Needs Node 20 or newer and TypeScript (`tsc`) on your PATH, or use `npx tsc`.

```bash
cd mac-agent/web
npm run build        # tsc -p .  -> writes dist/*.js
```

Expect no output from `tsc` when the build is clean.

## Test

```bash
npm test             # builds, then runs node --test on test/*.test.mjs
```

Expect the run to end with `# fail 0`. The suites cover:

- `grammar.test.mjs`: every verb, error messages, chords and key aliases, Swift-style number parsing and rounding, curly quotes, and round-trips of formatted lines (including 300 generated commands)
- `gate.test.mjs`: every gate rule family (risky buttons, back-out buttons, passwords, terminal shell commands, card numbers, line breaks, close/delete/send shortcuts, Return and Space, opening apps and link schemes)
- `replay.test.mjs`: the four sample tasks and the replay engine (approvals, refusals, declines, the action limit)
- `lab.test.mjs`: the playground model and its example chips
- `page.test.mjs`: static checks on `index.html` (ids, links, labels, no inline scripts) and a run of `dist/main.js` against a stand-in DOM

## Preview

Serve the folder with any static server (ES modules don't load from `file://`):

```bash
python3 -m http.server 8080 -d web      # from mac-agent/, then open http://localhost:8080
# or, from mac-agent/web:
npx serve .
```

## Keeping the ports in step

The TypeScript parser and gate match the Python edition line for line, including Swift's number rules (`0x` hex allowed, `_` and `inf` rejected, halves rounded away from zero). One deliberate difference: element ids above 2^53 are rejected because JavaScript numbers can't hold them exactly; no real element list is that long.

When `commands.py` or `gate.py` changes, port the change to `src/grammar.ts` or `src/gate.ts` and add a test.

## Credits

Kestrel's design is adapted from the open-source [freefall](https://github.com/walidboulanouar/freefall) project (MIT). Kestrel is MIT licensed.
