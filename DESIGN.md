# Hailback design rules

The look follows the character of Raycast's site (reference: `design-md/raycast` in VoltAgent/awesome-design-md, MIT):
near-black layers, hairlines instead of shadows, keycaps, and colour only where it means something. Don't use Raycast's
logo, artwork, red stripes, product names or icons. It covers the Mac app, the iPhone app, the web page and the pairing page.

Where the values live (change them together):
- Mac and iPhone: `macos/Sources/Hailback/Look.swift`; terminal colours in `Theme.swift` (Mac) and `PhoneTheme` (iPhone).
- Web: the "the look" block at the end of the styles in `index.html`, and the top of `pair.html`.

Use the names, not raw colours in views.

## Colours (dark / light)
| Name | Dark | Light | For |
|---|---|---|---|
| canvas | 07080A | FFFFFF | the terminal's page |
| surface | 0D0D0D | F7F7F8 | sidebar, tabs, toolbar |
| card | 121212 | FFFFFF | approval bar, the avatar's buttons, cards |
| raised | 1B1C1E | EDEDEF | buttons, the open chat's tab |
| hairline | 242728 | E2E2E5 | every border and divider |
| ink / muted | F4F4F6 / 9C9C9D | 1A1A1A / 626266 | text |
| needs (yellow) | FFC533 | 7A4F00, dots E59A00 | waiting on you, warnings |
| works (green) | 59D499 | 086A33, dots 22A565 | working, healthy |
| news (blue) | 57C1FF | 1757AC, dots 2B7DE0 | finished and not seen yet, switched on |
| bad (red) | FF6161 | AF2A2C | failed, critical |

- Raycast has no light theme. Ours keeps the white page and Claude desktop's text colours, with the same shapes as dark.
- Text is at least 4.5:1 on its background; terminal text at least 5:1.

## Shapes and parts
- Corners: 4 for keycaps and tags, 6 for buttons, tabs and rows, 10 for cards. No shadows.
- One solid main button per bar (white in dark, black in light). The others are quiet, with a hairline.
- Show the shortcut next to what it does (`Keycap`, or small inside a button).
- A bar that waits on you has a 2 pt yellow edge, not a coloured background.
- Fonts: the system's own (SF Pro, SF Mono).
- Initials and icons are neutral; the ring or dot next to them carries the state.

## Reading text and layers (conversations: the Desk)
Taken from the reference's type scale and surface ladder, sized for a Mac panel. Only these sizes; the names are in `Look.swift`.
| Name | Size | For |
|---|---|---|
| `read` | 15, 4.5 between lines (about 1.5) | everything a chat or Hailback says |
| `strong` | 15 semibold | names, and the question you're answering |
| `label` | 13 | links, notes, choices' explanations |
| `code` | 13 mono | commands and edits |
| `caption` | 12 | time, where your words went, the bottom line |

- Three tones: `ink` for names and what you decide on, `prose` for running text, `muted` for what's around it. Placeholders are `muted` too.
- Four layers you can tell apart: `page` (under everything), `lifted` (waits for you), `bubble` (your words, quiet buttons), and boxes
  sunk back to `page` inside `lifted`. Anything lifted has the stronger `edge` border, not the hairline.
- Only what waits for you is lifted, with the 2 pt yellow edge. Finished and answered messages lie flat on the page, so the eye goes to what's open.
- Buttons in a message are 30 high with an 8 corner. Keys (`Keycap`) number the choices and stand in the bottom line.

## Navigation and settings
- The open item in any list, sidebar or tab row is a `raised` fill with a 6 corner. No accent colour, no side stripe.
- Settings (Mac): a sidebar of sections; each page is titled cards of rows split by hairlines, label left, control right.
  Build them from `LookParts.swift` (`Page`, `Card`, `Row`, `Segments`, `LookToggle`, `LookField`). The web uses the same rows.
- A choice of 2 to 4 short options is a segmented row (`Segments`); longer lists are the system's menu.
- Search (Mac) works like a command palette: field on top, results left, preview right, keys in a bar at the bottom.
- Every window has `WindowLook()` and never paints over its title bar, or the close button disappears.
- Web "Match Terminal" keeps the terminal palettes' own colours and takes only the shapes.
- System parts stay native: menus, alerts, sliders, steppers, the iPhone's lists and sheets (recoloured only).

## Voice panel and history
- The panel is a `card` with a hairline and a 10 corner. It never takes the keyboard, and clicks beside it reach the window under it.
- What you say is on the right in a bubble; what Hailback says is plain text on the left. Older rounds are smaller and `muted`.
- Whatever a yes agrees to is shown in full, never cut off. Yes is the one main button. While something is about to go, it is **Stop**.
- The bar at the bottom says whose turn it is (Listening, Thinking, Speaking) with five moving bars: red while the
  microphone is open, because that must never be missed. **End** is the only red button.
- The tasks you gave by voice are listed above the bar, in your words with the chat under them: a dot in the state's colour (green working, amber needs you), the
  state in words and how long it runs; a counter on top when there are two or more. A finished one shows a check and goes after 8 seconds; the list is empty again when the conversation ends.
  While it only waits for them, the panel shrinks to this list and the bar.
- Voice History is a plain list split by hairlines, with its buttons in a bar at the bottom.

