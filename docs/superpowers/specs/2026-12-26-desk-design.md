# Desk: one screen, one assistant, all your chats

Status: approved by the owner on 2026-12-26 (draft 2, changed after an independent review). Size: a project (Mac app, server). Builds on the `voice-control` branch.

## Why
The owner runs several chats at once and wants to stop watching them. One place to deal with, which feels like talking to
a person: it says what came out, what is stuck and what needs an answer, and passes the answer on. Opening a chat stays
possible but should rarely be needed.

## Goals
- One item at a time, in one or two plain sentences: the result, where it's stuck, or what it needs.
- Everything can be answered from there by talking, typing or clicking.
- New work and questions go through the same box: "tell the API chat to add tests", "what is the docs chat doing?".
- When nothing needs you it says so and stays quiet.

## Non-goals (first version)
iPhone, web and Windows; a realistic human face; a live view of what a chat is doing; Claude approving anything itself.
Later: a log for "what happened today?", timed reminders.

## It has failed if
- You still open most chats to understand what the Desk told you.
- A summary says something the chat didn't, or hides what an approval would run.
- An answer reaches the wrong chat.

## Approaches
1. **A Desk window built from the voice and avatar parts (picked by the owner, 2026-12-26).** Room for a real question
   and its exact command. Most of the sending, approving and safety code exists, but answers need binding to the card.
2. **Grow the small floating avatar.** Quickest, but too cramped for real questions, and it still feels like notifications.
3. **Use the main chat as the screen.** Least to build, but slower, and it's one more chat to read.

A realistic human face was left out: lag and small face errors would make it feel less human than the drawn avatar with
a good voice.

## What you see
```
                 (avatar)
  "Checkout is ready: tests pass. It wants to
   push to main. Go ahead?"
   git push origin main
   [Yes]  [No]  [Later]            Open chat
  ------------------------------------------
  To: Checkout   Talk or type...        [mic]
  Next: Docs has a question · 3 finished · 2 working
```
- **A card beside the avatar** (changed 2026-12-26, see "Change after first use"; it was its own window), opened from the menu bar menu, the Chats menu and the avatar's buttons.
- **The avatar** is large and is the same being, never two at once. Until step 4 the floating one sits beside the card.
- **One card.** Order: approvals, questions, stuck, finished; the longest wait first within each.
- **Finished chats come together** as one card, one line each, so five results are one interruption and not five.
  "Got it" marks them seen.
- **Working chats** are only a number.
- **Later** puts the card at the back of the queue.
- **Stuck** means: still working, but a tool failed and nothing has happened since for 3 minutes, or no activity at all for
  15 minutes. The card says only that ("No activity for 15 minutes"), because a long build looks the same. Buttons: Later, Stop it.
- **A card never changes under your hand.** A more urgent one waits in the "Next" line until you're done with this one.
- **Above the card**, your last exchange in small muted text. Older ones go; this is not a chat history.
- **Nothing waiting:** "Nothing needs you. Two are working."

## Answering
| Card | Buttons | Typed or spoken |
|---|---|---|
| Permission | Yes, No, Later | A clear yes or no. Anything else is not sent: it asks for yes or no first |
| Question with choices | One button per choice, Later | The choice, by name or number |
| Open question | Later (and Yes, when a yes is a full answer) | Your words go to that chat |
| Stuck | Later, Stop it | Your words go to that chat (queued while it works) |
| Finished | Got it | A follow-up goes to the chat you name, or the only one listed |
| Can't be shown in full | Open chat | Same as today |

- **Every answer is tied to the card:** the app sends `card: {sid, view, print}`, and the server refuses if the chat no longer
  matches. Today `decide` uses the chat as it is at that moment, so a "yes" could answer a newer question.
- **"To: Checkout" shows where words will go.** Typed text goes straight to that chat through `voice_send`, without Claude
  choosing. Another chat is picked from the "To" menu, or by starting with its name ("docs: ..."); "Anyone" lets Hailback decide.
- **Spoken words** go through `decide` with the card as its own mode, not as the open chat: "open" also loosens approvals,
  because it assumes you can see that chat's screen. If they'd go to a chat other than the card's, it asks first, also with `voice_trust`.
- **Yes on an open question** keeps today's rule: only when the reply is whole and ends in a question, shown in the chat's own words.
- After an answer the Desk says where it went ("Told Checkout to go ahead") and brings the next card.

## Summaries
Today the server keeps only the last paragraph of a reply, at most 300 characters, which is often not the result.
- **`desk_note(session)`** reads the whole last answer (up to 20,000 characters: its start and end) and your last message, and
  returns `{"kind": "result" | "stuck" | "question", "say": "...", "ask": "..."}`. Up to three questions are each asked.
  File names and commands you need to act on are kept exactly.
