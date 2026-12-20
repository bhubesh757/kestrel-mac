// A tiny DOM stand-in, just enough to run dist/main.js in Node without a browser.

class Text {
  constructor(text) { this.nodeType = 3; this.text = String(text); this.parent = null; }
  get textContent() { return this.text; }
}

export class FakeElement {
  constructor(doc, tag) {
    this.ownerDocument = doc;
    this.nodeType = 1;
    this.tagName = tag.toUpperCase();
    this.attrs = new Map();
    this.children = [];
    this.parent = null;
    this.dataset = {};
    this.listeners = {};
    this.hidden = false;
    this.tabIndex = 0;
    this._value = undefined;
    this.title = "";
    const self = this;
    this.classList = {
      set: new Set(),
      add(...c) { c.forEach((x) => this.set.add(x)); },
      remove(...c) { c.forEach((x) => this.set.delete(x)); },
      toggle(c, force) { const on = force ?? !this.set.has(c); if (on) this.set.add(c); else this.set.delete(c); return on; },
      contains(c) { return this.set.has(c) || (self.getAttribute("class") ?? "").split(/\s+/).includes(c); },
    };
  }
  setAttribute(k, v) { this.attrs.set(k, String(v)); if (k === "id") this.ownerDocument.ids.set(String(v), this); }
  getAttribute(k) { return this.attrs.has(k) ? this.attrs.get(k) : null; }
  get id() { return this.getAttribute("id") ?? ""; }
  append(...nodes) {
    for (const n of nodes) {
      const node = typeof n === "string" ? new Text(n) : n;
      node.parent = this;
      this.children.push(node);
      if (node.nodeType === 1 && node.id) this.ownerDocument.ids.set(node.id, node);
    }
  }
  replaceChildren(...nodes) { this.children = []; this.append(...nodes); }
  get elementChildren() { return this.children.filter((c) => c.nodeType === 1); }
  get childElementCount() { return this.elementChildren.length; }
  get textContent() { return this.children.map((c) => c.textContent).join(""); }
  set textContent(v) { this.children = [new Text(v)]; }
  get options() { return this.elementChildren.filter((c) => c.tagName === "OPTION"); }
  get value() {
    if (this.tagName === "SELECT") return this._value ?? this.options[0]?.getAttribute("value") ?? "";
    return this._value ?? this.getAttribute("value") ?? "";
  }
  set value(v) { this._value = String(v); }
  addEventListener(type, fn) { (this.listeners[type] ??= []).push(fn); }
  dispatch(type, extra = {}) {
    const ev = { type, target: this, defaultPrevented: false, preventDefault() { this.defaultPrevented = true; }, ...extra };
    let node = this;
    while (node) { for (const fn of node.listeners?.[type] ?? []) fn(ev); node = node.parent; }
    return ev;
  }
  click() { return this.dispatch("click"); }
  focus() { this.ownerDocument.activeElement = this; }
  closest(sel) {
    let n = this;
    while (n) { if (n.nodeType === 1 && matches(n, sel)) return n; n = n.parent; }
    return null;
  }
  all() { return this.elementChildren.flatMap((c) => [c, ...c.all()]); }
  querySelector(sel) { return this.all().find((n) => matches(n, sel)) ?? null; }
  querySelectorAll(sel) { return this.all().filter((n) => matches(n, sel)); }
}

function matches(n, sel) {
  let m;
  if ((m = /^\[([\w-]+)="([^"]*)"\]$/.exec(sel))) return n.getAttribute(m[1]) === m[2];
  if ((m = /^(\w+)\[([\w-]+)\]$/.exec(sel))) return n.tagName === m[1].toUpperCase() && n.getAttribute(m[2]) !== null;
  if ((m = /^\.([\w-]+)$/.exec(sel))) return n.classList.contains(m[1]);
  return n.tagName === sel.toUpperCase();
}

export function createDocument() {
  const doc = {
    ids: new Map(),
    readyState: "complete",
    activeElement: null,
    createElement(tag) { return new FakeElement(doc, tag); },
    getElementById(id) { return doc.ids.get(id) ?? null; },
    addEventListener() {},
  };
  doc.documentElement = new FakeElement(doc, "html");
  doc.body = new FakeElement(doc, "body");
  doc.documentElement.append(doc.body);
  doc.querySelectorAll = (sel) => doc.documentElement.querySelectorAll(sel);
  doc.querySelector = (sel) => doc.documentElement.querySelector(sel);
  return doc;
}

/** Build elements from [tag, attrs, children] tuples under body. */
export function build(doc, specs, parent = doc.body) {
  for (const [tag, attrs = {}, kids = []] of specs) {
    const el = doc.createElement(tag);
    for (const [k, v] of Object.entries(attrs)) el.setAttribute(k, v);
    parent.append(el);
    if (typeof kids === "string") el.append(kids);
    else build(doc, kids, el);
  }
}
