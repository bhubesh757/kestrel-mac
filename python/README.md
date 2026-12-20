# Kestrel for Mac (Python, terminal chat)

The same agent as the Swift app, as a terminal chat: type a task or a question, or `/v` to talk.
It reads the screen, asks Gemini for the next command lines, checks each one with the safety gate and runs it.

## Needs
- macOS 13+ and Python 3.10+ (`python3 --version`)
- A Gemini API key from Google AI Studio

## Set up and run

1. Open Terminal in this folder:
   ```bash
   cd ~/Downloads/mac-agent/python
   ```
2. Make a virtual environment and install the Mac packages:
   ```bash
   python3 -m venv .venv
   source .venv/bin/activate
   pip install -r requirements.txt
   ```
   Expect `Successfully installed pyobjc-... keyring-... sounddevice-... numpy-...`.
3. Run the tests (no Mac permissions needed):
   ```bash
   python -m unittest discover -s tests -t .
   ```
   Expect `Ran 142 tests` and `OK`.
4. Give Terminal the permissions: System Settings › Privacy & Security › **Accessibility**, **Screen Recording** and **Microphone** → turn on Terminal (or iTerm). Quit and reopen Terminal afterwards, then `cd` back here and `source .venv/bin/activate`.
5. Start Kestrel:
   ```bash
   python -m kestrel
   ```
   You see `Kestrel (Python) · type a task or question · /v to talk · /help · Ctrl-C stops a task`.
6. Type `/key` and paste your Gemini key (hidden). It is saved in your login Keychain, in the same item the Swift app uses.
7. Try `Open Notes and make a note called Groceries with milk and eggs`. You see steps like `… Looking at the screen · step 1 of 25` and `· Open Notes`, then `Kestrel: Added the note`. Risky steps stop and ask `Type 'yes' to allow once`.

## Chat commands
`/v` talk (records until Enter, transcribed by Gemini) · `/model NAME` · `/models` · `/speak` spoken replies (macOS `say`) · `/lang Tamil` language hint · `/help` · `/quit`

**Stop a running task:** press Ctrl-C, or move the mouse into the top-left corner of the screen.

## Notes
- This edition uses screen coordinates only: no accessibility element list, so the Swift app is more precise.
- Kestrel runs inside your terminal, which is visible in screenshots. It is told never to type into it; the safety gate also asks before any Return in a terminal.
- Settings are kept in `~/.kestrel/settings.json`. The key is never written there.
