# Terminal backends

Hailback drives the terminal app to type replies, press keys, read the screen and open or close tabs.
Every function that does this is marked `@terminal_action` in `server.py` (see `TERMINAL_ACTIONS`). Together
they are the interface a terminal backend has to provide.

**tmux** (`tmuxctl.py`) works next to either: any session whose terminal is a tmux pane is driven through tmux
(`send-keys` for text and keys, `capture-pane -e` for the screen with its real colours and scrollback, `kill-pane`),
on macOS and Linux, also while the screen is locked. Implementations are registered with `@tmux_action`; the
`terminal_action` dispatcher checks first whether the action's tab or session is a tmux pane. New chat uses tmux
when Settings → *New chats open in* is *tmux*, or always when there's no other backend (Linux).

There are two backends: **macOS Terminal.app** (`TERMINAL = "macos-terminal"`, AppleScript and System Events) and
the **Windows console** (`TERMINAL = "windows-console"`, `winconsole.py`: attaches to an agent's console and uses
the console input/output functions; works in Windows Terminal tabs and console windows, no focus or unlocked
screen needed). Windows implementations are registered with `@windows_action`. On other systems `TERMINAL` is `None`: the dashboard still runs (sessions from transcripts, status,
push notifications, history), and each action returns its normal failure with a clear "isn't available on this
system yet" message. Settings → About → Terminal control shows which backend is active.

