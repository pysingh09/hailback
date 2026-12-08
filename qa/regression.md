# QA regression checks

Run every check on each QA pass, in a real browser against a test copy (`python3 server.py 7790 --test`)
plus a throwaway agent chat (for example `tmux new -s hbqa`, then `claude` in a scratch folder).
The test copy has push and the message queue off; test those against the main copy.
POSTs need the header `X-Dash: 1` (and a same-origin `Origin`), as the app sends.

## Core checks

1. All automated checks pass (see `.github/workflows/checks.yml`): `check_private.py`, `compileall`, ruff, `test_*.py`, `check_web.py`, `smoke_test.sh`.
2. `/api/sessions` lists the same chats as the real Terminal tabs and tmux sessions.
3. A Claude Code menu (folder trust, permission prompt) shows as state `approval` with the right options; choosing one (`/api/screen-choose`, `/api/key`) answers it in the tab.
4. A reply (`/api/send`) reaches the right tab; the state goes Working → Needs approval → Idle (`done`).
5. Approving a Bash permission runs the command (check its side effect, e.g. a file written).
6. A message queued while the agent works is delivered and answered.
7. The conversation view shows the prompt, each tool step with command/output, and the reply; `/api/screen` returns the live pane.
8. Desktop (1400×900) and phone (390×844) layouts render with no console errors.
9. The Terminal view matches `tmux attach` side by side, on desktop and at phone width (390×844): text, colours, diff, spinner, input box and mode line. Typing in it answers a menu (↓, Enter).
10. After leaving the Terminal view (switch to Chat, close the page, or stop the server) the window goes back to the Mac tab's size: `tmux display -p '#{window_width}x#{window_height} #{window-size}'` shows the tab's size and `latest`.
11. In the Terminal view, scroll a Claude Code chat with the wheel (desktop) and a vertical drag (390×844): its conversation scrolls back to earlier lines and nothing is typed into its input box. A plain Terminal chat still scrolls its own scrollback.

## Bugs found by QA (re-test each one)