## Desk
- **One thing at a time:** opened, the Desk is a calm page with one `lifted` card (16 corner, at most 640 wide) in the middle, its question at 22 semibold and its points at 17 (18 and 15 on the floating card), buttons 38 high: Yes and No for a plain question, **Answer** for an open one, and always **Later**. Cards behind it show as edges under it, with "1 of 2" and arrows on top. In Hailback's window there is no chat list, no tabs and no Next bar: only **Back to chats** (⌘[).
- The card stays until you answer it or put it off; a more urgent one waits behind it. What you type or say is for the card you see, never for one behind it. Yes after a summary sends the question along.
- What became of your words is one line above the card, for 6 seconds; a failure stays until closed. Hailback's own answer takes the card's place until **Okay**.
- Nothing left: "All clear", what finished meanwhile, and the way back. Working, finished and put-off chats are only numbers under the box; **History** is the conversation described below.
- Read aloud: only the card in front, once, also after a restart. Opened with nothing new: "Two chats are waiting for you."
- **What came of your answers:** a line for each chat you answered, above the box (three at most, two on the floating card; then "2 more"): its name, your words, and what it does now: sent, queued, working with its step and a clock, asks you, answered, stopped. Never more certain than is known: "Isn't working, and no answer came in here", not "done". A click shows the outcome as a card ("You said …", its points, **Got It**); with nothing waiting it comes up by itself. It never takes the place of a card you're looking at.
- **All chats:** the list button (or "1 for later" below the box) shows every chat once, a row each: state dot, name, what it asks or does, since when. Chips filter by state (Needs you, Later, Working, Finished, Idle); the menu sorts by needs you first, waiting longest, latest change or name, and is remembered. A click opens its card, or the chat when it has none. A row isn't the whole request, so nothing can be approved from the list.
- A floating card beside the avatar (480 pt wide and as high as its content, until you drag its edge; drag it anywhere to move it), over any app. The same Desk is also a tab in Hailback's window, for focused work: always the first tab and the first row of the sidebar, with a count of the chats that need you; there its lines and its box are at most 760 pt wide, in the middle, on `page`, without the card's edge. It's in one place at a time. Avatar off: it's drawn on the card.
- It works like a chat app: newest at the bottom, it follows along unless you scrolled up (then a round arrow button brings you back). It starts empty each time it opens; only what still waits for you and tasks that aren't done are carried in.
- Everyone speaks on the left under an initial, a name and the time, as in a team chat: a chat, Hailback, and you (your initial on the `action` colour). A failure is said under your words, in `bad`.
- **Tasks and threads:** words that gave a chat work are a task: a status pill (amber needs you, blue in progress, grey queued, stuck, stopped or chat ended, blue answered, green only for what you marked done yourself; each has its own icon and words, never colour alone; click it to change it). Never "verified": a chat saying so is no evidence, its latest news in at most three lines, and a blue line that opens its thread. What waits for you shows whole in the list too. News moves a task to the bottom. The top bar counts tasks by status; a click shows only those. In a thread the box writes to that chat, and Esc goes back.
- **One place per chat:** news never starts another thread. It goes into the task it's about, or, for a chat you gave no task, into that chat's own thread: the list shows its newest message and a blue line to the ones before. Answer it with work and that thread becomes the task. Words that go on with a thread join it; what was split by mistake is merged from the status menu, or from a quiet … when it has no status.
- Under your words one `muted` line says where they went, and for the main chat why. If that can't be told it says so in `needs`, with **Try Again**, **Open Chat** and **Dismiss**; it is never shown as failed.
- Answered or outdated messages stay, without buttons, with a `muted` line saying how they ended.
- The box at the bottom has a 16 corner: words on top, under them **To**, the microphone and a round Send. Under it what Enter will do while you type, otherwise how many work. Above it a bar with what waits for you, the most urgent first.
- **Short, always:** a summary is one to three bullet points (`•` in `muted`, 4 between them), about 22 words in all, then one question of at most 15. A single point has no bullet. Failures, warnings and what you have to do come before good news; the rest is behind **Show all it said**.
- A command, an edit or a choice is shown whole in a `card` box; if it can't be, there is no Yes, only **Open Chat**. Text that isn't a summary says so.
- **Live** is a quiet capsule beside the microphone. While it's on, a call bar stands above the box: whose turn it is, mute, and **End** (red). Each exchange stays as messages.
- Selected messages have the news colour over them at 18%; **Copy** and ⌘C stand in the bottom line.
- One main button per message. The microphone in the box is red while it's open. In a conversation the avatar here is the speaker, and there is no voice panel.
- After something comes in, buttons wait 0.6 seconds, so a click meant for what was there before does nothing.

## Avatar
A small friendly face, never a glowing-eyed orb: round dark eyes with a catch-light, soft cheeks, a small mouth, gentle lids.
Looks (Settings): Lantern (warm, the default), Pearl (pale), Glass (dark, softened). It follows Auto / Light / Dark and fades
over. Feeling colours are the same in both themes, because they carry meaning. In a voice conversation it is the speaker: it
listens, thinks and talks, stays put, and the conversation opens beside it.
Check both with `tools/test_avatar_mac.sh picture.png`.