Windows support: [#1](https://github.com/pysingh09/hailback/issues/1) (console backend) and [#5](https://github.com/pysingh09/hailback/issues/5) (other programs' tabs, service).

## The interface

| Action (`server.py`) | What it does | macOS Terminal | Windows console (`winconsole.py`, CI-tested) |
|---|---|---|---|
| `terminal_tabs()` | tab id → title for every open tab | AppleScript over Terminal windows/tabs | console title of each agent (`GetConsoleTitle`) |
| `focus_tab(tty)` | bring a tab to the front | AppleScript `set selected` | not available (Windows Terminal can't select a tab from outside) |
| `send_text(tty, text)` | type a message and press Enter | `do script … in tab` (+ a second Enter) | `WriteConsoleInput` key events, then Enter (+ a second for agents) |
| `_type_in_tab(tty, text)` | type text + Enter (works while locked) | `do script` | same as above |
| `press_key(sid, n)` | answer a menu by option number | `do script` with the digit | console input |
| `press_keys(sid, key)` | real key presses (arrows, Esc, Tab…) | System Events (needs unlocked Mac + Accessibility) | console input (virtual key events) |
| `screen_choose(sid, i)` | pick option *i* of an on-screen menu | arrows via System Events, then Enter | console input |
| `mac_locked()` | can keys be pressed right now? | `CGSSessionScreenIsLocked` from `ioreg` | always `False`: console input works while locked |
| `system_new_tab(cmd)` | open a new tab, run a command | Cmd-T via System Events, else a new window | (used through `new_session`) |
| `new_session(path, prompt, agent)` | start an agent in a new tab | uses `system_new_tab` + `send_text` | `wt.exe new-tab -d <folder>` (else a PowerShell window), first message as an argument |
| `stop(sid)` | stop the current step (Esc for Claude Code) | Esc via System Events | console input: Esc |
| `interrupt(sid)` | Ctrl-C the foreground program | SIGINT to the tab's foreground process group | `GenerateConsoleCtrlEvent` |
| `end_session(sid)` | end an agent and close its tab | SIGTERM, then AppleScript closes the tab | `taskkill /T /F`; the tab closes per its profile |

Reading the screen (`providers.screen_text`, Terminal `contents`/`history`) is the matching read side: on
Windows, `ReadConsoleOutputCharacter` on the agent's console (the visible window; there's no scrollback).

On Windows a tab is identified by its agent's process: `win:<pid>`, from Claude Code's session files.

Session discovery outside Claude Code (`providers.other_tabs`: Codex, Gemini, Cursor, Antigravity, Copilot, OpenCode and the rest of `providers.KNOWN`, shells) uses `ps` and `lsof`
on macOS. On Windows, `winproc.py` (stdlib ctypes) gives the same: the process tree (`CreateToolhelp32Snapshot`),
command lines (`NtQueryInformationProcess`), working folders (read from the process parameters, like psutil),
start and CPU times. `providers.windows_consoles()` turns that into tabs: a tab is the program a terminal
started (a child of Windows Terminal or VS Code, or a shell/agent opened from Explorer or by a launcher that
has exited), `win:<that pid>`, and the tree below it is what runs in it. Only consoles the helper can attach to
are kept, and a tab whose tree holds a Claude Code session belongs to that session. npm agents are recognised by
their package (`node …\node_modules\@openai\codex\…` is Codex), a generic script by its folder (`…\cursor-agent\versions\…\index.js`
is Cursor). An agent anywhere in a tab's foreground job wins over a wrapper (`headroom wrap codex`, `npx`). A name
several agents share (`agent`: Cursor and Grok) is resolved by the program file (`proc_pidpath`, `/proc/<pid>/exe`,
`QueryFullProcessImageName`). Agents not built in: config `agent_programs` `{"program": "Label"}`. PowerShell's `Set-Location` doesn't change the
process folder, so a PowerShell tab shows the folder it started in.

Background service and scripts on Windows: `windows\install-service.ps1` (Task Scheduler at sign-in, restart if
it stops; falls back to a Startup-folder shortcut), `windows\run-server.pyw` (no window, logs to
`%LOCALAPPDATA%\Hailback\hailback.log`), `windows\run-tunnel.ps1`, `bin\needs-mac.cmd` / `.ps1`.

## Fallbacks if console input proves unreliable

1. **Hailback owns the terminal:** start the agent in a pseudo-console (ConPTY) that Hailback controls, and show
   it in a window, instead of driving an existing Windows Terminal tab.
2. **WSL + tmux:** run agents inside WSL under tmux once the tmux backend exists (`tmux send-keys`,
   `capture-pane`); that backend would also serve Linux and macOS users who prefer tmux.

## Adding a backend

1. Set `TERMINAL` to the new backend's name when it's available (e.g. `"windows-console"` on Windows).
2. Give each `@terminal_action` function a branch (or move the macOS code into its own module and dispatch on
   `TERMINAL`).
3. CI already starts the server on Windows and Linux; add tests for the new backend's pieces that can run there.
4. Test on a real machine: typing a reply, answering a permission menu, Esc/Ctrl-C, opening and ending a tab.

## Terminal view

Chats Hailback started in tmux get a **Chat | Terminal** switch in the chat header. Terminal is a byte-exact
mirror of the pane, drawn by xterm.js in the page (served from `vendor/xterm/`, no CDN): colours, diffs, the
spinner, the input box and the mode line look the same as in `tmux attach`. What you type goes straight into
the pane, like the keyboard at the Mac.

In Terminal mode the message box is replaced by a floating mic / file button at the right of the terminal,
just above its input box (it moves up as Claude Code's input box grows, and never covers the cursor line). It types into the terminal without pressing Enter, through the same input path
as your keys: the mic types what you said (hold to talk, or tap to start and tap again to stop), the paperclip
uploads a file and types its path (quoted if it has spaces). Check it, then press Enter. If the view isn't
connected, the text goes to the message box in Chat instead, with a "Not typed" note. Chat mode is unchanged.

### How it works

- Each open view is one tmux client on its own pty: `tmux attach-session -t <session> -f ignore-size`. It
  isn't `read-only`, because tmux refuses `send-keys` for a session while a read-only client is attached.
  Nothing is ever written to the pty.
- The client runs with a private terminal type, `hailback-view` (`xterm-256color` without the alternate screen and
  without scrolling, compiled with `infocmp` and `tic` into `~/.config/hailback/terminfo`), so the view has scrollback. If `infocmp` or `tic` is missing it uses `xterm-256color` and has no scrollback.
- On open, the page gets the history above the screen (`capture-pane -e`, about 2000 lines), then the live bytes.
- Lines that leave the screen later come from tmux's history too (`tmuxctl.HistoryFeed`), not from what the client
  scrolls: for a synchronized update (`ESC [ ? 2026 h`, Claude Code's bigger repaints) or more than a screenful at
  once, tmux only repaints the screen and those lines would never reach the view. After output, at most four times a
  second, the server reads the end of the history and matches it with the last 40 lines it sent. Each new line goes
  out as ordinary `data`: written on a row inserted at the top, then scrolled off, so the views need no code for it.
  If the match fails (history cleared or rewrapped), the view's scrollback is cleared and filled again. A program
  on the alternate screen has no history, so nothing is read then.
- Typing is sent as raw bytes with `tmux send-keys -H`. Keys you type before the stream connects wait for it.

### Scrolling

The wheel (desktop) and a vertical drag (phone) scroll like they do in the real terminal. The server decides
per pane from tmux's flags (`#{alternate_on}`, `#{mouse_any_flag}`, `#{mouse_button_flag}`,
`#{mouse_standard_flag}`, `#{mouse_sgr_flag}`, `#{keypad_cursor_flag}`, read in one `display-message`):

- **mouse**: the program is on the alternate screen and tracks the mouse (Claude Code does, and scrolls its own
  conversation on wheel events). Mouse flags left on at a shell prompt (a program that crashed) don't count. Hailback sends wheel events into the pane at the cell under the pointer: SGR
  (`ESC [ < 64 ; col ; row M` up, `65` down) when `mouse_sgr_flag` is set, else the legacy X10 encoding.
- **keys**: the alternate screen without mouse tracking (a pager, an editor): Up / Down key presses
  (`ESC O A` / `ESC O B` in application cursor-key mode).
- **local**: the normal screen (a shell): nothing is sent, and the page scrolls its own scrollback.

The stream's `hello` carries the pane's mode, and a `mode` event follows when it changes (checked at most twice
a second, after output: the private terminal type shows no screen switch), so in **local** mode the wheel stays
in the page without asking the server. Pixel wheel deltas count one line per 40 px (about 3 per mouse notch); one POST per animation
frame, one in flight, at most 20 lines each, and lines still waiting 250 ms after the gesture's last move are
dropped (the lines of a request answered "local" are always scrolled in the page). A drag on a phone sends one line per cell height (drag down = earlier), with no momentum.
Clicks, motion and focus reports are still never passed on.

In **mouse** and **keys** mode the browser terminal shows exactly the live screen: xterm keeps no scrollback of
its own (`scrollback` 0, so what it had is dropped), stays at the bottom, and the terminal surface has
`touch-action: none`, with every touch move taken by the page's handler (none reach xterm's own touch
scrolling). Otherwise tmux's full-screen redraws and every resize (the phone keyboard, the key bar, rotation,
another device taking the size) pile stale copies of the screen into xterm's scrollback, and any scroll of its
viewport shows them over the live screen. Back in **local** mode (a pager or an agent quit) the scrollback is
5000 lines again and the view reconnects, which brings the shell's history back from tmux.
The wheel is never left to xterm while xterm itself is on its alternate screen (the xterm-256color fallback):
with no scrollback there, xterm would turn it into arrow keys, typed into the pane.
To check a pane: `tmux display -p -t <pane> '#{alternate_on} #{mouse_any_flag} #{mouse_sgr_flag}'`.

