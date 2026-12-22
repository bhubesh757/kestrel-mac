# Kestrel → Skydive-class release: work plan

Goal: production-ready native macOS agent that works by voice (hands-free, auto on/off), shows and acts on screen like OpenAI Skydive, and reaches every installed app.
Constraint: no local Swift toolchain (Xcode CLT missing), so Swift is verified on GitHub Actions (macos-15) on branch `skydive`.

Legend: [ ] open · [~] in progress · [x] done · owner = agent (model)

## A. Voice: hands-free, auto on/off — owner: voice-agent (Sonnet)
- [x] A1 `KestrelCore/VoiceActivity.swift`: pure, testable endpointing state machine (RMS level in → speechStarted / utteranceEnded events; noise floor, min speech, silence hang-over ~1.2s, max utterance 30s)
- [x] A2 Hands-free listener in `Voice.swift`: always-on mic tap → VAD; starts recognition on speech, auto-sends on silence, re-arms after
- [x] A3 Mute while Kestrel speaks (no echo loop); resume after TTS finishes
- [x] A4 Voice barge-in while a task runs: "stop"/"cancel"/"wait" stops the agent; other speech queued as follow-up
- [x] A5 Optional wake word ("Kestrel …") mode
- [x] A6 Toggle: ⌃Space global hotkey, menu bar item, chat-window button; keep ⌃⌥Space push-to-talk; ⌘D switches voice/typing in chat window
- [x] A7 Start/end earcons (system sounds), live level meter + transcript in HUD
- [x] A8 XCTests for VoiceActivity + command-word detection

## B. Skydive interaction layer — owner: interaction-agent (Sonnet)
- [ ] B1 Guidance commands in grammar: `point x y "label"`, `box x1 y1 x2 y2 "label"`, `arrow x1 y1 x2 y2 "label"`, `clear` (+ parser/serializer tests)
- [ ] B2 `Overlay.swift`: click-through, all-Spaces transparent window: Kestrel cursor (animated glide to target before each click), boxes/arrows/labels; never draws over secure text fields
- [ ] B3 Modes: Guide (only draw + say; gate denies every mutating action) vs Act; setting + per-task switch
- [ ] B4 Esc once clears drawings; Esc twice within 1s stops the agent (global + local monitor)
- [ ] B5 User takeover: physical mouse/keyboard input (not Kestrel's tagged synthetic events) pauses the agent and reports "You took over"
- [ ] B6 Action speed: Deliberate / Balanced / Fast (cursor glide + settle delays)
- [ ] B7 Custom instructions + persistent memory (`remember "…"` command, editable/resettable list in Settings), both injected into the system prompt as user-owned data
- [ ] B8 XCTests for grammar, gate in Guide mode, prompt contents

## C. Platform, all-apps access, packaging — owner: platform-agent (Haiku)
- [x] C1 `AppCatalog.swift`: index /Applications, /System/Applications(+Utilities), ~/Applications, Setapp; fuzzy match names; feed list of installed apps to the prompt via `AgentConfig.installedApps`
- [x] C2 Launch at login (SMAppService.mainApp) toggle in Settings
- [x] C3 Info.plist: version 2.0.0, Automation usage string, LSMultipleInstancesProhibited; icon placeholder-free
- [x] C4 `scripts/make_dmg.sh` (hdiutil) + release workflow on tag `v*` uploading Kestrel.dmg; optional notarization when secrets exist
- [x] C5 README/CHANGELOG/PRIVACY docs for 2.0

## D. Integration & verification — owner: lead (Opus)
- [ ] D1 Review agent diffs, resolve AppState/Views overlap
- [ ] D2 Push branch, get CI green (swift build + swift test + app bundle)
- [ ] D3 Final review pass, update this file, open PR
