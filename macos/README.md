# Hailback for Mac

A native Mac app for Hailback: no webview. The chat list is SwiftUI, and each chat is a real terminal
([SwiftTerm](https://github.com/migueldeicaza/SwiftTerm), MIT) mirroring its tmux pane, the same way as the web
Terminal view. It talks to the Hailback server running on this computer.

## Build and run

```
./build-app.sh            # build/Hailback.app
./build-app.sh --install  # also copies it to /Applications and opens it
```

Needs Xcode's command line tools (Swift 5.9+) and macOS 14+. The Hailback server must be running
(`http://127.0.0.1:7788` by default). Another address: `defaults write com.hailback.mac serverURL http://127.0.0.1:7790`.

## What it does

- Chat list grouped by *Needs you*, *Working* and *Idle*, refreshed every 2 s; a Dock badge and a menu bar item
  with what needs you; a notification when a chat starts needing you (click it to open the chat).
- Each chat started with **New Chat** (⌘N, in tmux) opens as a terminal: you type, paste, approve menus and scroll
  right there. Chats in plain Terminal tabs are listed but have no live view.
- **End Chat** ends the chat and closes the Terminal tab New chat opened.
- Safari-style tabs across the top, one per chat: status dot, name, an orange badge on the ones that need you. Tabs
  stay in your order: drag one to move it; new chats open at the end. They share the width (44–240 pt; narrow tabs
  show just the dot and a short name; the row scrolls past that), ✕ on hover ends the chat (asks first), **+** starts one.
  So you can switch with the sidebar closed. When a chat asks something (a permission, a question, a menu), its choices show as buttons (⌘1–⌘9).
- **Rename** (⌘R, or right-click a chat) gives a chat your own name; empty goes back to the tab's title.
- **Attach File** (⌘O) uploads files and types their paths into the chat (no Enter).
- **End Chat** (⇧⌘W, toolbar ⓧ, or right-click a chat in the list or a tab, or a tab's ✕) asks first, then stops the agent
  and closes its tab; works for plain Terminal tab chats too.
- Look: near-black layers in dark, a white page in light, hairlines instead of shadows, and colour only where it means
  something: yellow waits on you, green works, blue is new, red failed (rules in [`DESIGN.md`](../DESIGN.md)). Colour mode Auto, Light or
  Dark, and the terminal text size, are in Settings → Appearance. Short fades when switching; none with Reduce Motion.
- **Search** (⌘F): every message in your chats; results on the left, the message on the right. ↑↓ chooses, ↩ opens the chat.
- **Moving between chats:** ⌘J jumps to the next chat waiting on you (approvals, then questions, then finished-unread; longest
  wait first; press again to move on; ⌥Space uses the same order). ⇧⌘] / ⇧⌘[ next / previous tab, ⌘R rename. Tabs show the
  project folder before the name; the end-chat ✕ shows on hover. The list has a Finished section for chats that finished
  while you were elsewhere, shown even with idle chats hidden. A slim **Next** bar under the tabs shows the chat ⌘J goes
  to, why it waits and for how long, with Yes / No for a plain permission prompt (answer without switching), Open, and
  +N for the rest; Settings → Chats turns it off.
- **Mac Health** (⇧⌘H, Window menu, or the note under the chat list): CPU, memory and pressure, swap, disk, battery,
  heat and uptime; what to do about each problem (free up space, quit the biggest app, plug in); the apps using the
  most memory or CPU, helpers counted in, with Quit. Checks every 30 s (every 3 s while open). Critical problems send a
  notification (disk almost full, memory critically low, too hot, battery at 10%); warnings too if you choose.
- Full screen (⌃⌘F): the toolbar hides and slides down with the menu bar when the pointer reaches the top edge
  (switch off in Settings → Appearance). The tabs stay visible.
- Notifications when a chat needs you (sound: Glass) or finishes (sound: Hero), each switchable, with quiet hours
  (banner, no sound), in Settings (⌘,). ⌥Space brings Hailback forward on the chat that needs you. Open at login.
- Notifications need the app signed with a real certificate: `build-app.sh` uses your Apple Development (or
  Developer ID) certificate when there is one; an ad-hoc signed build runs but macOS refuses its notifications.
  Problems are logged to `~/Library/Logs/Hailback.log`.

## Voice control

Talk to Hailback from any app. Off by default: turn on **Settings → General → Talk to Hailback with ⌥\`** (the key above Tab).

- **Hold ⌥\`** while you speak and let go, or **tap it** and talk; a pause ends what you say. With the avatar on, pressing and
  holding it or its Talk button works too.
- **What you can say:** "what needs me?", "what is the docs chat doing?", "tell the API one to run the tests", "approve it",
  "pick the second one", "stop", "end the finished ones", "new chat in shop, fix the header". Work or a question about one
  project goes to its open chat, or to a new chat in its folder. The **main chat**, a Claude Code chat in your home folder, gets
  only what needs it: you ask for it, you answer it, the request takes several chats or projects, it's about past work, it belongs
  to no project, or the project can't be told. Hailback says which of these it was, and starting the main chat waits 3 seconds
  so you can cancel, unless you asked for it.
- **Keep the conversation going** (a second switch): after each answer the microphone opens again, so you can just reply. **End**,
  "that's all" or a tap on the key closes it, and so does a long silence (it asks "Anything else?" first); **Mute** keeps the
  conversation with the microphone off. With the natural voice (Kokoro) you can talk over an answer to stop it.
- **Your tasks stay in view:** each task you give has a line, in your words, on the panel (working, queued, needs you, done) with its running time.
  The list belongs to this conversation and is cleared when it ends.
  The conversation stays open while one is running, with the microphone closed, and reads out the result. "Tell me when the
  API chat is done" does the same for work that was already running.
- **Closing a chat** ("I'll continue later, close it for now") keeps it saved, so you can continue it later.
- **It asks for a yes** before it sends a message, passes your words to the main chat, approves, ends or starts a chat. Opening
  a chat and stopping the work in the chat you have open happen straight away. With
  `voice_trust` on (see [Setup](../docs/SETUP.md#voice-control-mac-app)) clear requests go ahead without one; endings, approvals and, in a
  continuing conversation, jobs for the main chat are said first with a few seconds to stop them: **Escape**, or **Stop** on the panel.
- **Voice history** (off by default): what it heard and answered, as text on this Mac, with Copy and Clear. Never sound, and
  never the command of an approval.

What it needs and what leaves your Mac: [Setup](../docs/SETUP.md#voice-control-mac-app).

## Desk

One place for all your chats, off until you turn it on in Settings. It opens beside the avatar, over the app you're in, and
Hailback doesn't come forward. Open it with the avatar's tray button, the menu bar menu or **⌘D** in Hailback; **Esc**, the × or
the same button closes it and the keyboard goes back to your app. Drag the avatar and it follows, or drag
the card itself and it stays where you leave it (double-click its title: back beside the avatar). Drag its free edges or corner to change its size (remembered); double-click there for the usual size.

- **It works like a chat.** Approvals, questions, chats that may be stuck and finished work come in as messages, and your answers
  stay between them. **Each time you open it, it starts empty**: only what still waits for you is brought in. Closing it clears it.
- **Finished chats** show what came out in a sentence or two, written by Claude (Sonnet, on your plan, once per answer, and only
  while the Desk is open). **Show all it said** has the full answer of
  that card, in the chat's own words, also when the chat has moved on. A chat that stopped without an answer says so.
- **Approvals are never summed up**: the card shows the exact command or file edit. If it can't show all of it, it offers
  **Open Chat** instead of Yes.
- **Type** to answer or ask. Enter only sends your words; a permission needs a clear yes or no. Press **Reply** under a message,
  use the **To** menu, or start with a chat's name (`docs: fix the header`) to choose the chat. Otherwise **Hailback decides**: a
  plain yes, no or choice goes to the one chat that's waiting; with more than one waiting it asks which; for other words it
  works out the chat and, with `voice_trust` on, does it. A harmless guess shows **Cancel** for a few seconds; it asks only when
  it isn't sure or a mistake would be serious.
- **Where it goes:** while you type, the line under the box says what Enter will do; after it, the line under your words says what
  happened: sent, queued, a new chat and its folder, or the main chat and why.
- **When it can't tell if a message arrived** (the server was slow or stopped), it says so and asks the server by itself. **Try
  Again** never sends it twice: the server remembers each delivery for 24 hours, also after a restart, and it is sent again only
  if the server never got it. If the server stopped in the middle, open the chat and look; **Put Words Back** gives you the text.
- **Waiting for you:** the bar above the box counts permissions, questions and stuck chats; click it for the most urgent one.
- **Speak into the box:** the microphone there writes your words into the draft as you talk. Correct them, or press it again to
  add more; only Enter sends. It stops by itself after 8 quiet seconds.
- **Select several messages** by dragging over them (or Shift-click), then ⌘C. **Start a chat** by asking: "start a new chat in shop and fix the header".
- **Tasks and threads.** Work you give a chat, typed or live, becomes a task with a status: in progress, queued, needs you, may be stuck, answered, stopped, chat ended, marked done. "Answered" means the chat gave an answer, not that the work was checked; Hailback never calls it verified. What its chat brings goes into its thread; open it to read on or reply there (Esc goes back). Click the status to mark it done or not; click a count in the top bar to see only those. Tasks that aren't done are still there when you open the Desk again.
- **One thread per chat.** Everything a chat brings goes to one place: the task it's about, or that chat's own thread. Your reply to it goes there too, and becomes a task if it gives the chat work.
- **Drop everything in the box.** Hailback compares your words with the threads there: an addition, a correction or a question about one goes on in that thread, and to its chat; only a different piece of work starts a new one. When you choose the chat yourself, it goes on with the latest thread of that chat. If one was started anyway, click its status (or **…**) and **Merge into** another thread of the same chat, or merge them all. Threads of different chats can't be merged: each chat has its own memory and folder.
- **As a tab:** the Desk is also the first tab in Hailback's window and the first row in the sidebar (**⌘0**), for full-screen work. The buttons at its top right move it between the tab and the floating card (**⌘D**) with everything that was said. Going to another tab keeps the conversation for when you come back; the eraser clears it, except for tasks that aren't done.
- **Talk live** with the **Live** button, **⌥\`** while the Desk is on screen, or the avatar's Talk button: a pause sends what you said; the conversation stays in the Desk. New
  messages are read out one at a time, without the chat's name (a command never is). "Later" goes to the next one; a permission
  needs "approve", or a click on Yes. With voice off, they are read only while replies are read aloud (⇧⌘L).
- An answer counts only for the message you saw: if that chat has moved on, nothing is sent and its new message comes in.
- `~/.config/hailback/desk-use.jsonl` counts messages shown, answered and opened (time and kind only, on this Mac).

`tools/test_desk_mac.sh` checks the conversation and what typed words mean.

## Avatar

A small floating figure that shows what all your Claude chats are doing and how it feels, tells you which ones finished
or need you, and starts a voice conversation. Turn it on with **Show Avatar** in the menu bar menu or in Settings.

- **Looks:** Buddy (a small figure with arms and feet), Lantern, Pearl or Glass.
- **Body:** resting, thinking, reading, working, juggling several chats, a step that failed, a chat that finished, a chat
  that needs you. Buddy holds a laptop while chats work, waves when one needs you and throws its arms up when one is done.
- **Face and colour:** a feeling Claude sets itself with `tools/feel.py`. The newest one from any chat shows and fades
  over 4 minutes. This needs the hook from `tools/voice_hook.py`; it asks Claude only while the avatar is on screen.
- **Updates:** above it, up to three chats that need you or just finished, with their name and latest message. Click one to
  open it; point at it to **Reply** or dismiss it. Chats that are still working aren't listed. Only chats in Hailback's own
  list show. The arrow under the avatar (or Settings) hides them; a coloured dash then says there is something.
- **Point at it** for New Chat (type the first message right there; it starts in your New Chat folder), Talk (with voice
  control and "Keep the conversation going" on), reading replies aloud (on or off with one click) and Open Hailback.
- **On the figure itself:** press and hold to talk, drag to move, double-click to open the chat it's reacting to,
  right-click to hide it. Clicks beside the figure go to what's behind it.
- **Moves out of the pointer's way** (Settings, off by default): it fades as the pointer passes, slides aside if you stay,
  and clicks go through it; hold ⌥ for all of the above.
- Easy on the eyes: it settles within 10 s, is dimmer 20:00-07:00, follows Reduce Motion and stops drawing when covered.
  `tools/test_avatar_mac.sh` checks this.

## Settings (⌘,)

Sections in a sidebar:

- **General:** server address (with a connection test), open at login, ⌥Space, voice control and its history, menu bar item,
  avatar (on/off, look, chat updates, moving out of the way), Dock badge and bounce.
- **Chats:** tabs, the Next bar, idle chats, chats without a live terminal, sort by recent or name, ask before ending, New Chat's
  agent and folder (or ask each time).
- **Notifications:** needs-you and finished on/off, a sound for each (any macOS system sound, with preview), also while Hailback
  is in front, Mac health alerts (critical / with warnings / never), quiet hours.
- **Appearance:** colour mode Auto / Light / Dark, hide the toolbar in full screen, text size.
- **Terminal:** Option as Meta, copy on select, scroll speed for full-screen apps.
- **Voice:** which voice reads aloud and how fast, and reading Claude's replies aloud (⇧⌘L).

## How it works

The terminal uses the server's Terminal view endpoints (see `docs/TERMINAL.md`): `GET /api/term/stream`
(hello, history, data, mode, end) in; `/api/term/input`, `/api/term/resize` and `/api/term/wheel` out. Like the
web view, the app removes tmux's terminal queries and mouse-mode switches from the incoming bytes
(`QueryFilter.swift`), so the terminal never types answers into the pane; the wheel goes to full-screen apps
(Claude Code) through `/api/term/wheel` and scrolls a shell's own scrollback otherwise. Every POST carries
`X-Dash: 1` and an `X-Hb-Req` key.
