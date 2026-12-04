# Terminal backends

Hailback drives the terminal app to type replies, press keys, read the screen and open or close tabs.
Every function that does this is marked `@terminal_action` in `server.py` (see `TERMINAL_ACTIONS`). Together
they are the interface a terminal backend has to provide.

Today the only backend is **macOS Terminal.app** (`TERMINAL = "macos-terminal"`), using AppleScript and System
Events. On other systems `TERMINAL` is `None`: the dashboard still runs (sessions from transcripts, status,
push notifications, history), and each action returns its normal failure with a clear "isn't available on this
system yet" message. Settings → About → Terminal control shows which backend is active.

Windows support is tracked in [issue #1](https://github.com/pysingh09/hailback/issues/1).

## The interface

| Action (`server.py`) | What it does | macOS Terminal (today) | Windows (proposed, untested) |
|---|---|---|---|
| `terminal_tabs()` | tty → tab title for every open tab | AppleScript over Terminal windows/tabs | `psutil` process tree + console window titles |
| `focus_tab(tty)` | bring a tab to the front | AppleScript `set selected` | Windows Terminal / console window activation |
| `send_text(tty, text)` | type a message and press Enter | `do script … in tab` (+ a second Enter) | console input functions (`WriteConsoleInput`) on the agent's console |
| `_type_in_tab(tty, text)` | type text + Enter (works while locked) | `do script` | same as above |
| `press_key(sid, n)` | answer a menu by option number | `do script` with the digit | console input |
| `press_keys(sid, key)` | real key presses (arrows, Esc, Tab…) | System Events (needs unlocked Mac + Accessibility) | console input (virtual key events) |
| `screen_choose(sid, i)` | pick option *i* of an on-screen menu | arrows via System Events, then Enter | console input |
| `mac_locked()` | can keys be pressed right now? | `CGSSessionScreenIsLocked` from `ioreg` | not needed for console input → `False` |
| `system_new_tab(cmd)` | open a new tab, run a command | Cmd-T via System Events, else a new window | `wt.exe new-tab -d <folder> <cmd>` |
| `new_session(path, prompt, agent)` | start an agent in a new tab | uses `system_new_tab` + `send_text` | same, via the Windows versions |
| `stop(sid)` | stop the current step (Esc for Claude Code) | Esc via System Events | console input: Esc |
| `interrupt(sid)` | Ctrl-C the foreground program | SIGINT to the tab's foreground process group | `GenerateConsoleCtrlEvent` |
| `end_session(sid)` | end an agent and close its tab | SIGTERM, then AppleScript closes the tab | `psutil` terminate, then close the tab |

Reading the screen (`providers.screen_text`, Terminal `contents`/`history`) is the matching read side: on
Windows, `ReadConsoleOutputCharacter` on the agent's console.

Session discovery outside Claude Code (`providers.other_tabs`) uses `ps` and `lsof` today; a Windows backend
should use `psutil` for processes, working folders and names (`pwsh.exe` → `pwsh`; PowerShell and cmd are
already in `providers.SHELLS`).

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
