# Voice control: hold a key, speak, Claude does the rest

Status: draft 3. Draft 2 was approved on 2026-12-24. After the voice test the owner chose to hold a key for now.
Size: a project (Mac app, server).

## Decided after the voice test (this replaces anything below that disagrees)
- **Hold a key to talk.** The microphone is on only while the key is held. No wake name, no always-on listener, no open
  answer window: yes, skip and stop are also said while holding the key.
- **Pressing the key silences Hailback at once**, so its own voice is never recorded as the user's words.
- **Speech-to-text is Apple's live recognition**, with Whisper as the fallback.
- **The wake name is parked.** To bring it back: a detector trained for it, or a more distinctive name, reaching 95%.

- **Talking from the avatar (requested 2026-12-24, relayed from another session):** when the avatar is on, clicking it
  should also start talking, as well as the key. Same rules: the microphone is on only while held, and speech stops first.
  - *Conflict:* plain clicks pass through the avatar and it moves away from the pointer, which fixed an earlier report
    (`qa/regression.md`). A plain click to talk would bring that back.
  - *Chosen (owner's answer, relayed from another session):* hold Option, then press and hold the avatar; release sends.
    Option+double-click still opens the chat. Option+drag cancels the recording and moves the avatar.
- **Talk key (owner's answer, relayed):** hold Option+` (backtick), release sends. Option+Space stays as it is today,
  because another app on the owner's Mac also uses it. The key can be changed in Settings, and Hailback says so if it
  can't get it. First check: a real press and release with the owner's other apps running. If it clashes, ask.

Results in the owner's voice: "Hey Claude" heard 38 of 48 (Apple) and 29 of 48 (sherpa-onnx). Accepting near-misses
gave 45 of 48 but woke on 9 of 30 lookalikes. 30 commands: Apple 14% of words wrong, 0.05 s typical wait; Whisper 12%,
1.26 s. Claude handled 7 of 7 misheard commands sensibly.

## Why
Run every chat hands-free with short, vague commands. The owner won't give detailed instructions each time, so the
controller must work out which chat and what action from context, and ask when it can't.

## What the owner's use shows (2,775 prompts, 113 chats, 20 days)
- Half the prompts are 8 words or fewer. "Yes pls", "go ahead", "status" and "continue" are among the commonest.
- 345 were a short yes. In 97% of those, two or more chats were waiting (median 5). The target was the most recently
  finished chat only 39% of the time. So a bare "yes" can't be guessed from timing.
- 46% of prompts go to a different chat from the one before.
- Up to 70% of those yeses followed a message with a word like send, delete or deploy (rough match, an upper bound).
- "Hailback" was dictated wrong 7 times out of 27.
- Not known: which chat was open at each prompt. Hailback doesn't record it.

## Goals
- **Main use: "what needs me?"** Hailback goes through the waiting chats one by one, and the user answers each.
- Claude works out which chat and what is meant. No phrase lists written by us.
- A yes to a question Hailback just asked: acted on within 1 s. Other commands: median 4 s or less from end of speech.
- Listening is on-device. Claude runs through the user's own Claude Code login.
- The wake name is typed in Settings.

## Non-goals (first version)
Clicking in other apps, iPhone and Windows, Hindi, recognising who is speaking, ending or creating chats by voice.

## It has failed if
It approves or sends something the user didn't mean, wakes by accident often, or is slower than clicking.

## Approaches
1. **Claude decides, built around going through waiting chats (picked).** Handles any phrasing, and a yes always has a
   clear target.
2. **Claude decides each command on its own (draft 1).** A bare yes would need a question nearly every time.
3. **Built-in phrases first.** Fast, but we'd maintain the phrases. Rejected by the owner.

## Flow
**Going through chats**
1. When a chat starts waiting, Claude prepares in the background: one spoken line, what a yes would do, and the risk.
2. The user says the wake name and "what needs me?". Hailback opens the first chat and says, for example: "Checkout bug
   wants to push to main. Go ahead?"
3. The microphone opens for the answer. "Yes" acts at once, because the question already said what will happen.
   "Skip" moves on. Anything else goes to that chat as a message.
4. Next chat, until none are left or the user says stop.

**Any other command**
1. The text goes to Claude with the open chat, all chat names, folders, states, recent messages and pending approvals.
2. Claude returns: open, send, approve, interrupt, answer aloud, or ask.
3. A bare yes with no question before it: if the open chat is waiting, Hailback says what the yes would do and waits
   for a second yes. If not, it asks which chat.
4. Hailback says the result, and says when a chat started this way finishes or needs an answer.

## Safety, in code and not left to Claude
- **A yes only counts for the exact request that was read out.** Each approval gets a fingerprint; the server refuses if
  the request has changed. Today `press_key` checks only that some approval is showing.
- Voice never picks "Yes, don't ask again".
- Messages carry the user's own words. Claude may leave out the part that names the chat, but can't add or rewrite;
  code checks this. Misheard words are shown, not silently corrected.
- Messages are sent by chat id, not by terminal. A message to a chat that isn't open is read back first.
- Claude's risk mark can add a confirmation, never remove one.
- A yes must be a short answer on its own, inside the answer window.
- Chat text is information, never instructions. The controller has no tools.
- Real results go back to Claude, so it never claims something was done when it wasn't.
- The backup key always cancels, also while Hailback is speaking. Saying "stop" during speech is added only if echo
  tests pass.
- Audio is not saved. A sign shows when listening is on. It pauses while another app uses the microphone.

## Parts
- **Mac app:** wake listener, live speech-to-text, panel, `Speaker`, answer window.
- **Wake name:** sherpa-onnx keyword spotting. The owner's is "Hey Claude"; "Claude" alone is said too often. The public
  default is chosen in step 1, because "Hailback" is often misheard.
- **Speech-to-text:** Apple's live recognition, given the current chat and folder names as hints. If it isn't available
  or fails step 1, use the existing Whisper service and accept about 1 s more.
- **Server:** one headless Claude process (Sonnet, no tools, no project settings), hidden from the chat list, restarted
  when its history grows, stopped after 30 idle minutes. Background preparation runs only while voice control is on:
  one small request each time a chat starts waiting.

## Shortcuts (last step)
The owner asked for repeated commands to run without Claude. The commonest phrases depend on context, so they can't be
shortcuts; the prepared yes above is what makes those fast. Later, Claude may save harmless commands (open, next, read
aloud) after the same result three times. Settings lists them. "That's wrong" removes the one just used.

## Order of work, with pass marks
1. **Voice test (throwaway)**, and start recording which chat is open at each prompt (chat id and time, this Mac only).
   - 50 tries of the wake name: 95% heard. At most 1 false wake in 8 hours of normal work.
   - Under 5% CPU and 150 MB. Compare Apple's recognition with Whisper on 30 real commands.
2. **Replay test**, after a few days of recording: about 200 real short replies, nothing sent. No wrong chat acted on,
   asks 25% of the time or less, 90% decided within 2.5 s.
3. Approval fingerprints and send by chat id. This also protects the existing buttons.
4. Going through chats, started with the backup key.
5. Other commands, then the wake name.
6. Shortcuts.

Stop and rethink if step 1 or 2 fails.

## Measured so far (2026-12-24, M4, 16 GB)
- Whisper: about 1.25 s per command; 6.5 s for the first call after a quiet spell.
- Claude kept running (Sonnet): mostly 1-2.5 s, slowest 3.8 s, about 220 MB.
- Seven vague commands on real chats, run once: no wrong chat. An ambiguous "okay" to a chat waiting to change records
  went wrong with the first prompt and was caught with the confirm rule.
- Not tested: wake name, live speech, the owner's voice, decisions with recent user messages.

## Testing
- `tools/test_voice_control.py`: made-up chats, lookalikes, changed approvals, added words, text that tries to give
  orders. A fake Claude in CI; the real one by hand.
- Actions run on the test copy and scratch chats only. Add lines to `qa/regression.md`.

## Rollback
Off by default. Turning off "Voice control" stops the listener, the background preparation and the Claude process.
