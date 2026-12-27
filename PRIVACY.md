# Kestrel privacy

Kestrel is a Mac app that acts on your screen for you. This page says what leaves your Mac and what stays on it.

## What is sent to your model provider
You pick the provider: Google Gemini (the default), Anthropic Claude, OpenAI, a built-in free-tier service (Groq, OpenRouter, GitHub Models, SambaNova, Mistral, Cloudflare, NVIDIA, Hugging Face, Cohere), or an OpenAI-compatible server at an address you set.
- For each step of a task: a screenshot of your main display (Kestrel's own windows are left out), the frontmost app's name, and the text of its accessibility elements (button and field labels, with values where macOS provides them).
- The text of your task and the recent chat messages Kestrel uses for context.
- Your custom instructions and memory entries, if you have set any.
- The list of installed app names, so Kestrel can open them by name.
- Requests go directly from your Mac to that provider, using your own API key. The provider handles them under its own terms. With a local server such as Ollama or LM Studio, they stay on your Mac.

## What stays on your Mac
- Your API keys are stored in the macOS login Keychain. They are never written to files, logs or preferences.
- Chat history, memory, settings and the app list stay on your Mac. Saved chats include small copies of the screenshots from each step; they live in ~/Library/Application Support/<app id>/Chats, and you can delete one chat (right-click it in the sidebar) or all of them (the … menu under the sidebar).
- Kestrel has no server of its own. Nothing you do is stored or collected by Kestrel's authors.

## Speech
- Voice input uses Apple's Speech framework. Where the language supports on-device recognition and it is enabled by macOS, speech is recognized on your Mac; otherwise Apple may process the audio.
- Kestrel listens only while hands-free mode is on or while you hold the talk hotkey. The microphone indicator in the menu bar shows when it is active.
- Spoken replies use the system voice on your Mac.

## Permissions
- Screen Recording lets Kestrel take the screenshots it sends to the model.
- Accessibility lets Kestrel read element names and click or type for you.
- Microphone and Speech Recognition are used only for voice input.
- Automation (Apple Events) lets Kestrel control other apps when you ask it to.
You can turn any of these off in System Settings › Privacy & Security.

## Your control
- Kestrel asks before sending, deleting, paying, signing in and similar steps.
- Stop a task at any time with ⌃⌥Esc or double Esc.
- Delete the stored key by clearing it in Settings. Clearing memory and instructions also happens in Settings.
