/** Page wiring: the safety-gate playground, the sample-task replay and small page helpers. */

import { ELEMENT_KINDS, LAB_EXAMPLES, VERDICT_LABEL, type ElementKind, type LabInput, evaluate } from "./lab.js";
import { type EventStatus, type ReplayEvent, SAMPLE_TASKS, findTask, replay } from "./replay.js";

type Attrs = Record<string, string>;

function h<K extends keyof HTMLElementTagNameMap>(tag: K, attrs: Attrs = {}, ...children: (Node | string)[]): HTMLElementTagNameMap[K] {
  const node = document.createElement(tag);
  for (const [k, v] of Object.entries(attrs)) node.setAttribute(k, v);
  for (const c of children) node.append(c);
  return node;
}

function byId<T extends HTMLElement>(id: string): T | null {
  return document.getElementById(id) as T | null;
}

const reducedMotion = (): boolean =>
  typeof window.matchMedia === "function" && window.matchMedia("(prefers-reduced-motion: reduce)").matches;

/* ---------- Playground ---------- */

function setupLab(): void {
  const form = byId<HTMLFormElement>("lab");
  const line = byId<HTMLInputElement>("lab-line");
  const app = byId<HTMLInputElement>("lab-app");
  const kind = byId<HTMLSelectElement>("lab-kind");
  const name = byId<HTMLInputElement>("lab-name");
  const out = byId<HTMLElement>("lab-result");
  const examples = byId<HTMLElement>("lab-examples");
  if (!form || !line || !app || !kind || !name || !out) return;

  if (kind.options.length === 0) {
    for (const k of ELEMENT_KINDS) kind.append(h("option", { value: k.value }, k.label));
    kind.value = "button";
  }

  const read = (): LabInput => ({
    line: line.value,
    app: app.value,
    elementKind: kind.value as ElementKind,
    elementName: name.value,
  });

  const render = (): void => {
    const r = evaluate(read());
    out.replaceChildren();
    out.dataset["verdict"] = "";
    if (r.kind === "empty") {
      out.append(h("p", { class: "muted" }, "Type a command line to see how Kestrel reads it."));
      return;
    }
    if (r.kind === "skip") {
      out.dataset["verdict"] = "skip";
      out.append(h("p", { class: "verdict-badge badge-skip" }, "Skipped"), h("p", {}, r.message));
      return;
    }
    if (r.kind === "invalid") {
      out.dataset["verdict"] = "invalid";
      out.append(
        h("p", { class: "verdict-badge badge-invalid" }, "Not a command"),
        h("p", {}, `Parser: ${r.reason}. Kestrel ignores the line and tells Gemini why.`),
      );
      return;
    }
    out.dataset["verdict"] = r.verdict.kind;
    const dl = h(
      "dl",
      { class: "parse-facts" },
      h("dt", {}, "Reads as"),
      h("dd", {}, r.description),
      h("dt", {}, "Canonical line"),
      h("dd", {}, h("code", {}, r.canonical)),
      h("dt", {}, "Verb"),
      h("dd", {}, h("code", {}, r.command.verb)),
    );
    out.append(h("p", { class: `verdict-badge badge-${r.verdict.kind}` }, VERDICT_LABEL[r.verdict.kind]));
    if (r.verdict.reason) out.append(h("p", { class: "verdict-reason" }, r.verdict.reason));
    out.append(dl);
  };

  form.addEventListener("input", render);
  form.addEventListener("change", render);
  form.addEventListener("submit", (e) => {
    e.preventDefault();
    render();
  });

  if (examples && examples.childElementCount === 0) {
    LAB_EXAMPLES.forEach((ex) => {
      const b = h("button", { type: "button", class: "chip" }, ex.line);
      b.title = `In ${ex.app}${ex.elementName ? `, on \u201c${ex.elementName}\u201d` : ""}`;
      b.addEventListener("click", () => {
        line.value = ex.line;
        app.value = ex.app;
        kind.value = ex.elementKind;
        name.value = ex.elementName;
        render();
        line.focus();
      });
      examples.append(b);
    });
  }
  render();
}

/* ---------- Replay ---------- */

const STATUS_TEXT: Readonly<Record<EventStatus, string>> = {
  skipped: "skipped",
  ignored: "ignored",
  said: "says",
  noted: "note",
  waited: "wait",
  ran: "allowed",
  approved: "asked \u2192 yes",
  declined: "asked \u2192 no",
  blocked: "refused",
  limit: "limit",
  done: "done",
  asked: "asks you",
};

const STATUS_TONE: Readonly<Record<EventStatus, string>> = {
  skipped: "skip",
  ignored: "invalid",
  said: "info",
  noted: "info",
  waited: "info",
  ran: "allow",
  approved: "confirm",
  declined: "deny",
  blocked: "deny",
  limit: "deny",
  done: "allow",
  asked: "info",
};

function eventItem(e: ReplayEvent): HTMLLIElement {
  return h(
    "li",
    { class: `replay-line tone-${STATUS_TONE[e.status]}` },
    h("code", { class: "replay-raw" }, e.raw),
    h("span", { class: `status status-${STATUS_TONE[e.status]}` }, STATUS_TEXT[e.status]),
    h("span", { class: "replay-msg" }, e.message),
  );
}