### Size

The most recently active app view (opened, typed in, or resized) sets the window's size, so the agent
re-wraps to fit your screen. When the last view of a window closes (you switch to Chat, the page is hidden, or
the server stops), Hailback unsets `window-size`, so tmux sizes the window from the attached terminals again
and the Mac tab goes back to its own size. Windows Hailback pinned are recorded in its state file and unpinned
at startup, in case it stopped uncleanly. To check: `tmux display -p '#{window_width}x#{window_height} #{window-size}'`.

### Endpoints

| Endpoint | Body / query | Answer |
|---|---|---|
| `GET /api/term/stream` | `sid`, `cols`, `rows` | Server-Sent Events: `hello` `{vid, cols, rows, mode}`, `history` (base64), `data` (base64, up to 64 KB each), `mode` `{mode}` when the scroll mode changes, `end` `{reason}`. Keep-alive comments every 15 s. 404 with a reason if the chat can't have the view, 429 when 8 views are open. |
| `POST /api/term/input` | `{sid, vid, data}` (base64 bytes) | `{ok}`; `{ok: false, error}` if the view is closed. |
| `POST /api/term/resize` | `{sid, vid, cols, rows}` | `{ok}`. Counts as activity: this view sets the size. |
| `POST /api/term/wheel` | `{sid, vid, dir: "up"\|"down", lines: 0-20, col, row}` (1-based cell, clamped to the pane) | `{ok, mode: "mouse"\|"keys"\|"local"}` (see Scrolling). `lines: 0` only asks the mode. Counts as activity, like input, only when it sends something (mouse / keys). |

The POSTs need the usual `X-Dash` header and the same access rules as `/api/send`.

### Limits

- tmux 3.2 or newer, on macOS or Linux (not Windows).
- Only tmux sessions Hailback started (names begin `hb-`) with one window and one pane. If a second
  window or pane appears, the view ends and you are back in Chat.
- At most 8 views open at once.
- Clicks and mouse motion aren't passed to the program (only the wheel is, see Scrolling), so use keys. On a
  phone, use the key bar.

### Related behaviour

- New chat's tmux pane runs `cd` into the folder itself. A tmux server started from a deleted directory
  ignores `-c`, which used to make the agent crash on start.
- An open chat follows the session id change when Claude Code finishes starting, instead of showing
  "This session is no longer running". A name, pin or queued message set during startup moves with it. A
  shell or Codex chat in which you start `claude` by hand keeps its own state and doesn't turn into the Claude chat.
- A page opened on the startup id (a reload or bookmark with the old `#s=`, or a notification sent during the
  trust menu) asks `GET /api/resolve?sid=<id>` once, opens the real chat and puts its id in the URL.
- Ending a New chat (End in the app) closes its tmux session and the Terminal tab New chat attached to it,
  instead of leaving the tab on "[Process completed]". Only tabs attached to that session are closed: the
  window when it's the only tab, otherwise that tab with Cmd-W (needs Accessibility, like New chat's Cmd-T).
- Every POST from the app carries `X-Hb-Req: req-<random>`. When a direct address doesn't answer in time the
  app retries on the page's own address with the same key, and the server answers the repeat with the first
  result instead of doing it again (a message typed once, not twice).
