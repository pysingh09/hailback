# Voice control, stage 1: voice test and open-chat record

> **For agentic workers:** use superpowers:executing-plans. Steps use checkboxes.

**Goal:** Learn whether the wake name and live speech are good enough, and start recording which chat is open.
**Architecture:** A throwaway kit outside the repo records the owner once, then scores every engine on the same clips.
The Mac app gets one opt-in log of the open chat.
**Tech Stack:** sherpa-onnx (Python), Apple SpeechAnalyzer (Swift), the existing Whisper service, SwiftUI.
**Spec:** `docs/superpowers/specs/2026-12-24-voice-control-design.md`

## Global Constraints
- Wake name "Hey Claude". Pass: 95% of 50 tries; at most 1 false wake in 8 h; under 5% CPU and 150 MB.
- 30 real commands compared between Apple and Whisper.
- The open-chat record holds chat id and time only, stays on this Mac, and is off unless turned on.
- The test kit is throwaway: never copied into the app. Clips are deleted when the test is over, after asking.
- No commits, pushes or restarts of the everyday app without the owner's yes.

## Review Focus
- Switching to another app: the record says Hailback is not in front, so an old chat isn't counted as open.
- A chat getting its real id after starting: recorded as a change.
- The log can't be written: the app carries on.
- A phrase that sounds like the wake name ("hey cloud", "Claude, ..."): counted as a false wake.
- Microphone access refused: the test says so instead of scoring silence as misses.

### Task 1: Voice test kit (scratch, throwaway)
**Files:** `~/.cache/hailback-voice-test/` (`wake.py`, `Transcribe.swift`, `test.sh`)
- [ ] Wake detector over a WAV file or the live microphone, threshold adjustable.
- [ ] Check with computer voices: "hey claude" clips fire, lookalike phrases mostly don't.
- [ ] Apple transcriber over WAV files at real-time pace, with chat names as hints; prints text and delay after speech.
- [ ] Guided script: 50 wake tries, 30 commands, then a listen-all-day mode that logs wakes, CPU and memory.

### Task 2: Open-chat record (Mac app)
**Files:** create `macos/Sources/Hailback/OpenChatLog.swift`; modify `Store.swift` (`selected`), `HailbackApp.swift`
**Interfaces:** `OpenChatLog.note(sid: String?, front: Bool)`; preference `recordOpenChat` (Bool, default false); file
`~/.config/hailback/open-chat.jsonl`, mode 0600, lines `{"t": <seconds>, "sid": "<id>"|null, "front": true|false}`
- [ ] Write a line only when the chat or front state changes.
- [ ] Build a test copy with its own bundle id, switch chats, switch apps, read the file.
- [ ] Turned off: no file is written.
- [ ] Ask before installing over the everyday app.
