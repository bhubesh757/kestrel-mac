# Kestrel for Mac (Swift, native app)

A menu-bar + chat-window app that does tasks on your Mac from your voice or typed chat, using Gemini, Claude, OpenAI or a local model. Design follows freefall (MIT): the model writes one command per line, each line runs as soon as it arrives, every action passes a safety gate, then a fresh screenshot starts the next step.

## Needs
- macOS 14 Sonoma or newer, Apple Silicon or Intel
- Xcode 15 or newer (from the App Store), opened once so it finishes installing
- An API key for Gemini (Google AI Studio), Claude (Anthropic) or OpenAI, or a local OpenAI-compatible server

## Model providers
Pick one under Settings › AI model. The model must accept images, because every step sends a screenshot.

| Provider | Default model | Setup |
|---|---|---|
| Google Gemini (free tier) | `gemini-3-flash-preview` | API key; `gemini-3.5-flash-lite` has the highest free limits |
| Anthropic Claude | `claude-sonnet-5-6` | API key |
| OpenAI | `gpt-5.1` | API key |
| Groq (free tier) | `meta-llama/llama-4-scout-17b-16e-instruct` | API key |
| OpenRouter (free tier) | `qwen/qwen2.5-vl-72b-instruct:free` | API key; free models end in `:free` |
| GitHub Models (free tier) | `openai/gpt-4.1-mini` | GitHub token with the Models permission |
| SambaNova (free tier) | `Llama-4-Maverick-17B-128E-Instruct` | API key |
| Mistral (free tier) | `mistral-small-latest` | API key |
| Cloudflare Workers AI (free tier) | `@cf/meta/llama-4-scout-17b-16e-instruct` | API token; put your account id in the base URL |
| NVIDIA (free tier) | `meta/llama-4-maverick-17b-128e-instruct` | API key (free starting credits) |
| Hugging Face (free tier) | `Qwen/Qwen2.5-VL-7B-Instruct` | Access token |
| Cohere (free tier) | `c4ai-aya-vision-32b` | Trial key |
| OpenAI-compatible | `qwen2.5vl:3b` | Base URL; key only if the server asks for one |

Each provider keeps its own key (in the Keychain), model and base URL. Settings has a "Get a key" link, a Suggested menu of models that accept images, and "Check key and list models". Free-tier limits and model names change often; if a model is not found, pick one from the list.

Base URLs for the last row: Ollama `http://localhost:11434/v1` (run `ollama pull qwen2.5vl:3b` first), LM Studio `http://localhost:1234/v1`. Plain `http` works for local addresses only.

### Where to get a key

| Provider | Key page |
|---|---|
| Google Gemini | https://aistudio.google.com/apikey |
| Groq | https://console.groq.com/keys |
| OpenRouter | https://openrouter.ai/settings/keys |
| GitHub Models | https://github.com/settings/personal-access-tokens (fine-grained token, Models: read) |
| SambaNova | https://cloud.sambanova.ai/apis |
| Mistral | https://console.mistral.ai/api-keys |
| Cloudflare Workers AI | https://dash.cloudflare.com/profile/api-tokens |
| NVIDIA | https://build.nvidia.com |
| Hugging Face | https://huggingface.co/settings/tokens |
| Cohere | https://dashboard.cohere.com/api-keys |
| Anthropic | https://console.anthropic.com/settings/keys |
| OpenAI | https://platform.openai.com/api-keys |

To save several keys: pick a provider under Settings › AI model, paste its key, then pick the next one. Each key stays in the Keychain.

### Auto-switch

When a model hits its limit (HTTP 429, "quota", "rate limit", `RESOURCE_EXHAUSTED`, or a 402/403 about credits), Kestrel moves to the next provider that has a saved key and carries on with the same task. The order is set under Settings › Auto-switch models (up/down buttons; a green check marks providers with a key, "Add key" opens the key page). The chosen provider is always tried first; for Gemini, `gemini-3.5-flash-lite` is tried next because it has its own free quota. A switch happens only before a reply starts, and it sticks for the rest of the task. A note in the chat says which model took over. The local server (Ollama, LM Studio) joins the list only if you turn it on.

### Model by task

With Settings › Model by task on (default), Kestrel guesses the kind of request: questions and chat go to Groq `openai/gpt-oss-120b` (or `gemini-3.5-flash-lite` without a Groq key), single actions such as "open Safari" to `gemini-3.5-flash-lite`, and multi-step tasks to the main model. Each choice is used only when its provider has a saved key; the rest of the auto-switch list stays behind it.

