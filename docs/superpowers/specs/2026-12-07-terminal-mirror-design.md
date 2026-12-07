# Terminal view: an exact mirror of a chat's tmux pane

Date: 2026-12-07 · Status: approved; implemented

> **Note (implementation):** the viewer attaches with `-f ignore-size` only, not `read-only`. tmux rejects
> `send-keys` for a session while a read-only client is attached to it ("client is read-only"), and typing goes
> through `send-keys`. The viewer still never writes to its pty, so it only watches. Mentions of `read-only`
> below describe the original design.

## Why

The chat view is Hailback's own rebuild of the conversation from the agent's transcript, and the live strip is
plain text read from Terminal.app. Side by side with the real terminal (QA run, 2026-12-07), the app loses the
colours (diff backgrounds, syntax, spinner, mode line), Claude Code's side panels (`/diff`), the spinner and
progress line, the input box and its suggestion, the scrollback, and direct keys. The owner wants the app to show
**exactly** what the terminal shows, every detail, with no per-agent parsing to maintain.

## Goals

- A **Terminal** view of a chat that is the real terminal: the bytes tmux sends to a terminal, drawn by a real
  terminal emulator in the browser. Colours, panels, cursor, spinner, input box, wide characters, all exact.
- Typing in the Terminal view goes straight into the pane, like the keyboard at the Mac (arrows, Tab, Esc,
  Ctrl-C, paste). On the phone, a key bar supplies the keys a phone keyboard lacks.
- Scroll back through earlier output.
- Readable on every device: the pane is drawn at the width of the device you are looking from.
- Works while the Mac is locked, and remotely (Tailscale, Cloudflare) under the same access rules as today.

## Non-goals

- Chats that are not in tmux (existing Terminal.app tabs, Windows consoles). They keep today's chat view and live
  strip. No shell alias to move `claude` into tmux.
- Recording or replaying sessions.
- Replacing the chat view: it stays (approve buttons, voice, queue, history search).

## Anti-goals (a failure even if it works)

- Any per-agent parsing or reformatting in the Terminal view.
- Content leaving the computer beyond what remote access already serves (no CDN: the emulator is served locally).
- A device that isn't allowed to control chats today (unpaired, plain HTTP remote) being able to type.
- Stray tmux clients or processes left behind after a viewer closes, or after the server restarts.
- Breaking Python 3.9 standard-library-only core, or the Windows build (where this view is simply absent).

## Decisions made with the owner

1. **tmux mirror** (over a Hailback-owned PTY launcher, or video of the Terminal window).
2. **Only new chats.** "Don't worry about old chats": the view is for tmux sessions Hailback creates (New chat
   opens in tmux by default when tmux is installed). Other tabs and your own tmux sessions keep today's views.
3. **Chat | Terminal switch** in each chat's header; the device remembers the last choice. Hidden for chats that
   aren't tmux panes.
4. **Fit the device:** the pane is resized to the viewing device's size, and the agent re-wraps. If two devices
   (or a Mac Terminal attached with `tmux attach`) watch at once, the most recently active one sets the size
   (tracked by Hailback; see Size below). When nobody views it in the app, the Mac tab's own size applies.
5. **In Terminal mode the message box is replaced by a floating mic / file button** that types into the terminal
   without Enter (voice: the transcript; file: the uploaded path). The terminal has its own input line, and typing
   into a busy Claude Code queues natively. Chat mode keeps the message box.

## Approaches considered

| Approach | Exact? | Cost | Verdict |
|---|---|---|---|
| **Attach a tmux client per viewer, stream its bytes to xterm.js** | Byte-exact; tmux redraws the full screen on attach, so no replay | Small server piece + a vendored MIT JS library | **Chosen** |
| Hailback-owned PTY launcher (`hb claude`) teeing output | Exact, no tmux | Hailback must keep a screen model for late joiners (what tmux already does) | Rejected |
| Screen-record the Terminal window | Pixel-exact | Screen Recording permission, fails locked or hidden, heavy on phone data, no text | Rejected |
| Improve `capture-pane` polling into the existing strip | Snapshots, no cursor/input box timing, polling lag, no direct keys | Low | Rejected (not exact) |

## How it works

### Verified in a spike (tmux 3.8, macOS)

- `tmux attach-session -t <session> -f read-only` inside a PTY (`pty.fork`) receives the full screen with real
  SGR colours immediately; killing the client process removes the client cleanly.
- `-f ignore-size` is **not** enough on its own: when it is the only client, the window still takes its size.
  `window-size manual` pins the size; with a normal client attached, an `ignore-size` client leaves it alone.
- A client normally enters the alternate screen (`ESC[?1049h`), which has no scrollback in the browser. Attaching
  with `TERM=hailback` and `TERMINFO` pointing at a private entry compiled from `infocmp -x xterm-256color`
  minus `smcup`/`rmcup` (with `tic -x`) makes tmux draw on the normal screen.

### Server (`server.py`, new helpers in `tmuxctl.py`), standard library only

