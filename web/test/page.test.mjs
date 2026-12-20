import { test } from "node:test";
import assert from "node:assert/strict";
import { readFileSync, existsSync, readdirSync } from "node:fs";
import { fileURLToPath } from "node:url";
import { dirname, join } from "node:path";
import { createDocument, build } from "./helpers/fakedom.mjs";

const root = join(dirname(fileURLToPath(import.meta.url)), "..");
const read = (p) => readFileSync(join(root, p), "utf8");
const html = read("index.html");

test("index.html has every element id the scripts look up", () => {
  const ids = new Set([...read("dist/main.js").matchAll(/byId\("([\w-]+)"\)/g)].map((m) => m[1]));
  assert.ok(ids.size >= 10);
  for (const id of ids) assert.match(html, new RegExp(`id="${id}"`), id);
});

test("index.html loads the compiled module and is locked down", () => {
  assert.match(html, /<script type="module" src="dist\/main\.js"><\/script>/);
  assert.ok(existsSync(join(root, "dist/main.js")));
  assert.match(html, /script-src 'self'/);
  assert.match(html, /<html lang="en">/);
  assert.match(html, /<meta name="viewport"/);
  assert.doesNotMatch(html, /<script(?![^>]*src=)[^>]*>/, "no inline scripts");
  assert.doesNotMatch(html, /\son\w+="/, "no inline event handlers");
});

test("every in-page link points at a section that exists", () => {
  for (const [, id] of html.matchAll(/href="#([\w-]+)"/g)) assert.match(html, new RegExp(`id="${id}"`), id);
});

test("images and form fields are labelled", () => {
  for (const [, id] of html.matchAll(/<(?:input|select)[^>]*\sid="([\w-]+)"/g)) assert.match(html, new RegExp(`for="${id}"`), id);
  for (const [svg] of html.matchAll(/<svg[^>]*>/g)) assert.match(svg, /aria-hidden="true"|role="img"/, svg);
});

test("the page credits freefall and covers the required sections", () => {
  assert.match(html, /https:\/\/github\.com\/walidboulanouar\/freefall/);
  for (const id of ["features", "how", "playground", "editions", "safety", "faq"]) assert.match(html, new RegExp(`id="${id}"`));
  for (const s of ["./scripts/build_app.sh", "python -m kestrel", "Import-Module ./Kestrel", "Start-Kestrel", "⌃⌥Esc", "⌃⌥Space"]) {
    assert.ok(html.includes(s), s);
  }
});

// Names of other products the site must not use, stored reversed so this file doesn't contain them.
const BANNED = new RegExp(["ianepo", "tpgtahc", "xedoc", "evidyks"].map((w) => [...w].reverse().join("")).join("|"), "i");

test("no other product's names appear anywhere in the site", () => {
  const files = ["index.html", "styles.css", "README.md", ...readdirSync(join(root, "src")).map((f) => `src/${f}`)];
  for (const f of files) {
    if (!existsSync(join(root, f))) continue;
    assert.doesNotMatch(read(f), BANNED, f);
  }
});

function setupPage() {
  const doc = createDocument();
  build(doc, [
    ["button", { id: "nav-toggle", "aria-expanded": "false" }],
    ["ul", { id: "nav-menu" }, [["li", {}, [["a", { href: "#x" }, "x"]]]]],
    ["div", { role: "tablist" }, [
      ["button", { role: "tab", id: "t1", "aria-controls": "p1", "aria-selected": "true" }],
      ["button", { role: "tab", id: "t2", "aria-controls": "p2", "aria-selected": "false" }],
    ]],
    ["div", { id: "p1" }], ["div", { id: "p2" }],
    ["form", { id: "lab" }, [
      ["input", { id: "lab-line", value: "click 512 384" }],
      ["input", { id: "lab-app", value: "Mail" }],
      ["select", { id: "lab-kind" }],
      ["input", { id: "lab-name", value: "Send" }],
    ]],
    ["div", { id: "lab-result" }],
    ["div", { id: "lab-examples" }],
    ["select", { id: "replay-task" }],
    ["button", { id: "replay-play" }],
    ["span", { id: "replay-request" }],
    ["ol", { id: "replay-log" }],
    ["p", { id: "replay-outcome" }],
    ["pre", { "data-copy": "" }, [["code", {}, "cd mac-agent"]]],
    ["span", { id: "year" }],
  ]);
  globalThis.document = doc;
  globalThis.window = {
    matchMedia: () => ({ matches: true }), // reduced motion: replay runs with no delay
    setTimeout: (fn, ms) => setTimeout(fn, ms),
    clearTimeout: (t) => clearTimeout(t),
  };
  Object.defineProperty(globalThis, "navigator", { value: { clipboard: { writeText: async () => {} } }, configurable: true });
  return doc;
}

const doc = setupPage();
const { init } = await import("../dist/main.js"); // runs init() once on import
const $ = (id) => doc.getElementById(id);

test("init renders the playground verdict and the example chips", () => {
  assert.equal(doc.documentElement.classList.contains("js"), true);
  assert.equal($("lab-kind").options.length, 8);
  assert.equal($("lab-kind").value, "button");
  assert.equal($("lab-result").dataset.verdict, "confirm");
  assert.match($("lab-result").textContent, /Asks you first/);
  assert.match($("lab-result").textContent, /“Send” can send/);
  assert.equal($("lab-examples").childElementCount, 9);
});

test("editing the form and clicking examples updates the verdict", () => {
  $("lab-line").value = 'type "sudo rm -rf /"';
  $("lab-app").value = "Terminal";
  $("lab-line").dispatch("input");
  assert.equal($("lab-result").dataset.verdict, "deny");
  $("lab-line").value = "hello there";
  $("lab-line").dispatch("input");
  assert.equal($("lab-result").dataset.verdict, "invalid");
  assert.match($("lab-result").textContent, /unknown command hello/);
  $("lab-line").value = "";
  $("lab-line").dispatch("input");
  assert.match($("lab-result").textContent, /Type a command line/);
  const chips = $("lab-examples").elementChildren;
  chips[7].click(); // press cmd+l in Safari
  assert.equal($("lab-line").value, "press cmd+l");
  assert.equal($("lab-result").dataset.verdict, "allow");
  const ev = $("lab").dispatch("submit");
  assert.equal(ev.defaultPrevented, true);
});

test("the replay streams every line and shows the outcome", async () => {
  assert.equal($("replay-task").options.length, 4);
  assert.match($("replay-request").textContent, /Groceries/);
  $("replay-play").click();
  assert.equal($("replay-play").textContent, "Stop");
  await new Promise((r) => setTimeout(r, 50));
  assert.equal($("replay-log").childElementCount, 6);
  assert.match($("replay-outcome").textContent, /^Finished: Added the Groceries note/);
  assert.equal($("replay-outcome").dataset.kind, "done");
  assert.equal($("replay-play").textContent, "Replay");

  $("replay-task").value = "checkout";
  $("replay-task").dispatch("change");
  assert.equal($("replay-log").childElementCount, 0);
  $("replay-play").click();
  await new Promise((r) => setTimeout(r, 50));
  assert.match($("replay-outcome").textContent, /^Stopped\. You said no to/);
});

test("tabs, nav toggle, copy buttons and year work", () => {
  $("t2").click();
  assert.equal($("t2").getAttribute("aria-selected"), "true");
  assert.equal($("p1").hidden, true);
  assert.equal($("p2").hidden, false);
  $("t2").dispatch("keydown", { key: "ArrowRight" });
  assert.equal($("t1").getAttribute("aria-selected"), "true");
  assert.equal(doc.activeElement, $("t1"));
  $("nav-toggle").click();
  assert.equal($("nav-toggle").getAttribute("aria-expanded"), "true");
  assert.equal(doc.querySelectorAll(".copy").length, 1);
  assert.equal($("year").textContent, String(new Date().getFullYear()));
  init(); // a second init must not duplicate generated content
  assert.equal($("lab-examples").childElementCount, 9);
  assert.equal(doc.querySelectorAll(".copy").length, 1);
});
