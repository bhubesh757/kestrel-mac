# Changelog

## 2.2.0

- Free-tier providers built in: Groq, OpenRouter, GitHub Models, SambaNova, Mistral, Cloudflare Workers AI, NVIDIA, Hugging Face and Cohere. Pick one, paste its key, done.
- Settings links to each provider's key page, suggests models that accept images, and can check any OpenAI-style key and list its models.
- The local default model is now `qwen2.5vl:3b`, which fits Macs with 8 GB of memory.
- Chat history: a sidebar of saved chats grouped by date. New chat (⌘N), rename, delete, delete all.
- Live steps: each task shows as a card with one row per step, the screenshot Kestrel saw (click to enlarge) and what it did.
- The floating panel can expand to show the steps live, with Pause/Resume and Stop. Task menu: Pause ⇧⌘P, Stop ⌘.
- Kestrel no longer stops when you use the mouse or keyboard: it keeps working. To have it pause instead, turn on Settings › Agent › "Pause when I use the mouse or keyboard". After Resume, Kestrel looks at the screen again before acting.
- Listening bar: a small pill at the top of the screen shows when Kestrel is listening, with a level meter and the live transcript (Settings › Voice to turn off).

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
