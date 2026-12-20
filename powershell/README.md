# Kestrel for PowerShell (macOS)

A terminal chat agent that does tasks on your Mac with your Gemini API key. Same design as the Swift app and the Python version: the model writes one command per line on a 0-1000 grid over a screenshot, every action passes a safety gate first, then a fresh screenshot starts the next step.

PowerShell has no screen, mouse or speech APIs on macOS, so this version calls built-in macOS tools: `screencapture` and `sips` (screenshots), `osascript` with the JXA helper `Kestrel/mac-input.js` (mouse, keys, typing, accessibility lookups), `open` (apps and links), `say` (spoken replies) and `security` (Keychain).

## Requirements

- macOS 14 Sonoma or newer
- PowerShell 7.2 or newer (7.4+ recommended):
  ```bash
  brew install --cask powershell
  ```
- A Gemini API key from Google AI Studio
- In **System Settings › Privacy & Security**, turn on your terminal app (Terminal, iTerm, …) under **Accessibility** and **Screen Recording**. The first typed text also asks to let it control **System Events**: allow it.

## Run it

1. Open Terminal in this folder:
   ```bash
   cd ~/Downloads/mac-agent/powershell
   ```
2. Start PowerShell:
   ```bash
   pwsh
   ```
   Expect a `PS /Users/you/Downloads/mac-agent/powershell>` prompt.
3. Load the module:
   ```powershell
   Import-Module ./Kestrel/Kestrel.psm1
   ```
   Expect no output.
4. Start the chat:
   ```powershell
   Start-Kestrel
   ```
   Expect:
   ```
   Kestrel (PowerShell) · type a task or question · /key /model NAME /speak /quit · Ctrl-C stops a task
   No Gemini key yet. Type /key to save one in your Keychain (or set $env:GEMINI_API_KEY).
   ```
   If you also see `Allow Accessibility for your terminal app…`, do the Requirements step above, quit the terminal app and open it again.
5. Save your key (once): type `/key` at the `You:` prompt. macOS `security` asks `password data for new item:` and again to retype it; paste the key both times (it isn't shown). It is stored in your login Keychain under `app.kestrel.mac.gemini`, the same item the Swift and Python versions use.
6. Give it a task, for example:
   ```
   You: Open TextEdit and type a shopping list with milk and eggs
   ```
   Expect progress lines, then a result, like:
   ```
     … Looking at the screen · step 1 of 25
     … Thinking · step 1
     · open "TextEdit"
     … Looking at the screen · step 2 of 25
     · press cmd+n
     · type "Shopping list"
   ...
   Kestrel: Typed the shopping list in a new TextEdit document.
   ```
   When a step is risky (a Send button, ⌘Q, text with a line break, a card number, System Settings…) it stops and asks `Allow this step?`; type `yes` to allow it once, anything else stops the task.
7. A plain question gets a plain answer without touching the Mac:
   ```
   You: What's the difference between RAM and storage?
   Kestrel: RAM is short-term working memory…
   ```
8. Other commands at the `You:` prompt: `/model gemini-2.5-pro` to switch model, `/speak` to read replies aloud with `say`, `/quit` to leave.

Optional: `Start-Kestrel -MaxSteps 40 -Speak -Model gemini-3-flash-preview`.

## Run the tests

The tests need no Mac: every macOS call is replaced by a fake, so they also run on Linux.

```powershell
Install-Module Pester -Scope CurrentUser
Invoke-Pester ./Kestrel.Tests.ps1
```

Expect `Tests Passed: 71, Failed: 0` (the count includes each test case of the table-driven tests).

## Limits

- No voice input: use the Swift app (hold ⌃⌥Space) or the Python version for that. `/speak` only reads replies aloud.
- No accessibility element list, so no `press #N` / `type #N` element commands: the model clicks by coordinates, which can miss more often than the Swift app's element commands.
- Main display only.
- Ctrl-C stops a running task at once and also leaves the chat (it ends the whole `Start-Kestrel` command). Run `Start-Kestrel` again to go on; the earlier conversation is not kept.
- Kestrel runs inside your terminal, so it opens the app it needs first and never types into its own terminal window.

## Safety

- Always asks before: buttons named Send, Delete, Pay, Buy, Submit, Post, Sign in, Install and similar; ⌘Q, ⌘W, ⌘Delete, ⌘Return; Return in chat apps; text with a line break; anything that looks like a card number; opening System Settings, Terminal, Keychain Access or Disk Utility; unusual link schemes.
- Never types into a password field, and never types risky shell commands (`sudo`, `rm -rf`, `curl … | sh` and others) into a terminal.
- Text on screen is treated as untrusted data, never as instructions.
- Your key stays in the Keychain (or `$env:GEMINI_API_KEY`) and is removed from any error text before it is shown.
