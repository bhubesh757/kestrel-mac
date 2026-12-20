"""The harness loop (same as the Swift core), after freefall's brain/loop.py (MIT).

Per step: fresh snapshot -> context -> stream the model -> each complete line runs through
parse -> safety gate -> (user OK) -> executor while the model keeps writing. Then settle and repeat.
"""

from __future__ import annotations

import threading
import time
from dataclasses import dataclass, field
from typing import Callable, Iterable, Protocol

from . import gate as gate_mod
from .commands import Invalid, parse
from .prompt import LineSplitter, Snapshot, build_context, plain, system_prompt


class Desktop(Protocol):
    def snapshot(self) -> Snapshot: ...
    def gate_context(self, cmd, snap: Snapshot) -> gate_mod.GateContext: ...
    def perform(self, cmd, snap: Snapshot) -> None: ...


class Model(Protocol):
    def stream(self, system: str, turns: list[dict]) -> Iterable[str]: ...


@dataclass
class Outcome:
    kind: str  # done | asked | stopped | failed | out_of_steps
    text: str = ""


@dataclass
class Config:
    max_turns: int = 25
    max_actions_per_turn: int = 8
    settle_seconds: float = 0.7
    history_turns: int = 3
    language: str | None = None

    def __post_init__(self) -> None:  # same bounds as the Swift AgentConfig
        self.max_turns = max(1, min(int(self.max_turns), 200))
        self.max_actions_per_turn = max(1, int(self.max_actions_per_turn))
        self.settle_seconds = max(0.0, float(self.settle_seconds))
        self.history_turns = max(0, int(self.history_turns))


@dataclass
class _Turn:
    confirmed: list
    notes: list
    feedback: list = field(default_factory=list)
    actions: int = 0
    commands: int = 0


def describe(cmd, ctx: gate_mod.GateContext) -> str:
    app = f" in {ctx.app_name}" if ctx.app_name else ""
    target = ctx.target.name.strip(" \t") if ctx.target and ctx.target.name.strip(" \t") else None

    def on(fallback):
        return f"\u201c{_clip(target)}\u201d" if target else fallback

    v = cmd.verb
    if v == "move":
        return "Move the pointer"
    if v == "scroll":
        return f"Scroll{app}"
    if v == "focus_el":
        return f"Focus {on('a field')}{app}"
    if v == "wait":
        return f"Wait {cmd.args[0]} ms"
    if v in ("say", "ask", "note", "done"):
        return _clip(cmd.text)
    if v == "click":
        _, _, b, n = cmd.args
        verb = "Double-click" if n == 2 else ("Right-click" if b == "right" else "Click")
        return f"{verb} {on('a spot')}{app}"
    if v == "type":
        return f"Type \u201c{_clip(cmd.text)}\u201d{app}"
    if v == "type_el":
        return f"Type \u201c{_clip(cmd.text)}\u201d into {on('a field')}{app}"
    if v == "press":
        return f"Press {cmd.args[0]}{app}"
    if v == "press_el":
        return f"Press {on('a control')}{app}"
    if v == "open":
        return f"Open {_clip(cmd.text)}"
    if v == "drag":
        return f"Drag to {on('a spot')}{app}"
    return cmd.line


def _clip(s: str) -> str:
    s = s.replace("\n", "\u23ce")
    return s if len(s) <= 80 else s[:80] + "\u2026"