Text-only models (`openai/gpt-oss-120b`, `openai/gpt-oss-20b`, DeepSeek R1, Llama 3.3, Kimi K2) are sent no screenshots; Kestrel works from the window's element list with them.

## What's new in 2.0
- Hands-free voice with auto on and off, and an optional wake word.
- Skydive-style guidance: points, boxes and arrows drawn over the screen, Guide and Act modes.
- Double Esc stops a task; moving the mouse or typing takes over from Kestrel.
- Custom instructions and a memory you control; all installed apps can be opened by name.
- Open Kestrel at login (Settings › General) and a DMG release. See `CHANGELOG.md` and `PRIVACY.md` in the repo root.

| Hotkey | What it does |
|---|---|
| ⌃Space | Turn hands-free voice on or off |
| ⌃⌥Space | Hold to talk, release to send |
| ⌘D | Switch the chat window between voice and typing |
| Esc | Clear the drawings on screen |
| Esc Esc | Stop the running task |
| ⌃⌥Esc | Stop the running task |

To build a DMG: `./scripts/make_dmg.sh` (writes `build/Kestrel.dmg`; set `NOTARY_PROFILE` to notarize).

## Build and run (about 3 minutes)

1. Unzip and open Terminal in this folder:
   ```bash
   cd ~/Downloads/mac-agent/swift
   ```
2. Run the core tests (command grammar, safety gate, context builder, Gemini parsing, harness loop):
   ```bash
   swift test
   ```
   Expect: 0 failures.
3. Build the app bundle:
   ```bash
   ./scripts/build_app.sh
   ```
   Expect the last line: `==> done: .../swift/build/Kestrel.app`.
4. Open it:
   ```bash
   open build/Kestrel.app
   ```
   A chat window opens and a bird icon appears in the menu bar. The **Set up Kestrel** sheet shows.
5. In the sheet, paste your Gemini key, press **Save**, then **Check key and list models** (expect "The key works. N models available"). Pick a model if you want a different one than `gemini-3-flash-preview`.
6. Press **Allow** next to each permission. macOS opens System Settings › Privacy & Security; turn Kestrel on for **Accessibility** and **Screen Recording** (Microphone and Speech Recognition are for voice).
7. Quit Kestrel (⌘Q) and open it again (`open build/Kestrel.app`). Screen Recording only takes effect after a restart. All four rows should show green ticks.
8. Try it: type "Open Notes and make a note called Groceries with milk and eggs" and press ⌘Return. The window steps aside, a small panel with a **Stop** button shows bottom-right, and Kestrel works. Hold **⌃⌥Space**, speak, and release to give a task by voice.

## To edit in Xcode
`open Package.swift` opens the project in Xcode. Edit there, but build the runnable app with `./scripts/build_app.sh`: running the bare binary from Xcode has no Info.plist, so voice stays off.

## Safety
- Always asks (an alert with **Don't allow** as the default) before: buttons named Send, Delete, Pay, Buy, Submit, Post, Sign in, Install and similar; ⌘Q, ⌘W, ⌘Delete, ⌘Return; Return in chat apps; typed text with a line break; anything that looks like a card number; opening System Settings, Terminal, Keychain Access or Disk Utility; unusual link schemes.
- Never types into password fields, and refuses risky shell commands (`sudo`, `rm -rf`, `curl | sh`, `diskutil erase` and more) in terminals.
- Step limit per task (default 25, in Settings), at most 8 actions per step.
- Stop anytime: **⌃⌥Esc**, the panel's **Stop** button, or the menu bar.
- Screen and accessibility text is treated as untrusted data in the prompt.
- Your key is kept only in the login Keychain and redacted from error messages.

## Layout
- `Sources/KestrelCore` — platform-neutral logic: `Commands.swift` (grammar), `SafetyGate.swift`, `Prompt.swift` (system prompt, per-step context, line splitter), `Gemini.swift` and `Providers.swift` (REST payloads, SSE parsing), `Agent.swift` (harness loop).
- `Sources/Kestrel` — the app: SwiftUI views, `MacDesktop.swift` (ScreenCaptureKit + Accessibility), `Input.swift` (CGEvent mouse/keys, app opener), `Voice.swift` (Speech framework, hotkeys), `Permissions.swift`, `Keychain.swift`, `GeminiClient.swift`, `AnthropicClient.swift`, `OpenAIClient.swift`, `PlannerFactory.swift`.

## Known limits
- Main display only. Kestrel's own windows are left out of screenshots.
- With ad-hoc signing (no Apple Development certificate), macOS may ask for Accessibility again after each rebuild: remove the old Kestrel entry and add it again.
- If ⌃⌥Space is already used by another app, use the mic button in the chat window.
