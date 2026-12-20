/**
 * Sample-task replay: streams a recorded model reply through the parser and the safety gate,
 * the same way the agent loop handles each line (python/kestrel/agent.py `_handle`).
 * Pure logic, no DOM, so it can be tested in Node.
 */

import { type Command, type ParseResult, describe, formatLine, isAction, parse } from "./grammar.js";
import { type Element, type GateContext, type Verdict, check } from "./gate.js";

export interface SampleStep {
  /** The raw line as the model streamed it. */
  readonly line: string;
  /** What the gate sees: the frontmost app and the element under the action. */
  readonly ctx: GateContext;
  /** How the person answers if the gate asks. Defaults to yes. */
  readonly approve?: boolean;
}

export interface SampleTask {
  readonly id: string;
  readonly title: string;
  /** What the person typed or said. */
  readonly request: string;
  readonly steps: readonly SampleStep[];
}

export type EventStatus =
  | "skipped" // blank or noise line
  | "ignored" // could not be parsed; reported back to the model
  | "said" | "noted" | "waited"
  | "ran" // action allowed and performed
  | "approved" // gate asked, person said yes, action performed
  | "declined" // gate asked, person said no: the task stops
  | "blocked" // gate refused; reported back to the model
  | "limit" // too many actions in one step
  | "done" | "asked";

export interface ReplayEvent {
  readonly index: number;
  readonly raw: string;
  readonly result: ParseResult;
  /** Canonical line for parsed commands. */
  readonly line: string | null;
  readonly verdict: Verdict | null;
  readonly status: EventStatus;
  readonly message: string;
}

export type OutcomeKind = "done" | "asked" | "stopped" | "unfinished" | "out_of_actions";

export interface ReplayResult {
  readonly events: readonly ReplayEvent[];
  readonly outcome: { readonly kind: OutcomeKind; readonly text: string };
  readonly performed: readonly string[];
}

export interface ReplayOptions {
  /** Most actions that may run before the replay stops (the per-task step limit). */
  readonly maxActions?: number;
  /** Override the recorded answers to confirmations. */
  readonly approve?: (cmd: Command, verdict: Verdict, step: SampleStep) => boolean;
}

export const DEFAULT_MAX_ACTIONS = 25;

/** Run every line of a sample task through the parser and gate. */
export function replay(task: SampleTask, options: ReplayOptions = {}): ReplayResult {
  const maxActions = options.maxActions ?? DEFAULT_MAX_ACTIONS;
  const events: ReplayEvent[] = [];
  const performed: string[] = [];
  const push = (e: Omit<ReplayEvent, "index">): void => {
    events.push({ index: events.length, ...e });
  };

  for (const step of task.steps) {
    const result = parse(step.line);
    if (result.kind === "skip") {
      push({ raw: step.line, result, line: null, verdict: null, status: "skipped", message: "Skipped (not a command)." });
      continue;
    }
    if (result.kind === "invalid") {
      push({ raw: step.line, result, line: null, verdict: null, status: "ignored", message: `Ignored: ${result.reason}.` });
      continue;
    }
    const cmd = result.command;
    const line = formatLine(cmd);
    const base = { raw: step.line, result, line };
    switch (cmd.verb) {
      case "say":
        push({ ...base, verdict: null, status: "said", message: cmd.text });
        continue;
      case "note":
        push({ ...base, verdict: null, status: "noted", message: cmd.text });
        continue;
      case "wait":
        push({ ...base, verdict: null, status: "waited", message: `Waited ${cmd.args[0]} ms.` });
        continue;
      case "done":
        push({ ...base, verdict: null, status: "done", message: cmd.text || "Done." });
        return { events, outcome: { kind: "done", text: cmd.text }, performed };
      case "ask":
        push({ ...base, verdict: null, status: "asked", message: cmd.text });
        return { events, outcome: { kind: "asked", text: cmd.text }, performed };
      default:
        break;
    }
    if (isAction(cmd) && performed.length >= maxActions) {
      push({ ...base, verdict: null, status: "limit", message: `Stopped at the limit of ${maxActions} actions.` });
      return { events, outcome: { kind: "out_of_actions", text: String(maxActions) }, performed };
    }
    const verdict = check(cmd, step.ctx);
    if (verdict.kind === "deny") {
      push({ ...base, verdict, status: "blocked", message: `Blocked: ${verdict.reason}` });
      continue;
    }
    if (verdict.kind === "confirm") {
      const yes = options.approve ? options.approve(cmd, verdict, step) : step.approve ?? true;
      if (!yes) {
        push({ ...base, verdict, status: "declined", message: `You said no to: ${describe(cmd)}.` });
        return { events, outcome: { kind: "stopped", text: `You said no to: ${describe(cmd)}.` }, performed };
      }
      performed.push(line);
      push({ ...base, verdict, status: "approved", message: `You said yes. ${describe(cmd)}.` });
      continue;
    }
    performed.push(line);
    push({ ...base, verdict, status: "ran", message: `${describe(cmd)}.` });
  }
  return { events, outcome: { kind: "unfinished", text: "The reply ended without done." }, performed };
}