- `GET /api/term/stream?sid=…&cols=…&rows=…`: Server-Sent Events. Only for sessions whose tty is a tmux pane;
  404 otherwise. Starts a viewer:
  1. Ensure the private terminfo entry exists (compile once into Hailback's config/cache folder; if `tic`
     or `infocmp` is missing, fall back to `xterm-256color` and accept no scrollback).
  2. **Size** (decision 4). The viewer is an `ignore-size` client, and Hailback sets the size explicitly with
     `resize-window -x cols -y rows`. Note `resize-window` sets the window's `window-size` to `manual`
     (tmux man page), and tmux never sees "activity" from a read-only client whose input arrives through
     `send-keys`, so `window-size latest` can't do this by itself. "Most recently active device" therefore means
     the Hailback viewer that most recently opened, sent input, or reported a resize/focus; the server tracks
     this per window and resizes to that viewer's size. When the **last** Hailback viewer of a window closes
     (stream ends, the page is hidden, or the server stops or restarts), Hailback unsets the option
     (`set-option -wu window-size`), so tmux sizes the window from its normal clients again: a Mac Terminal
     tab attached with `tmux attach` (what New chat opens) goes back to its own size. On startup, Hailback
     unsets `window-size` on windows it left manual (record them in state) in case it stopped uncleanly.
  3. `pty.fork()` → `tmux attach-session -t <pane's session> -f read-only,ignore-size` with `TERM=hailback`;
     set the PTY size to `cols × rows` (`TIOCSWINSZ`).
  4. Send an initial `history` event: the scrollback above the screen from
     `capture-pane -e -p -S -<N> -E -1` (N about 2000), then stream PTY output as `data` events
     (base64 chunks, coalesced every ~16 ms).
  5. When the client disconnects (write fails) or the stream ends: SIGTERM the tmux client and reap it.
     Also on server shutdown. Cap concurrent viewers (e.g. 8) and send keep-alive comments.
- `POST /api/term/input` `{sid, data}`: raw bytes from the emulator (`onData`), sent with
  `tmux send-keys -H <hex…> -t <pane>`. Same access checks as `/api/send` (POST guard, `X-Dash`, paired device
  over HTTPS when remote). Batch per frame on the client.
- `POST /api/term/resize` `{sid, cols, rows}`: when the device's view size changes or it becomes active again;
  resizes the window and the viewer's PTY.
- **Which chats get the view:** only tmux sessions Hailback created (New chat; one window, one pane). tmux
  sessions you started yourself keep today's views, so Hailback never resizes or changes them (decision 2).
  If a Hailback session gains a second pane or window, the view closes with a note and falls back to the chat.
- Hailback-created sessions get `status off` so the mirror has no tmux status line (a session option; it also
  hides the line for anyone attaching with `tmux attach`, which matches a plain tab).

### Browser (`index.html`, `sw.js`)

- Vendor **xterm.js** (MIT) as local static files, loaded lazily the first time a Terminal view opens; cached
  by the service worker for offline start. No add-ons are required; a fit calculation measures the view and
  derives `cols × rows` from the font's cell size, with a minimum font size for readability.
- Chat | Terminal switch in the chat header, stored per device (`localStorage`). Chat mode is unchanged,
  live strip included (for tmux chats it already has exact colours from `capture-pane -e`). Only Terminal mode
  opens a stream, so a stream (and a resize) happens only while someone is looking at the Terminal view.
  The stream closes when the page is hidden (`visibilitychange`) and reopens when it's shown.
- On open: write the `history` event into the emulator, then stream. Typing, paste and keys go to
  `/api/term/input`. On the phone: a key bar (Esc, Tab, Shift-Tab, arrows, Ctrl-C, Enter) above the keyboard.
- **The message box is replaced by a floating mic / file button** (decision 5): tap the terminal to type keys
  straight in; the floater types a voice transcript or an uploaded file's path into the terminal without Enter,
  through the same `/api/term/input` queue. The key bar shows only while the terminal has focus.
- If the emulator fails to load, show the existing live strip instead.

### Tests and checks

- `tools/test_term_mirror.py` (real tmux, like `test_tmux.py`; skipped where tmux is missing): start a session,
  print coloured lines, open the stream, assert the screen arrives with SGR codes and without `ESC[?1049h`;
  send input bytes and see them in the pane; resize and check the window size; close the stream and check
  `list-clients` is empty. Added to the CI jobs that run `test_tmux.py`.
- `check_web.py` covers the new inline JS; the vendored library is excluded from the privacy scan only if needed.
- Live QA (add to `qa/regression.md`): a Claude Code chat in tmux, side-by-side screenshots of `tmux attach`
  in Terminal.app and the Terminal view on desktop and phone width; typing a reply and answering a menu from
  the Terminal view.

## Constraints

- Python 3.9, standard library only for the core; `pty`, `fcntl`, `termios` exist on macOS and Linux only, so
  the endpoints return 404 on Windows and the switch is hidden.
- Public repository: no personal paths or names in code, docs or tests.
- `ThreadingHTTPServer`: one thread per open stream; keep the cap.

## Left to the builder

- Exact SSE event format, chunk coalescing and base64 vs. UTF-8-safe encoding.
- Where the terminfo entry is stored, and how to detect tmux versions that lack `-f read-only` (3.2+) and fall
  back to the live strip.
- Whether xterm.js's own scrollback fills correctly from tmux's full-screen scrolling; if not, show the
  `history` capture in a separate "Earlier output" block above the emulator.
- Key bar layout and the minimum font size on phones.
