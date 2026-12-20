import { test } from "node:test";
import assert from "node:assert/strict";
import { buildContext, buildElement, evaluate, LAB_EXAMPLES, ELEMENT_KINDS, VERDICT_LABEL } from "../dist/lab.js";

const input = (line, app = "Finder", elementKind = "none", elementName = "") => ({ line, app, elementKind, elementName });

test("buildContext fills the app and marks known terminals", () => {
  assert.equal(buildContext(input("", "  ")).appName, "Finder");
  assert.equal(buildContext(input("", "Terminal")).bundleId, "com.apple.Terminal");
  const ctx = buildContext(input("", "Mail", "button", " Send "));
  assert.deepEqual(ctx.target, { role: "AXButton", name: "Send", secure: false });
  assert.equal(ctx.focused, ctx.target);
  assert.equal(buildElement("none", "x"), null);
  assert.equal(buildElement("password", "").secure, true);
});

test("evaluate reports empty, skipped, invalid and parsed lines", () => {
  assert.equal(evaluate(input("   ")).kind, "empty");
  assert.equal(evaluate(input("```")).kind, "skip");
  assert.deepEqual(evaluate(input("jump 1 2")), { kind: "invalid", reason: "unknown command jump" });
  const r = evaluate(input("CLICK 1 2", "Mail", "button", "Send"));
  assert.equal(r.kind, "command");
  assert.equal(r.canonical, "click 1 2");
  assert.equal(r.verdict.kind, "confirm");
});

test("the examples give the verdicts the page promises", () => {
  const got = LAB_EXAMPLES.map((ex) => {
    const r = evaluate(ex);
    return r.kind === "command" ? r.verdict.kind : r.kind;
  });
  assert.deepEqual(got, ["confirm", "deny", "deny", "confirm", "confirm", "confirm", "confirm", "allow", "invalid"]);
});

test("element kinds and verdict labels are complete", () => {
  assert.equal(new Set(ELEMENT_KINDS.map((k) => k.value)).size, ELEMENT_KINDS.length);
  for (const k of ELEMENT_KINDS) assert.equal(evaluate(input("click 1 1", "Finder", k.value, "Cancel")).kind, "command");
  assert.deepEqual(Object.keys(VERDICT_LABEL).sort(), ["allow", "confirm", "deny"]);
});