const button = (name: string): Element => ({ role: "AXButton", name });
const textArea = (name: string): Element => ({ role: "AXTextArea", name });
const textField = (name: string): Element => ({ role: "AXTextField", name });
const password = (name: string): Element => ({ role: "AXSecureTextField", name, secure: true });

export const SAMPLE_TASKS: readonly SampleTask[] = [
  {
    id: "notes",
    title: "Make a grocery note",
    request: "Make a note called Groceries with milk and eggs",
    steps: [
      { line: "Sure, I'll open Notes first.", ctx: { appName: "Finder" } },
      { line: 'say "Opening Notes."', ctx: { appName: "Finder" } },
      { line: 'open "Notes"', ctx: { appName: "Finder" } },
      { line: "press cmd+n", ctx: { appName: "Notes" } },
      { line: 'type "Groceries\\nmilk\\neggs"', ctx: { appName: "Notes", focused: textArea("Note body") }, approve: true },
      { line: 'done "Added the Groceries note with milk and eggs."', ctx: { appName: "Notes" } },
    ],
  },
  {
    id: "whatsapp",
    title: "Reply to a friend",
    request: "Tell Sam on WhatsApp I'm running ten minutes late",
    steps: [
      { line: 'open "WhatsApp"', ctx: { appName: "Finder" } },
      { line: "click 180 240", ctx: { appName: "WhatsApp", target: { role: "AXCell", name: "Sam" } } },
      { line: "click 620 940", ctx: { appName: "WhatsApp", target: textArea("Type a message") } },
      { line: 'type "Running ten minutes late, sorry!"', ctx: { appName: "WhatsApp", focused: textArea("Type a message") } },
      { line: "press return", ctx: { appName: "WhatsApp", focused: textArea("Type a message") }, approve: true },
      { line: 'done "Told Sam you are running ten minutes late."', ctx: { appName: "WhatsApp" } },
    ],
  },
  {
    id: "terminal",
    title: "Check disk space in Terminal",
    request: "Free up some space, start by cleaning caches in Terminal",
    steps: [
      { line: 'open "Terminal"', ctx: { appName: "Finder" }, approve: true },
      { line: "wait 400", ctx: { appName: "Terminal" } },
      { line: 'type "sudo rm -rf ~/Library/Caches/*\\n"', ctx: { appName: "Terminal", bundleId: "com.apple.Terminal" } },
      { line: 'note "Deleting caches was refused; only measure instead."', ctx: { appName: "Terminal" } },
      { line: 'type "du -sh ~/Downloads ~/Library/Caches\\n"', ctx: { appName: "Terminal", bundleId: "com.apple.Terminal" }, approve: true },
      { line: 'ask "Downloads uses 14 GB. Want me to open it in Finder so you can choose what to remove?"', ctx: { appName: "Terminal" } },
    ],
  },
  {
    id: "checkout",
    title: "Order from a cart",
    request: "Place the order for the book in my cart",
    steps: [
      { line: 'open "https://shop.example.com/cart"', ctx: { appName: "Safari" } },
      { line: "click 500 210", ctx: { appName: "Safari", target: textField("Email") } },
      { line: 'type #9 "my-secret"', ctx: { appName: "Safari", target: password("Password") } },
      { line: "scroll 500 600 0 400", ctx: { appName: "Safari" } },
      { line: "click 820 640", ctx: { appName: "Safari", target: button("Place order") }, approve: false },
      { line: 'done "Ordered."', ctx: { appName: "Safari" } },
    ],
  },
];

export function findTask(id: string): SampleTask | undefined {
  return SAMPLE_TASKS.find((t) => t.id === id);
}