- **The chat's own `Voice:` line is not used for the card.** In the test below it often left out what a yes would set off, or
  that something wasn't checked.
- **It runs in its own background Claude process** with its own instructions and a 30 s limit. The voice one handles one request
  at a time and remembers the conversation, so sharing it would delay spoken commands and mix chat text into its memory.
- **Kept per answer** (`reply_id`), so each is summarised once. If it fails, the card shows the reply's last paragraph and says so.
- **"Show what it said"** opens the full last answer inside the card.
- **Approvals are never summarised.** The card shows the exact command. Today that works only for a single waiting command
  of up to 160 characters. Step 2 adds the rest from the chat's log: long commands (scrolling), file changes, and other tools
  with what they ask for. Anything that can't be matched to the log for certain still gets "Open chat", except a file edit that is whole on screen.

## Parts
- **Server:** `desk.py` (notes, stuck rule) and `GET /api/desk` -> cards with
  `{sid, view, print, kind, title, say, ask, command, choices, since}`. Local only, like `/api/voice/`.
- **Card check** added to the existing send, answer and choose endpoints; `decide` gets the card mode.
- **One queue:** the Desk, "what needs me?" and the avatar's updates share `Store.waitingQueue` and one "seen" state. Got it or
  dismiss in one place counts everywhere.
- **Mac app:** `Desk.swift` (window) and `DeskModel.swift` (current card, no views, testable). It is a window over `VoiceControl`'s
  conversation plus typing; "what needs me?" uses it instead of opening each chat when the Desk is in front.
- **Avatar:** first version moves the existing floating one into place beside the card. Drawing it inside the window comes in
  step 4, because its view is tied to its own floating panel.
- **Voice:** `VoiceControl` stays the only owner of the microphone and of speech.
- **Look:** `DESIGN.md` names and parts only; new Desk rules are added there.

## Safety
- All rules of voice control stay: exact approvals, no "don't ask again", messages can't be commands, chat text is
  never an instruction.
- A clicked Yes is for the `print` on the card. Enter never presses Yes: it only sends text you typed.
- The Desk reads a new card aloud only while it's in front and read-aloud is on. It opens the microphone only inside a
  conversation you started.

## Order of work, with pass marks
1. **Summaries only, no screen.** 30 real finished answers: the `Voice:` line and `desk_note` side by side, each checked against
   the full answer; the owner judges the doubtful ones. Pass: none says something the answer doesn't, and 27 are enough to act on
   without opening the chat. Also count how many recent approvals could be shown in full. Stop and rethink if summaries fail;
   if under 80% of approvals can be shown, showing long commands and file changes moves into step 2.
2. `/api/desk`, the card check, showing every kind of approval in full, and their tests.
3. The window with clicks and typing.
4. Voice, and the avatar inside the window.
5. **Three days of real use**, counted by the app on this Mac: cards shown, answered there, chat opened. Pass: 80% handled
   without opening the chat, over at least 50 cards.

## Result of step 1 (2026-12-26)
Real finished answers from the last 7 days, checked blind by a separate Claude (Opus) against the full answer.

| | Says something false | Enough to act on |
|---|---|---|
| Round 1, `Voice:` line | 5 of 30 | 11 of 30 |
| Round 1, `desk_note` | 1 of 30 | 26 of 30 |
| Round 2 (30 other answers), `Voice:` line | 9 of 30 | 13 of 30 |
| Round 2, `desk_note` corrected | 2 of 30 | 29 of 30 |

