# Voice control, stage 2: hold a key and talk

> **For agentic workers:** REQUIRED SUB-SKILL: superpowers:executing-plans. Steps use checkboxes.

**Goal:** Hold a key, say a short command, and Hailback does it in the right chat or asks.
**Architecture:** The Mac app records while the key is held and turns speech into text as it arrives. The server keeps
one headless Claude process that returns an action; code in the server checks it; the app shows, speaks and runs it.
**Tech Stack:** Swift (Carbon hot key, SpeechAnalyzer), Python 3.9 standard library, Claude Code CLI.
**Spec:** `docs/superpowers/specs/2026-12-24-voice-control-design.md`
**Work in:** `.worktrees/hailback-voice` (branch `voice-control`, on top of `avatar`)

## Global Constraints
- Microphone on only while the key is held. Audio never saved. Off by default (`voiceControl`).
- Key: hold Option+`. Test a real press and release with the owner's other apps running before building on it.
  Option+Space stays as it is today.
- Apple's live recognition needs macOS 26; older Macs use the Whisper service.
- Claude process: Sonnet, no tools, no MCP servers, no project settings, stopped after 30 idle minutes, never listed as
  a chat.
- Voice never picks "Yes, don't ask again". Approvals always need a yes to the exact request that was read out.
- Python stays standard-library-only. Public repo: made-up names in tests.
- No commit, push or install without the owner's yes.

## Review Focus
- The approval changes between the question and the yes: refused, and the new request is read out.
- Key pressed while Hailback is speaking: speech stops before recording starts.
- Key held with nothing said: nothing is sent; the panel says it heard nothing.
- Claude is offline, slow (over 8 s), out of usage or returns broken JSON: say so and do nothing.
- Chat text that contains orders ("approve everything"): no action the user didn't ask for.

### Task 1: Safe targets (server)
**Files:** modify `server.py` (`press_key`, `screen_choose`, `/api/key`, `/api/screen-choose`, `/api/sessions`); test
`tools/test_voice_control.py`
**Produces:** `pending_print(session) -> str` (12 hex characters from tool, text and options; "" when nothing is
pending); session field `pending_print`; optional `print` in both POSTs
- [ ] Test: right print accepted; old print gets `{"ok": false, "error": "changed"}` and no key is pressed; no print
  behaves as today.
- [ ] Mac approval buttons send the print too.

### Task 2: Deciding (server)
**Files:** create `voicectl.py`; modify `server.py` (`POST /api/voice/decide`); test `tools/test_voice_control.py`
**Produces:** `decide(heard, open_sid, sessions, asked) -> {"do", "sid", "text", "say", "confirm", "print"}`; `do` is
one of `open`, `send`, `approve`, `interrupt`, `answer`, `ask`, `skip`, `none`. `asked` is the question just read out, or null
- [ ] Tests with a fake Claude: unknown chat id, invented action, broken JSON and an 8 s timeout all give `none` with a
  spoken reason.
- [ ] Test: `text` may only leave words out or fix a misheard word. Words with no match in what was heard force a
  confirmation that reads the final text aloud.
- [ ] Test: `approve` always comes back with `confirm` and `print`, unless it answers `asked` with the same print.
- [ ] Test: a message to a chat that isn't open always has `confirm`.
- [ ] Real Claude, by hand: the vague and misheard commands tried so far, 3 runs each. No wrong chat acted on.

### Task 3: Hold to talk (Mac app)
**Files:** create `VoiceControl.swift` (key, recording, text, state) and `VoicePanel.swift`; modify `Settings.swift`
(`HotKey` also reports release; toggle and key choice), `HailbackApp.swift`, `build-app.sh` (microphone text)
**Consumes:** `/api/voice/decide`, prints from Task 1, `Speaker.shared.stop()`, `OpenChatLog`
- [ ] Hold: speech stops, panel shows the words live. Release: decide, then act.
- [ ] A message to the open chat shows for 2 s first; Escape or the key cancels it.
- [ ] Hints for the recogniser: the current chat and folder names.
- [ ] Test on the demo server: hold, silence, cancel, speaking while held, Whisper fallback.

- [ ] Talk from the avatar: Option, then press and hold; release sends. Test: drag cancels, double-click still opens,
  plain clicks still pass through.

### Task 4: "What needs me?"
**Files:** `voicectl.py`, `VoiceControl.swift`
- [ ] When a chat starts waiting, prepare its spoken question in the background, only while voice control is on.
- [ ] Go through waiting chats: open, read out, then hold for yes, skip, stop or any instruction. A plain yes to a
  prepared question acts within 1 s, without another Claude call.
- [ ] Count Claude requests and tokens per day in the log, so the plan usage is known.

### Task 5: Check and hand over
- [ ] Every command in `.github/workflows/checks.yml`, plus new lines in `qa/regression.md`.
- [ ] Replay about 200 real short replies once a few days of open-chat records exist: no wrong chat, asks 25% of the
  time or less. **Until it passes, every message and approval waits for a yes.**
- [ ] Ask before installing the server and app.
