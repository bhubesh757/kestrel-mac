"""Kestrel chat in the terminal.

    python -m kestrel                 # chat; type a task or a question
    /v   talk (record until Enter)    /key  save your Gemini key in the Keychain
    /model NAME  switch model         /models  list models    /speak  toggle spoken replies
    /quit                             Ctrl-C while a task runs stops it.
    Moving the mouse into the top-left corner also stops a task (failsafe).
"""

from __future__ import annotations

import getpass
import json
import os
import signal
import sys
import threading
from pathlib import Path

from .agent import Agent, Config, Outcome
from .gemini import DEFAULT_MODEL, GeminiClient, GeminiError, valid_model

SERVICE, ACCOUNT = "app.kestrel.mac.gemini", "api-key"  # the same Keychain item the Swift app uses
SETTINGS = Path.home() / ".kestrel" / "settings.json"
COLORS = {"say": "\033[36m", "action": "\033[90m", "notice": "\033[33m", "error": "\033[31m", "status": "\033[90m"}
RESET = "\033[0m"


def get_key() -> str | None:
    env = os.environ.get("GEMINI_API_KEY")
    if env:
        return env
    try:
        import keyring  # type: ignore

        return keyring.get_password(SERVICE, ACCOUNT)
    except Exception:  # noqa: BLE001
        return None


def save_key(key: str) -> bool:
    try:
        import keyring  # type: ignore

        keyring.set_password(SERVICE, ACCOUNT, key.strip())
        return True
    except Exception as e:  # noqa: BLE001
        print(f"Couldn't save to the Keychain: {e}")
        return False


def load_settings() -> dict:
    try:
        data = json.loads(SETTINGS.read_text())
    except (OSError, ValueError):
        return {}
    return data if isinstance(data, dict) else {}


def save_settings(s: dict) -> None:
    SETTINGS.parent.mkdir(mode=0o700, exist_ok=True)
    SETTINGS.write_text(json.dumps(s, indent=2))


def show(kind: str, text: str) -> None:
    if kind == "status":
        print(f"{COLORS['status']}  … {text}{RESET}")
    elif kind == "say":
        print(f"{COLORS['say']}Kestrel: {text}{RESET}")
    else:
        print(f"{COLORS.get(kind, '')}  · {text}{RESET}")


def confirm(action: str, reason: str) -> bool:
    print(f"\n\033[1;33m  Allow this step?\033[0m {action}\n  {reason}")
    try:
        return input("  Type 'yes' to allow once, anything else to say no: ").strip().lower() in ("yes", "y")
    except EOFError:
        return False


def max_steps(settings: dict) -> int:
    """The max_steps setting as a whole number (25 when it is missing or not a number)."""
    try:
        return int(settings.get("max_steps", 25))
    except (TypeError, ValueError):
        return 25


class Failsafe(threading.Thread):
    """Stops the agent when the pointer reaches the top-left corner."""

    def __init__(self, agent: Agent):
        super().__init__(daemon=True)
        self.agent, self.done = agent, threading.Event()

    def run(self):
        try:
            from AppKit import NSEvent, NSScreen  # type: ignore
        except ImportError:
            return
        top = NSScreen.screens()[0].frame().size.height
        while not self.done.wait(0.2):
            p = NSEvent.mouseLocation()
            if p.x <= 2 and p.y >= top - 2:
                self.agent.stop()
                return


def main() -> int:
    settings = load_settings()
    model = settings.get("model", DEFAULT_MODEL)
    speak_replies = settings.get("speak", False)
    language = settings.get("language")
    conversation: list[str] = []
    print("Kestrel (Python) · type a task or question · /v to talk · /help · Ctrl-C stops a task")
    if not get_key():
        print("No Gemini key yet. Type /key to save one in your Keychain (or set GEMINI_API_KEY).")

    from .mac import MacDesktop  # imported late so /help works without pyobjc
    desktop = MacDesktop()

    while True:
        try:
            line = input("\nYou: ").strip()
        except (EOFError, KeyboardInterrupt):
            print()
            return 0
        if not line:
            continue
        if line in ("/quit", "/exit"):
            return 0
        if line == "/help":
            print(__doc__)
            continue
        if line == "/key":
            key = getpass.getpass("Paste your Gemini API key (hidden): ")
            if key.strip() and save_key(key):
                print("Saved to your Keychain.")
            continue
        word, _, arg = line.partition(" ")
        if word == "/model":
            name = arg.strip()
            if valid_model(name):
                model = settings["model"] = name
                save_settings(settings)
                print(f"Model: {model}")
            else:
                print(f"Model: {model}  (use /model NAME to change)")
            continue
        if line == "/models":
            try:
                print("\n".join(GeminiClient(get_key() or "", model).list_models()))
            except GeminiError as e:
                print(e)
            continue
        if line == "/speak":
            speak_replies = settings["speak"] = not speak_replies
            save_settings(settings)
            print(f"Spoken replies {'on' if speak_replies else 'off'}.")
            continue
        if word == "/lang":
            language = settings["language"] = arg.strip() or None
            save_settings(settings)
            print(f"Language hint: {language or 'none'}")
            continue

        key = get_key()
        if not key:
            print("Add your Gemini key first: /key")
            continue
        client = GeminiClient(key, model)
        if line == "/v":
            try:
                from .voice import record_until_enter

                wav = record_until_enter()
                line = client.transcribe(wav, language or "") if wav else ""
            except ImportError:
                print("Voice needs: pip install sounddevice numpy")
                continue
            except Exception as e:  # noqa: BLE001
                print(f"Voice failed: {e}")
                continue
            if not line:
                print("I didn't catch anything.")
                continue
            print(f"You said: {line}")

        def on_event(kind, text):
            show(kind, text)
            if kind == "say" and speak_replies:
                from .voice import speak
                speak(text)

        agent = Agent(client, desktop, confirm, on_event, Config(max_turns=max_steps(settings), language=language))
        failsafe = Failsafe(agent)
        failsafe.start()
        previous = signal.signal(signal.SIGINT, lambda *_: agent.stop())
        try:
            outcome: Outcome = agent.run(line, conversation)
        finally:
            signal.signal(signal.SIGINT, previous)
            failsafe.done.set()
        conversation += [f"User: {line}", f"Kestrel ({outcome.kind}): {outcome.text}"]
        conversation = conversation[-16:]
        if outcome.kind == "done":
            if outcome.text:
                show("say", outcome.text)
        elif outcome.kind == "asked":
            show("say", outcome.text)
            if speak_replies:
                from .voice import speak
                speak(outcome.text)
        elif outcome.kind == "out_of_steps":
            show("notice", f"I stopped after {outcome.text} steps without finishing. Tell me how to continue.")
        else:
            show("error" if outcome.kind == "failed" else "notice", outcome.text)


if __name__ == "__main__":
    sys.exit(main())