function setupReplay(): void {
  const select = byId<HTMLSelectElement>("replay-task");
  const play = byId<HTMLButtonElement>("replay-play");
  const log = byId<HTMLOListElement>("replay-log");
  const request = byId<HTMLElement>("replay-request");
  const outcome = byId<HTMLElement>("replay-outcome");
  if (!select || !play || !log || !request || !outcome) return;

  if (select.options.length === 0) {
    for (const t of SAMPLE_TASKS) select.append(h("option", { value: t.id }, t.title));
  }

  let timer: number | undefined;
  let running = false;

  const stop = (): void => {
    if (timer !== undefined) window.clearTimeout(timer);
    timer = undefined;
    running = false;
    play.textContent = "Replay";
    play.setAttribute("aria-pressed", "false");
  };

  const showRequest = (): void => {
    const task = findTask(select.value) ?? SAMPLE_TASKS[0];
    if (!task) return;
    request.textContent = `\u201c${task.request}\u201d`;
  };

  const start = (): void => {
    stop();
    const task = findTask(select.value) ?? SAMPLE_TASKS[0];
    if (!task) return;
    const result = replay(task);
    log.replaceChildren();
    outcome.textContent = "";
    showRequest();
    running = true;
    play.textContent = "Stop";
    play.setAttribute("aria-pressed", "true");
    const delay = reducedMotion() ? 0 : 750;
    let i = 0;
    const tick = (): void => {
      const e = result.events[i];
      if (!e) {
        const o = result.outcome;
        outcome.textContent =
          o.kind === "done" ? `Finished: ${o.text}`
          : o.kind === "asked" ? `Waiting for your answer: ${o.text}`
          : o.kind === "stopped" ? `Stopped. ${o.text}`
          : o.kind === "out_of_actions" ? `Stopped at the step limit (${o.text}).`
          : o.text;
        outcome.dataset["kind"] = o.kind;
        stop();
        return;
      }
      log.append(eventItem(e));
      i += 1;
      timer = window.setTimeout(tick, delay);
    };
    tick();
  };

  play.addEventListener("click", () => (running ? stop() : start()));
  select.addEventListener("change", () => {
    stop();
    log.replaceChildren();
    outcome.textContent = "";
    showRequest();
  });
  showRequest();
}

/* ---------- Small helpers ---------- */

function setupCopyButtons(): void {
  document.querySelectorAll<HTMLElement>("pre[data-copy]").forEach((pre) => {
    const code = pre.querySelector("code");
    if (!code || pre.querySelector(".copy")) return;
    const b = h("button", { type: "button", class: "copy", "aria-label": "Copy commands" }, "Copy");
    b.addEventListener("click", () => {
      const text = code.textContent ?? "";
      const done = (msg: string): void => {
        b.textContent = msg;
        window.setTimeout(() => (b.textContent = "Copy"), 1500);
      };
      if (navigator.clipboard?.writeText) {
        navigator.clipboard.writeText(text).then(() => done("Copied"), () => done("Select and copy"));
      } else {
        done("Select and copy");
      }
    });
    pre.append(b);
  });
}

function setupNav(): void {
  const toggle = byId<HTMLButtonElement>("nav-toggle");
  const menu = byId<HTMLElement>("nav-menu");
  if (!toggle || !menu) return;
  toggle.addEventListener("click", () => {
    const open = toggle.getAttribute("aria-expanded") === "true";
    toggle.setAttribute("aria-expanded", String(!open));
    menu.classList.toggle("open", !open);
  });
  menu.addEventListener("click", (e) => {
    if ((e.target as HTMLElement).closest("a")) {
      toggle.setAttribute("aria-expanded", "false");
      menu.classList.remove("open");
    }
  });
}

function setupTabs(): void {
  const tabs = Array.from(document.querySelectorAll<HTMLButtonElement>('[role="tab"]'));
  const activate = (tab: HTMLButtonElement, focus: boolean): void => {
    for (const t of tabs) {
      const selected = t === tab;
      t.setAttribute("aria-selected", String(selected));
      t.tabIndex = selected ? 0 : -1;
      const panel = byId<HTMLElement>(t.getAttribute("aria-controls") ?? "");
      if (panel) panel.hidden = !selected;
    }
    if (focus) tab.focus();
  };
  tabs.forEach((tab, i) => {
    tab.addEventListener("click", () => activate(tab, false));
    tab.addEventListener("keydown", (e) => {
      const n = tabs.length;
      let next: number | null = null;
      if (e.key === "ArrowRight") next = (i + 1) % n;
      else if (e.key === "ArrowLeft") next = (i - 1 + n) % n;
      else if (e.key === "Home") next = 0;
      else if (e.key === "End") next = n - 1;
      if (next !== null) {
        e.preventDefault();
        const t = tabs[next];
        if (t) activate(t, true);
      }
    });
  });
}

function setupYear(): void {
  const y = byId<HTMLElement>("year");
  if (y) y.textContent = String(new Date().getFullYear());
}

let started = false;

/** Wire up the page. Safe to call more than once: later calls do nothing. */
export function init(): void {
  if (started) return;
  started = true;
  document.documentElement.classList.add("js");
  setupNav();
  setupTabs();
  setupLab();
  setupReplay();
  setupCopyButtons();
  setupYear();
}

if (typeof document !== "undefined") {
  if (document.readyState === "loading") document.addEventListener("DOMContentLoaded", init, { once: true });
  else init();
}