class Agent:
    def __init__(self, model: Model, desktop: Desktop, confirm: Callable[[str, str], bool],
                 on_event: Callable[[str, str], None] | None = None, config: Config | None = None):
        self.model, self.desktop, self.confirm = model, desktop, confirm
        self.on_event = on_event or (lambda kind, text: None)
        self.config = config or Config()
        self._stop = threading.Event()

    def stop(self) -> None:
        self._stop.set()

    def run(self, task: str, conversation: list[str] | None = None) -> Outcome:
        self._stop.clear()
        cfg = self.config
        system = system_prompt(cfg.language)
        history: list[dict] = []
        confirmed: list[str] = []
        notes: list[str] = []
        feedback: list[str] = []
        empty = 0

        for turn in range(1, cfg.max_turns + 1):
            if self._stop.is_set():
                return Outcome("stopped", "Stopped.")
            self.on_event("status", f"Looking at the screen \u00b7 step {turn} of {cfg.max_turns}")
            try:
                snap = self.desktop.snapshot()
            except Exception as e:  # noqa: BLE001 - shown to the user
                return Outcome("failed", f"I couldn't read the screen: {e}")
            context = build_context(task, turn, cfg.max_turns, snap, confirmed, feedback, notes, conversation or [])
            turns = history[-cfg.history_turns * 2:] if cfg.history_turns else []
            if turns and turns[0]["role"] == "model":
                turns = turns[1:]
            turns = turns + [{"role": "user", "text": context, "jpeg": snap.jpeg}]

            state = _Turn(confirmed=list(confirmed), notes=list(notes))
            reply = ""
            finished: Outcome | None = None
            self.on_event("status", f"Thinking \u00b7 step {turn}")
            for attempt in (1, 2):
                splitter = LineSplitter()
                try:
                    ended = False
                    for delta in self.model.stream(system, turns):
                        if self._stop.is_set():
                            return Outcome("stopped", "Stopped.")
                        reply += delta
                        for line in splitter.feed(delta):
                            result = self._handle(line, snap, state)
                            if result is not None:
                                ended = True
                                if isinstance(result, Outcome):
                                    finished = result
                                break
                        if ended:
                            break
                    if not ended:
                        for line in splitter.flush():
                            result = self._handle(line, snap, state)
                            if isinstance(result, Outcome):
                                finished = result
                    break
                except Exception as e:  # noqa: BLE001
                    if self._stop.is_set():
                        return Outcome("stopped", "Stopped.")
                    if attempt == 1 and state.actions == 0 and state.commands == 0:
                        reply = ""
                        self.on_event("notice", "The model connection dropped; trying once more.")
                        time.sleep(1)
                        continue
                    return Outcome("failed", str(e))

            confirmed, notes, feedback = state.confirmed, state.notes, state.feedback
            history += [{"role": "user", "text": context}, {"role": "model", "text": reply or "(no reply)"}]
            if finished:
                return finished
            if state.commands == 0:
                empty += 1
                if empty >= 3:
                    return Outcome("failed", "The model kept replying without usable commands.")
                feedback.append("Your last reply had no usable commands. Reply with command lines only, from the list.")
            else:
                empty = 0
            if state.actions and cfg.settle_seconds:
                time.sleep(cfg.settle_seconds)
        return Outcome("out_of_steps", str(cfg.max_turns))

    END_TURN = "end"

    def _handle(self, line: str, snap: Snapshot, st: _Turn):
        """None = keep going, END_TURN = stop this step, Outcome = finish the task."""
        if self._stop.is_set():
            return Outcome("stopped", "Stopped.")
        cmd = parse(line)
        if cmd is None:
            return None
        if isinstance(cmd, Invalid):
            st.feedback.append(f'Ignored "{plain(line, 80)}": {cmd}')
            return None
        st.commands += 1
        v = cmd.verb
        if v == "say":
            self.on_event("say", cmd.text)
            return None
        if v == "note":
            st.notes.append(cmd.text)
            return None
        if v == "done":
            return Outcome("done", cmd.text)
        if v == "ask":
            return Outcome("asked", cmd.text)
        if v == "wait":
            time.sleep(cmd.args[0] / 1000)
            return None
        if st.actions >= self.config.max_actions_per_turn:
            st.feedback.append(f"Only {self.config.max_actions_per_turn} actions run per step; check the new screenshot.")
            return self.END_TURN
        if cmd.element_id is not None and snap.element(cmd.element_id) is None:
            st.feedback.append(f"#{cmd.element_id} is not in this step's element list.")
            return self.END_TURN
        ctx = self.desktop.gate_context(cmd, snap)
        verdict, why = gate_mod.check(cmd, ctx)
        if verdict == "deny":
            st.feedback.append(f"Refused {cmd.line}: {why}")
            self.on_event("notice", f"Blocked: {why}")
            return self.END_TURN
        if verdict == "confirm":
            self.on_event("status", "Waiting for your OK")
            action = describe(cmd, ctx)
            if not self.confirm(action, why):
                return Outcome("stopped", f"You said no to: {action}.")
            if self._stop.is_set():
                return Outcome("stopped", "Stopped.")
        try:
            self.desktop.perform(cmd, snap)
        except Exception as e:  # noqa: BLE001
            st.feedback.append(f"{cmd.line} failed: {e}")
            return self.END_TURN
        st.actions += 1
        st.confirmed.append(cmd.line)
        self.on_event("action", describe(cmd, ctx))
        return self.END_TURN if v == "open" else None
