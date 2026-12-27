# Changelog

## 2.3.2

- NVIDIA: the Llama 4 models were retired on 2026-07-27, so every NVIDIA request failed and fell back to another provider. The default is now Nemotron 3.5 Lightning (answers in 2-6 s on the free tier); Nemotron Nano Omni, Nemotron Super VL and Thinking Machines' Inkling 2 Mini/Small are in the list. A saved retired model is moved over on launch.
- NVIDIA requests go without screenshots: its free tier currently refuses every image with 503.
- A 503 or 410 from a provider now switches to the next one instead of failing the task.
- Replies stream into the chat word by word instead of appearing when the whole line has arrived.
- Reasoning models (Inkling, gpt-oss) are asked for low reasoning effort, so the first words come sooner.
- Tasks no longer end before they're done: a done written in the same reply as actions now ends the step instead of the task, and the model confirms on the next screen. In Kestrel's planner eval (evals/planner_eval.py) false "done" was the most common failure.
- The prompt asks for done only after the screen shows every part finished, and for press #N (not click #N) on listed elements. Planner eval: Groq gpt-oss-120b 93.9% → 95.6%, Gemini 3.5 Flash-Lite 77% → 82.5%.
- Groq's Llama 4 models are gone: the Groq default is now openai/gpt-oss-120b (qwen/qwen3.8-27b listed). A saved gemini-2.5-flash (refused for new users) moves to the Gemini default; OpenRouter's free list now has Gemma 4 and Nemotron VL.
- Voice: when on-device recognition hears speech but returns no words (macOS can report it ready while its model isn't), Kestrel replays the audio to Apple's server recognizer and uses it from then on, for push-to-talk and hands-free.

## 2.3.1

- Voice conversations: after you speak a command (mic button, floating bar or ⌃⌥Space), Kestrel keeps listening for the next one. No click and no wake word needed. When a task finishes it speaks the result, plays a soft tick and waits. Say “close”, “goodbye”, “that's all” or “stop listening” to end it. Commands like “close Chrome” still run as tasks.
- Saying “close” also switches persistent hands-free off.
- While Kestrel waits for your answer, only "close", "goodbye" or "stop listening" end the conversation, so an answer like "I'm done" is sent. "Close it", "exit" and "end" are treated as tasks.
- With a wake word on, "close" only counts after the wake word.
- Push-to-talk no longer loses your words: it waits for the recognizer's final text (up to 2.5 s) instead of cutting off after 0.6 s, reuses the recognizer between presses, and says why when nothing was heard. Pressing it while Kestrel speaks stops the speech first, so Kestrel never records itself.
- Hands-free waits longer (2.5 s) for slow final results, and the "ready" tick plays before the mic reopens.
- Kestrel's on-screen cursor is about a third smaller, with a softer glow.
- The floating bar and the top listening bar show "Listening… say “close” to stop" during a conversation, with a × to end it.
- New setting Voice › Conversation › “Keep listening after a spoken command” (on by default). A conversation is never saved, so Kestrel never starts listening by itself after a relaunch.

## 2.3.0

- Usage & limits: a new Settings › Usage tab shows, per provider, requests, estimated tokens in and out, limit hits, errors and median latency for today or the last 7 days, with a bar chart of requests per provider per day. A short summary sits at the top of Settings › AI Models. Records stay on your Mac for 30 days (usage.json); "Reset usage" clears them.
- "Test all keys" checks every saved key at once (Claude excepted) and shows ✓ or why it failed ("key rejected", "can't connect"); missing keys link to the provider's key page.
- After a provider hits a rate limit it cools down for a minute, and auto-switch starts the next task from the next model in line instead of hitting the limit again.
- Routines: save a task and run it again with one click from the top of the sidebar or the menu bar. Each routine has a name, icon, task text (several lines run as one task) and Act or Guide mode. Right-click to edit, duplicate or delete; "Save from current chat's last task" fills in what you just asked.
- Routines can run on a schedule: daily, weekdays, weekly or every N minutes (15 or more). Kestrel runs them when it's open and free, waits if a task is running, skips runs missed while the Mac was asleep, and shows a notification "Kestrel ran …".
- Three example routines to start with (schedules off): Morning brief, Focus mode and Play Tamil hits.
- No more screen-recording indicator right after you send a task: Kestrel now reads the screen through Accessibility (up to 120 elements with values, the page URL, selected text and the other visible windows) and captures a screenshot only when it writes `look`, when a page has too few readable elements right after an action, or after two failed actions. Questions never capture. New setting Agent › Screenshots: Never (accessibility only), Only when needed (default) or Every step. Screen Recording permission is now optional.
- Floating bar: a small dark pill above the Dock ("Control computer"). Type a task and press Return, or tap the mic to talk and see the words as you speak. ⌥Space focuses it from any app; Esc or a click elsewhere puts it away, × hides it until the next ⌥Space. While you type, up to 4 recent tasks and routines appear above it (↑/↓, Return). ⌘G switches Act/Guide. It stays out of the way while a task runs. Settings › General › Shortcuts: "Show the floating bar at all times" (on by default).
- Text actions: select text in any app and press ⌃⌥T for Summarize, Explain, Translate to English, Translate to Tamil, Fix grammar, Make shorter or Reply draft. One quick text-only model call (no screenshot), streamed into a small panel next to the mouse, with Copy, Replace (pastes over the selection and restores your clipboard) and Ask follow-up (puts it in the chat box). Password fields are never read.
- Both shortcuts can be turned off in Settings › General › Shortcuts; turning ⌥Space off gives the key back to other apps.

## 2.2.1

- Gemini: when Google retires a model and names its successor (for example `gemini-2.5-flash-lite` → `gemini-3.5-flash-lite`), Kestrel uses the successor automatically. Defaults now use `gemini-3.5-flash-lite`.
- Auto-switch also moves on when a model is retired or a key is rejected (HTTP 401/403/404), not only on limits, and the note says why ("key rejected", "model unavailable").
- No more "The model connection dropped; trying once more" on errors a retry can't fix (bad key, retired model, bad request); only dropped connections and server errors are retried.

## 2.2.0

- Free-tier providers built in: Groq, OpenRouter, GitHub Models, SambaNova, Mistral, Cloudflare Workers AI, NVIDIA, Hugging Face and Cohere. Pick one, paste its key, done.
- Settings links to each provider's key page, suggests models that accept images, and can check any OpenAI-style key and list its models.
- The local default model is now `qwen2.5vl:3b`, which fits Macs with 8 GB of memory.
- Chat history: a sidebar of saved chats grouped by date. New chat (⌘N), rename, delete, delete all.
- Live steps: each task shows as a card with one row per step, the screenshot Kestrel saw (click to enlarge) and what it did.
- The floating panel can expand to show the steps live, with Pause/Resume and Stop. Task menu: Pause ⇧⌘P, Stop ⌘.
- Kestrel no longer stops when you use the mouse or keyboard: it keeps working. To have it pause instead, turn on Settings › Agent › "Pause when I use the mouse or keyboard". After Resume, Kestrel looks at the screen again before acting.
- Listening bar: a small pill at the top of the screen shows when Kestrel is listening, with a level meter and the live transcript (Settings › Voice to turn off).
- Looks only when needed: each step reads the window through Accessibility (app, window title, focused field, element list) and takes a screenshot only on the first step, after opening an app, an app switch or a failed action, when the element list is sparse, or when the model asks with the new `look` command. Most steps capture nothing, so the screen-recording indicator no longer flickers on while Kestrel thinks.
- A quota or rate-limit error (HTTP 429) is no longer retried; Kestrel says the provider's limit was reached instead of "trying once more".
- Auto-switch: when a model's free limit runs out (429, quota, credits), Kestrel moves to the next provider with a saved key and keeps going, with a note in the chat. Order and on/off under Settings › Auto-switch models, with "Add key" links for every provider. Gemini tries `gemini-3.5-flash-lite` (its own free quota) first.
- Model by task: questions go to a fast model (Groq `openai/gpt-oss-120b`), single actions to `gemini-3.5-flash-lite`, multi-step tasks to the main model. Settings › Model by task.
- Groq: `openai/gpt-oss-120b` and `openai/gpt-oss-20b` added. Text-only models get no screenshots and work from the element list.
- New Mac look: orange-to-pink theme with glass cards. Chat bubbles with a Kestrel avatar and copy-on-hover, a welcome screen with clickable suggestion cards, a typing indicator while Kestrel works, and run cards with a step timeline and hover-zoom screenshots. Floating composer with a pulsing mic. Toolbar with a Guide/Act switch and a model menu. Sidebar search. Settings in tabs (General, AI Models, Voice, Agent, Privacy). The menu bar icon opens a popover with a quick task field and Talk, Hands-free, Pause and Stop. The listening bar is a Dynamic Island–style black capsule with a live waveform, and the floating panel is a glass card with a progress shimmer and clearer Pause and Stop buttons.

## 2.1.0

- More model providers: Claude, OpenAI, and any OpenAI-compatible server (Ollama, LM Studio, OpenRouter), besides Gemini. Each keeps its own key and model.
- Natural voices: spoken replies use the best installed Premium or Enhanced voice.
- Voice picker, speaking rate and Preview in Settings.

## 2.0.0

- Hands-free voice: Kestrel listens continuously, starts when you speak and sends when you pause. Turn it on or off with ⌃Space.
- Optional wake word: say "Kestrel" before a task.
- Hold ⌃⌥Space to talk as before; ⌘D switches the chat window between voice and typing.
- Skydive-style screen guidance: Kestrel draws points, boxes and arrows over the screen, with a cursor that glides to each target.
- Guide and Act modes: Guide only shows and explains; Act also clicks and types (still asking before risky steps).
- Esc clears the drawings; double Esc stops the task.
- User takeover: when you move the mouse or type, Kestrel pauses and says so.
- Action speed: Deliberate, Balanced or Fast.
- Custom instructions and a memory you can edit or reset in Settings.
- All-apps access: Kestrel indexes apps in /Applications, /System/Applications, ~/Applications and Setapp, so `open "Name"` finds any of them.
- Open Kestrel at login (Settings › General).
- Release builds are packaged as a DMG (Kestrel.dmg), notarized when a notary profile is configured.
- Fixes and hardening: Info.plist 2.0.0, single instance only, clearer permission text.

## 1.0.0

- First release: chat window, menu bar, push-to-talk, Gemini planner, safety gate, Keychain key storage.
