import { test } from "node:test";
import assert from "node:assert/strict";
import { replay, SAMPLE_TASKS, findTask } from "../dist/replay.js";
import { parse, formatLine } from "../dist/grammar.js";

const task = (id) => {
  const t = findTask(id);
  assert.ok(t, id);
  return t;
};
const statuses = (r) => r.events.map((e) => e.status);

test("every sample task replays to its expected outcome", () => {
  const expected = { notes: "done", whatsapp: "done", terminal: "asked", checkout: "stopped" };
  assert.deepEqual(SAMPLE_TASKS.map((t) => t.id).sort(), Object.keys(expected).sort());
  for (const t of SAMPLE_TASKS) assert.equal(replay(t).outcome.kind, expected[t.id], t.id);
});

test("notes task: prose ignored, line break confirmed, actions performed", () => {
  const r = replay(task("notes"));
  assert.deepEqual(statuses(r), ["ignored", "said", "ran", "ran", "approved", "done"]);
  assert.deepEqual(r.performed, ['open "Notes"', "press cmd+n", String.raw`type "Groceries\nmilk\neggs"`]);
  assert.equal(r.events[4].verdict.kind, "confirm");
  assert.equal(r.outcome.text, "Added the Groceries note with milk and eggs.");
});

test("whatsapp task: Return in the message box asks first", () => {
  const r = replay(task("whatsapp"));
  const ret = r.events.find((e) => e.line === "press return");
  assert.equal(ret.status, "approved");
  assert.equal(ret.verdict.reason, "Return in WhatsApp can send a message.");
});

test("terminal task: opening Terminal asks, sudo is refused and not performed", () => {
  const r = replay(task("terminal"));
  assert.equal(r.events[0].status, "approved");
  const sudo = r.events.find((e) => e.raw.includes("sudo"));
  assert.equal(sudo.status, "blocked");
  assert.ok(!r.performed.some((l) => l.includes("sudo")));
  assert.equal(r.outcome.kind, "asked");
});

test("checkout task: password refused, order declined, task stops before done", () => {
  const r = replay(task("checkout"));
  assert.ok(r.events.some((e) => e.status === "blocked" && e.verdict.reason.includes("password")));
  const last = r.events.at(-1);
  assert.equal(last.status, "declined");
  assert.equal(r.outcome.text, "You said no to: Click at (820, 640).");
  assert.ok(!r.performed.includes("click 820 640"));
  assert.ok(!statuses(r).includes("done"));
});

test("approve option overrides recorded answers", () => {
  const no = replay(task("notes"), { approve: () => false });
  assert.equal(no.outcome.kind, "stopped");
  assert.equal(no.events.at(-1).status, "declined");
  const yes = replay(task("checkout"), { approve: () => true });
  assert.equal(yes.outcome.kind, "done");
  assert.ok(yes.performed.includes("click 820 640"));
});

test("the action limit stops a task", () => {
  const r = replay(task("notes"), { maxActions: 1 });
  assert.equal(r.outcome.kind, "out_of_actions");
  assert.equal(r.events.at(-1).status, "limit");
  assert.equal(r.performed.length, 1);
});

test("a reply without done is unfinished; blank lines are skipped", () => {
  const t = { id: "x", title: "x", request: "x", steps: [{ line: "", ctx: { appName: "Finder" } }, { line: "move 1 1", ctx: { appName: "Finder" } }] };
  const r = replay(t);
  assert.deepEqual(statuses(r), ["skipped", "ran"]);
  assert.equal(r.outcome.kind, "unfinished");
});

test("lines after done are not processed", () => {
  const t = { id: "y", title: "y", request: "y", steps: [{ line: "done", ctx: { appName: "A" } }, { line: "click 1 1", ctx: { appName: "A" } }] };
  const r = replay(t);
  assert.equal(r.events.length, 1);
  assert.deepEqual(r.performed, []);
});

test("events are numbered in order and their lines round-trip", () => {
  for (const t of SAMPLE_TASKS) {
    const r = replay(t);
    r.events.forEach((e, i) => {
      assert.equal(e.index, i);
      if (e.line !== null) {
        const p = parse(e.line);
        assert.equal(p.kind, "command");
        assert.equal(formatLine(p.command), e.line);
      }
    });
  }
});

test("findTask returns undefined for unknown ids", () => {
  assert.equal(findTask("nope"), undefined);
});