- Corrected between rounds: long answers were cut too short, and only the first of several questions was asked.
- The two in round 2 are small (a file called "four" instead of "four.txt"; "the chat checked it" when the answer's own agent did),
  but the mark was none, so it isn't strictly met. Exact names became a rule.
- Final instructions, on the 7 answers flagged before and one more long one (8,000-10,000 characters for the two longest): all 8 enough to act on, 1 still
  wrong in a small way (it said a file's contents were all there was, instead of the file being the only one in the folder).
  A re-check of known failures, not a fresh sample: `tools/test_desk.py` and three days of use have to confirm it.
- **Approvals:** of 11 recorded ones with a chat log, 1 (a question with choices) could be answered on a card today. Most were
  requests to control the screen. A small sample, but far below 80%, so showing them in full is part of step 2.

## Result of step 2 (2026-12-26)
On a test copy with real chats and one scratch chat (Claude Code 2.1.358): summaries of real waiting chats, a 200-character command shown in
full with Claude Code's own warning, an old card refused (click, voice and typing), the right one accepted.
- Corrects step 1: the 1 of 11 was counted with the voice rules. The app's normal approval buttons already covered more.
- **File edits:** Claude Code didn't log a file edit until it was answered (3 of 3 tries; new files and commands were logged at once). The
  owner decided (2026-12-26): Yes is allowed from the screen alone when the whole edit is in the box, the log doesn't say
  otherwise, and the box is still the same when you press it. Commands always need the log.
- Not tried live: requests from other tools, such as controlling the screen.

## Result of step 3 (2026-12-26)

Window tried in a separate copy of the app with two scratch chats: a command, a file edit, a choice, an open question, a
follow-up and a message to another chat by name all reached the right chat. The avatar is already inside the window (planned for
step 4), so the floating one goes away while the window shows. Voice came right after it.

- **Voice (step 4):** tried with a pretend microphone and, on a scratch chat, with typed stand-ins for speech: a permission needs
  "approve", a choice is asked back once, a question takes "yes, go ahead". Not yet tried with a real voice.
- After a security review: no key is pressed unless the screen shows exactly one Yes and one No, or that question's own options.

- A file longer than the terminal's window can't be shown whole, so it still needs Open Chat.
- Found and fixed: after a No, the chat's older answer came up as if it were new.

## Change after first use (2026-12-26)

The owner found switching to another window not smooth while working, and asked for the Desk to open from the floating avatar on
the current screen. So it is now a floating panel beside the avatar, on every Space and over full-screen apps, that takes the
keyboard without bringing Hailback forward. The avatar stays where it is; it's drawn on the card only when it's turned off.
Considered: a page inside Hailback's main window (still means switching to Hailback). While the card is on screen, the avatar's
own updates and Mac notifications stay quiet.

Later that day: the card can be moved and resized, and typed words go through "Hailback decides" by default (the owner's choice)
instead of straight to the card's chat. A plain yes, no or named choice still goes to the card without Claude. Words for the
card's chat are sent as typed, words for another chat ask first, and a permission still takes only a clear yes or no.

## Change after more use (2026-12-28)

The owner found one card at a time flat, and asked for a chat like ChatGPT's: everything new comes in as a message, answers stay
visible, and it starts empty each time it opens. This replaces "One card", "Later", "Got it" and "Above the card" in this document.
What still waits when you open it is brought in, because hiding an open permission would be worse than showing it. With more than
one chat waiting, a typed yes needs **Reply** or a button. Chats' names are no longer read aloud (the owner's request).

## Testing
- `tools/test_desk.py` (made-up chats, fake Claude): order, grouping, Later, stuck, a card whose chat changed before a click, typed
  and spoken yes, a reply that mentions another chat's name, a failed summary, a very long answer, chat text that gives orders.
- `DeskModel` check in Swift: the card stays put when a more urgent one arrives.
- By hand, on the test copy with scratch chats only: each row of the table above, light and dark, small window, Reduce Motion.
- Add lines to `qa/regression.md`.

## Rollback
Off by default (Settings). Off: no summaries, no window. Nothing else in Hailback depends on it.

## My calls, please check
- It's called "Desk". Mac first, made for sitting at the Mac, with voice for everything; the owner hasn't said which matters more.
- Stuck after 3 minutes (failed tool) or 15 minutes (silence).
- The review suggested leaving the avatar outside the window in the first version. It stays in, as step 4: feeling like a person is part of the request.
- Summaries use the owner's Claude plan: one request per finished answer, only while the Desk is on.

## 2026-12-31: shorter summaries

The owner asked for a Desk that is always short and to the point. Summaries are now one to three points instead of a
paragraph. Tried on 20 real answers, each compared with the whole answer: median 22 words instead of 38, questions at most
about 15 words instead of 27. To try a new wording: run `desk.Claude` over recent answers, read each result beside its answer
for anything wrong, vaguer or missing (failures, warnings, what they must do), then raise `desk.STYLE`.

## 2026-12-31: one thing at a time

The owner found that the Desk felt like any other chat, that the other chats around it invited switching, and that it read
everything out again each time it opened. So it opens on one card with nothing else in the window. On 28 December one card at a
time had been found flat; what's different now: the conversation is one click away (History), the box still takes anything, and
the card says where you are among the others. If it feels flat again, History can become the first view: `Desk.history`.
A summary's plain question has Yes and No (never one with "or", a question word or two questions); the question goes along.

## 2026-12-31: what came of your answers

The owner couldn't tell whether a chat did anything with an answer given on the Desk, or how it ended: "Sent to …" left after six
seconds, and the rest was only in History. Now each chat you answered keeps a line until you've seen its outcome
(`DeskThread.Follow`, `step`, `outcome`; kept over a restart for a day). An outcome is the first answer that came after your words.
The server gives the step (`doing` in `/api/desk`), from the tool call the chat is on.

The same day the owner asked for a way to find chats put aside, and to sort and filter. The list is one click away and not the
first view, so the Desk stays one thing at a time (`DeskThread.rows`, `sorted`, `listing`).
