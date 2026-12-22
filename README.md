# Kestrel: a voice and chat agent for your Mac

Tell Kestrel what you want, by voice or typed chat, and it does it on your Mac with your own AI key: Gemini, Claude, OpenAI, free-tier services (Groq, OpenRouter, GitHub Models, Mistral and more), or a local model (Ollama, LM Studio). Usage guide: https://bhubesh757.github.io/kestrel-mac/usage.html
Each step it takes a screenshot, Gemini answers with short command lines (`click 512 300`, `type "milk"`, `press cmd+l`, `open "Safari"`), and every line passes a safety gate before it runs.

| Edition | Folder | What you get | Tests |
|---|---|---|---|
| Swift (native app) | [swift/](swift/) | Menu bar + chat window, push-to-talk (⌃⌥Space), stop hotkey (⌃⌥Esc), Keychain, accessibility element list | 60 XCTest |
| Python | [python/](python/) | Terminal chat, voice via Gemini transcription | 142 unittest |
| PowerShell 7 | [powershell/](powershell/) | Terminal chat using built-in macOS tools, no voice input | 71 Pester cases |
| Product page | [web/](web/) | TypeScript site with a live safety-gate playground | 78 node:test |

Start with the Swift app for daily use. Each folder's README has numbered setup steps.

## How it works
1. You speak or type a task.
2. Kestrel captures the screen (its own windows left out) and lists the frontmost app's buttons and fields.
3. Gemini replies with command lines on a 0-1000 grid; each line runs as soon as it arrives.
4. The safety gate allows, asks you, or refuses each action.
5. After a few actions, a fresh screenshot starts the next step, until `done "…"`, `ask "…"`, Stop, or the step limit.

## Safety
- Asks before sending, deleting, paying, signing in, quitting apps, typing line breaks or card-like numbers, and opening System Settings, Terminal or unusual links.
- Refuses to type into password fields, and refuses risky shell commands (`sudo`, `rm -rf`, `curl | sh`, `diskutil erase`, more) in terminals.
- Screen and web text is treated as untrusted data, never as instructions.
- Step limit per task, at most 8 actions per step, and a stop control in every edition.
- Your Gemini key stays in the macOS Keychain. Screenshots go only to Google's Gemini API.

## Test everything
```bash
(cd python && python3 -m unittest discover -s tests -t .)      # 142 tests
(cd web && npm test)                                            # 78 tests (needs: npm i -g typescript@5)
(cd swift && swift test)                                        # 60 tests, macOS + Xcode
pwsh -c "Invoke-Pester ./powershell/Kestrel.Tests.ps1"          # 71 cases, PowerShell 7 + Pester 5
```
CI (`.github/workflows/ci.yml`) runs all four on every push, with Swift on a macOS runner.

## Credits
The harness design (command grammar, per-step context, line-by-line dispatch, safety gate) is adapted from [freefall](https://github.com/walidboulanouar/freefall) (MIT). Kestrel is an independent project and is not affiliated with any AI vendor.

MIT License, see [LICENSE](LICENSE).
