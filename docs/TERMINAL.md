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
