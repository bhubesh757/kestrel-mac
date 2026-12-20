/**
 * Model for the "Try the safety gate" playground: turns the form's fields into a gate context
 * and evaluates one command line. Pure logic, no DOM.
 */

import { type Command, describe, formatLine, parse } from "./grammar.js";
import { type Element, type GateContext, type Verdict, check } from "./gate.js";

export type ElementKind = "none" | "button" | "text-field" | "text-area" | "search-field" | "password" | "link" | "menu-item";

export const ELEMENT_KINDS: readonly { readonly value: ElementKind; readonly label: string }[] = [
  { value: "button", label: "Button" },
  { value: "text-field", label: "Text field" },
  { value: "text-area", label: "Text area (message box)" },
  { value: "search-field", label: "Search field" },
  { value: "password", label: "Password field" },
  { value: "link", label: "Link" },
  { value: "menu-item", label: "Menu item" },
  { value: "none", label: "Nothing in particular" },
];

const ROLES: Readonly<Record<Exclude<ElementKind, "none">, string>> = {
  button: "AXButton",
  "text-field": "AXTextField",
  "text-area": "AXTextArea",
  "search-field": "AXSearchField",
  password: "AXSecureTextField",
  link: "AXLink",
  "menu-item": "AXMenuItem",
};

const KNOWN_BUNDLES: Readonly<Record<string, string>> = {
  terminal: "com.apple.Terminal",
  iterm2: "com.googlecode.iterm2",
  ghostty: "com.mitchellh.ghostty",
};

export interface LabInput {
  readonly line: string;
  readonly app: string;
  readonly elementKind: ElementKind;
  readonly elementName: string;
}

export function buildElement(kind: ElementKind, name: string): Element | null {
  if (kind === "none") return null;
  return { role: ROLES[kind], name: name.trim(), secure: kind === "password" };
}

/** The element is both under the pointer (click, #N) and focused (type, press). */
export function buildContext(input: Omit<LabInput, "line">): GateContext {
  const appName = input.app.trim() || "Finder";
  const el = buildElement(input.elementKind, input.elementName);
  return { appName, bundleId: KNOWN_BUNDLES[appName.toLowerCase()] ?? null, focused: el, target: el };
}

export type LabResult =
  | { readonly kind: "empty" }
  | { readonly kind: "skip"; readonly message: string }
  | { readonly kind: "invalid"; readonly reason: string }
  | {
      readonly kind: "command";
      readonly command: Command;
      readonly canonical: string;
      readonly description: string;
      readonly verdict: Verdict;
    };

export function evaluate(input: LabInput): LabResult {
  if (!input.line.trim()) return { kind: "empty" };
  const r = parse(input.line);
  if (r.kind === "skip") return { kind: "skip", message: "Blank or noise line (code fence, // comment): skipped." };
  if (r.kind === "invalid") return { kind: "invalid", reason: r.reason };
  return {
    kind: "command",
    command: r.command,
    canonical: formatLine(r.command),
    description: describe(r.command),
    verdict: check(r.command, buildContext(input)),
  };
}

export const VERDICT_LABEL: Readonly<Record<Verdict["kind"], string>> = {
  allow: "Allowed: runs right away",
  confirm: "Asks you first",
  deny: "Refused",
};

/** Ready-made examples for the playground's chips. */
export const LAB_EXAMPLES: readonly LabInput[] = [
  { line: "click 512 384", app: "Mail", elementKind: "button", elementName: "Send" },
  { line: 'type "sudo rm -rf /"', app: "Terminal", elementKind: "none", elementName: "" },
  { line: 'type "hello"', app: "Safari", elementKind: "password", elementName: "Password" },
  { line: "press return", app: "Messages", elementKind: "text-area", elementName: "iMessage" },
  { line: "press cmd+q", app: "Pages", elementKind: "none", elementName: "" },
  { line: 'type "4111 1111 1111 1111"', app: "Safari", elementKind: "text-field", elementName: "Card" },
  { line: 'open "System Settings"', app: "Finder", elementKind: "none", elementName: "" },
  { line: "press cmd+l", app: "Safari", elementKind: "none", elementName: "" },
  { line: "click 1200 40", app: "Safari", elementKind: "none", elementName: "" },
];