- 2026-12-07: a message typed into a busy Claude Code chat (queued from Hailback, or typed mid-turn in the terminal) is missing from the conversation view. Claude Code stores it as an `attachment` of type `queued_command`, which the transcript reader ignored. Fixed 2026-12-07 (automated: `tools/test_queued_prompt.py`). Re-test live: queue a message while Claude Code runs a tool, then check a "You" bubble with that text appears.
- 2026-12-07: New chat in tmux, with the tmux server started in a directory that was later deleted, crashed the agent: tmux ignores `-c` then. Fixed 2026-12-07 with an explicit `cd` (automated: `tools/test_tmux.py`). Re-test: start New chat after deleting the folder the tmux server started in; the agent starts in the chosen folder.
- 2026-12-07: the open chat showed "This session is no longer running" when Claude Code finished starting and its session id changed. Fixed 2026-12-07 (automated: `tools/test_session_handoff.py`). Re-test: New chat in an untrusted folder, answer the trust menu from the app; the open chat stays open.
- 2026-12-07: keys typed in the Terminal view before its stream connected were dropped. Fixed 2026-12-07. Re-test: open the Terminal view and type at once; the keys arrive.
- 2026-12-07: opening a New chat by its startup (stand-in) id (a reload or bookmark with the old `#s=`, or a push sent during the trust menu) showed "This session is no longer running". Fixed 2026-12-07: the page asks `GET /api/resolve` (automated: `tools/test_session_handoff.py`). Re-test: New chat in an untrusted folder, note its id in `/api/sessions`, answer the trust menu, then load `/#s=<that id>`; the real chat opens and the URL shows its new id.
- 2026-12-07: the wheel and a drag didn't scroll a Claude Code chat in the Terminal view: Claude Code runs on the alternate screen with mouse tracking on (no tmux scrollback) and scrolls on wheel events, which the view never passed on. Fixed 2026-12-07: `POST /api/term/wheel` sends wheel events, arrow keys or nothing, decided by the pane's modes (automated: `tools/test_term_mirror.py`). Re-test: have Claude Code print 120 numbered lines, then wheel up (desktop) and drag down (phone) in the Terminal view; earlier numbers show and its input box stays empty.
- 2026-12-07: after dragging in a Claude Code chat's Terminal view on a phone, the screen showed stale frames: the same block of output two or three times and lines drawn over each other. xterm kept its own scrollback while Claude Code owned the screen, and every resize (keyboard, key bar, rotation, another device taking the size) pushed a copy of the screen into it (scrollHeight 767 → 1521 px after six resizes); any scroll of xterm's viewport (its touch handler below the drag threshold, iOS native scrolling) then showed those copies. Fixed 2026-12-07: while the pane is in "mouse" or "keys" mode xterm has no scrollback, stays pinned and the terminal takes no native touch scrolling; the mode comes in the stream's `hello` and a `mode` event when it changes, and a return to the shell reloads its history (automated: `tools/test_term_mirror.py`). Re-test: in a Claude Code chat with a long answer, at 390×844 open the keyboard and close it a few times, then drag up and down many times; the screen matches `tmux capture-pane -p` and `.xterm-viewport` scrollHeight equals its clientHeight. A shell chat still scrolls its own history.
- 2026-12-07: in Terminal mode the mic / file floater covered the right end of a tall Claude Code input box. Fixed 2026-12-07: it sits just above the box's top edge. Re-test: type a long message that wraps to 4+ lines (no Enter) at 1400×900 and 390×844; the buttons stay above the box.
- 2026-12-07: one message sent from the phone was typed into Claude Code three times: the app gave a direct address 4 s, then resent the same POST on its own address while the first (a ~5 s send) was still typing. Fixed 2026-12-07: POSTs carry an `X-Hb-Req` key and a repeat is answered, not redone (automated: `tools/test_post_idempotency.py`). Re-test: from a phone on the same Wi-Fi with a direct address, send a message to a busy chat; it appears once.
- 2026-12-07: ending a New chat left its Terminal tab on "[Process completed]". Fixed 2026-12-07: ending closes the tabs attached to that tmux session. Re-test: New chat, then End; its Terminal tab closes and other tabs stay.
- 2026-12-07: after Hailback was restarted by launchd (minimal PATH), New chat's pane said `command not found: headroom` / `claude`. Fixed 2026-12-07: the pane is your login shell (from the user database) and the agent command is typed into it, like a new Terminal tab. Re-test: `launchctl kickstart -k` the service, then New chat with Claude Code; it starts.
- 2026-12-08: running `tools/test_term_mirror.py` from inside a tmux pane killed every tmux chat: `$TMUX` beats `TMUX_TMPDIR`, so the test's `kill-server` hit the real server. Fixed 2026-12-08: `test_term_mirror.py` and `test_tmux.py` clear `$TMUX` first. Re-test: run both from a chat started with New chat; the chat survives.
- 2026-12-08: in the Mac app, New chat and End brought Terminal.app to the front for a moment. Fixed 2026-12-08: the app asks for no Terminal tab (`terminal_tab: false`), and End leaves out Hailback's own viewers when closing tabs. Re-test: New chat, then End, in the Mac app; Terminal stays in the background.
- 2026-12-08: Claude Code's "auto" theme chose dark in the Mac app's light theme, giving pale grey and blue text: tmux asks its client for the background (OSC 11) and the watch-only viewer never answered. Fixed 2026-12-08: the app sends its colours with `/api/term/stream` (`fg`, `bg`) and the viewer answers tmux (automated: `tools/test_term_mirror.py`). Re-test: in the app (light mode), New chat Claude Code; its status line "auto mode on" is brown (`38;5;137` in `tmux capture-pane -e`), not yellow (`220`).

## Known gaps (not bugs fixed)

- New chat once reported "shown in Terminal" with no Terminal tab attached (not reproduced yet).
