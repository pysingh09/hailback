# Terminal view (tmux mirror) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A Chat | Terminal switch for chats Hailback started in tmux, where Terminal shows the pane byte-exact in xterm.js and typing goes straight into it.

**Architecture:** Per open Terminal view, the server attaches a read-only, size-ignoring tmux client inside a PTY and streams its bytes over Server-Sent Events; input goes back through `tmux send-keys -H`. Hailback sizes the window to the most recently active viewer and unpins it when the last viewer leaves, so the Mac's attached Terminal tab gets its size back.

**Tech Stack:** Python 3.9 standard library (`pty`, `fcntl`, `termios`, `select`, `subprocess`), tmux ≥ 3.2, `infocmp`/`tic`, xterm.js 5.5.0 (MIT, vendored), plain JS in `index.html`.

**Spec:** `docs/superpowers/specs/2026-12-07-terminal-mirror-design.md`

## Global Constraints

- Core stays standard-library-only and runs on Python 3.9 (`/usr/bin/python3` on macOS). Optional packages must be MIT-compatible.
- macOS and Linux only for the viewer (`pty`/`termios`); on Windows the endpoints return 404 and the switch is hidden.
- Only tmux sessions Hailback created (session name starts with `hb-`), one window, one pane. Never resize or change other tmux sessions.
- The emulator is served from this computer (`/vendor/xterm/...`); no CDN.
- Remote control rules unchanged: POSTs need `X-Dash: 1` and same-origin `Origin`; remote needs HTTPS and a paired device (the existing `_do_post` guard).
- Public repo: no personal paths, names or hosts in code, tests or docs; `python3 tools/check_private.py` and `--history` pass. No `Co-Authored-By` email in commit messages.
- UI copy is short and says "you". Four-space Python, `snake_case`; follow surrounding JS style.

## Review Focus

1. **A viewer vanishes without closing** (phone locks, Wi-Fi drops): the server notices within ~20 s (keep-alive write fails), reaps the tmux client and unpins the size if it was the last viewer. Test in Task 2.
2. **The chat ends while viewed** (agent exits and the session closes): the stream sends `end`, the tmux client is reaped, and the UI says the chat ended instead of freezing. Test in Task 2.
3. **Non-ASCII input and output** (é, ✓, emoji, multi-line paste): bytes go through unchanged in both directions, including multi-byte characters split across chunks. Test in Task 1.
4. **Two viewers, one leaves**: the size stays with the remaining viewer; only the last close unpins. Test in Task 2.
5. **Not allowed to control**: unauthenticated GET stream → 403; POST input without `X-Dash` → 403. Test in Task 2.

---

### Task 1: tmux viewer primitives (`tmuxctl.py`)

**Files:**
- Modify: `tmuxctl.py` (add functions below; `new_session` turns the status line off for `hb-` sessions)
- Create: `tools/test_term_mirror.py`
- Modify: `.github/workflows/checks.yml` (run the new test next to each `test_tmux.py` step: Linux and macOS jobs)

**Interfaces:**
- Produces (all in `tmuxctl.py`):
  - `viewer_supported() -> bool`: tmux installed, version ≥ 3.2 (`tmux -V`), and `pty` importable (not Windows).
  - `ensure_terminfo(folder: str) -> str`: compile `hailback` = `infocmp -x xterm-256color` minus `smcup`/`rmcup` into `folder` with `tic -x -o folder`, once; returns the TERMINFO folder, or `""` if `infocmp`/`tic` fail.
  - `history(tty: str, lines: int = 2000) -> str`: `capture-pane -e -p -J -S -<lines> -E -1` for the pane (scrollback above the screen, with colours); `""` if none.
  - `send_bytes(tty: str, data: bytes) -> bool`: `send-keys -t <pane_id> -H <hex bytes…>` (chunks of ≤ 512 bytes per call).
  - `resize(tty: str, cols: int, rows: int) -> bool`: `resize-window -t <pane_id> -x cols -y rows` (clamp 20–500 cols, 5–200 rows).
  - `unpin(tty: str) -> bool`: `set-option -wu -t <pane_id> window-size`.
  - `window_shape(tty: str) -> tuple[int, int]`: `(windows in session, panes in window)` via `#{session_windows}` and `#{window_panes}`.
  - `class Viewer`: `Viewer.open(tty, cols, rows, terminfo="") -> Viewer | None` (`pty.fork`; child sets `TERM=hailback` and `TERMINFO` when `terminfo` is given, else `TERM=xterm-256color`; execs `tmux attach-session -t <session> -f read-only,ignore-size`; parent sets `TIOCSWINSZ`); `.read(timeout: float) -> bytes | None` (`None` = the client exited); `.set_size(cols, rows)` (`TIOCSWINSZ` + `SIGWINCH`); `.close()` (SIGTERM, then `waitpid`; idempotent); `.pid`, `.tty` attributes.

- [ ] **Step 1: Write the failing test** `tools/test_term_mirror.py`, same frame as `tools/test_tmux.py` (private `TMUX_TMPDIR`, skip with `print("tmux not installed: skipped"); sys.exit(0)` when `not tmuxctl.viewer_supported()`). Assertions:

```python
tty = tmuxctl.new_session("hb-term-test", work, "")          # hb- session: status line off
assert tmuxctl._run("show-options", "-v", "-t", "hb-term-test", "status").stdout.strip() == "off"
tmuxctl.send_bytes(tty, b"for i in $(seq 1 80); do printf '\\033[32mrow %d\\033[0m\\n' $i; done\r")
ti = tmuxctl.ensure_terminfo(tempfile.mkdtemp())
assert ti and os.path.exists(ti)
v = tmuxctl.Viewer.open(tty, 90, 24, ti)
out = read_until(v, b"row 80", 5)                              # helper: loop v.read(0.2)
assert b"\x1b[32m" in out or b"\x1b[0;32m" in out              # real colours
assert b"\x1b[?1049h" not in out                               # no alternate screen
assert "row 1" in tmuxctl.plain(tmuxctl.history(tty))          # scrolled-off rows are in history
tmuxctl.resize(tty, 60, 20)
assert tmuxctl.pane(tty) and (lambda p: (p["cols"], p["rows"]))(tmuxctl.panes(max_age=0)[tty]) == (60, 20)
v.set_size(40, 50)                                             # a phone-sized viewer must not resize the window
time.sleep(0.5); assert tmuxctl.panes(max_age=0)[tty]["cols"] == 60
tmuxctl.unpin(tty)
assert "manual" not in tmuxctl._run("show-options", "-wv", "-t", tmuxctl.pane(tty)["id"], "window-size").stdout
tmuxctl.send_bytes(tty, "printf 'é✓🙂\\n'\r".encode())          # non-ASCII both ways
time.sleep(1); assert "é✓🙂" in tmuxctl.plain(tmuxctl.capture(tty, ansi=False))
assert tmuxctl.window_shape(tty) == (1, 1)
v.close(); time.sleep(0.3)
assert tmuxctl._run("list-clients").stdout.strip() == ""      # nothing left behind
print("terminal mirror primitives: ok")
```

- [ ] **Step 2: Run it to see it fail**
Run: `python3 tools/test_term_mirror.py`
Expected: FAIL with `AttributeError: module 'tmuxctl' has no attribute 'viewer_supported'`

- [ ] **Step 3: Implement the functions and `Viewer` in `tmuxctl.py`** with the signatures above; in `new_session`, after a successful start of an `hb-` session run `set-option -t <name> status off`.

- [ ] **Step 4: Run it to see it pass**, also with the system Python
Run: `python3 tools/test_term_mirror.py && /usr/bin/python3 tools/test_term_mirror.py && python3 tools/test_tmux.py`
Expected: `terminal mirror primitives: ok` twice, then `ALL OK`

- [ ] **Step 5: Add the CI steps, run ruff and the privacy check, commit**
Run: `ruff check --select E9,F63,F7,F82,F401,F811,F841 . && python3 tools/check_private.py`
```bash
git add tmuxctl.py tools/test_term_mirror.py .github/workflows/checks.yml
git commit -m "tmux viewer primitives for the Terminal view"
```

---

### Task 2: Server: viewers, sizing and the three endpoints (`server.py`)

**Files:**
- Modify: `server.py` (new "Terminal view" section near the tmux actions; routes in `do_GET` and `_do_post`; startup cleanup in `__main__`; `term` flag in each session of `/api/sessions`)
- Modify: `tools/test_term_mirror.py` (append an HTTP part)

**Interfaces:**
- Consumes: everything Task 1 produces.
- Produces:
  - `term_eligible(s: dict) -> str`: `""` if session `s` can have the Terminal view, else a short reason. Eligible = `tmuxctl.viewer_supported()`, tty is a tmux pane, pane's session name starts with `hb-`, `window_shape == (1, 1)`.
  - Session dicts from `sessions()` gain `"term": bool` (= `term_eligible(s) == ""`).
  - `GET /api/term/stream?sid=<sid>&cols=<n>&rows=<n>` → `text/event-stream`, events in this order: `hello` `{"vid": str, "cols": n, "rows": n}`; `history` (base64 of `tmuxctl.history`); then `data` (base64 chunks, coalesced ~16 ms, ≤ 64 KB); `end` `{"reason": str}` when the client exits or the session stops being eligible. Keep-alive comment `: k` every 15 s. 404 JSON `{"error": reason}` if not eligible; 429 if 8 viewers are open.
  - `POST /api/term/input` `{"sid", "vid", "data": base64}` → `{"ok": bool, "error"?}`; marks `vid` active (resizes to it if it isn't the current size owner).
  - `POST /api/term/resize` `{"sid", "vid", "cols", "rows"}` → `{"ok": bool}`; updates that viewer's size and, if it is the most recently active, the window.
  - Viewer registry: `TERM_VIEWERS: dict[str, dict]` vid → `{"tty", "viewer", "cols", "rows", "active": float}`, guarded by a lock. Size owner per tty = viewer with the highest `active`. When the last viewer of a tty closes: `tmuxctl.unpin(tty)` and remove the pane id from state `term_pinned`. On every resize: add the pane id to `term_pinned`. At startup (not `--test`): `unpin` every pane id in `term_pinned` that still exists, then clear it.

- [ ] **Step 1: Write the failing HTTP part** in `tools/test_term_mirror.py`: run `server.H` in a `ThreadingHTTPServer` on a free 127.0.0.1 port in a thread (point `server.STATE_FILE` at a temp file), make the Task 1 session visible to `server.sessions()` by tracking its tty the same way New chat does (`_after_open`-style state entry) or by monkeypatching `server.sessions` to return `[{"session_id": SID, "tty": tty, "agent": "shell", "state": "idle"}]`. Read SSE with `http.client` line by line. Assertions:

```python
r = get(f"/api/term/stream?sid={SID}&cols=80&rows=24")       # with the local auth the app uses
ev = events(r)                                                # generator of (name, data)
name, hello = next(ev); assert name == "hello" and json.loads(hello)["cols"] == 80
name, hist = next(ev); assert name == "history"
assert b"row 1" in base64.b64decode(hist)                     # rows scrolled off in Task 1's part
assert wait_data(ev, b"\x1b[")                                # live bytes with escape codes
vid = json.loads(hello)["vid"]
assert post("/api/term/input", {"sid": SID, "vid": vid, "data": b64(b"echo hi-from-test\r")})["ok"]
assert wait_data(ev, b"hi-from-test")
assert post_raw("/api/term/input", {"sid": SID, "vid": vid, "data": b64(b"x")}, xdash=False).status == 403  # Review Focus 5
assert raw_get_unauthenticated(f"/api/term/stream?sid={SID}").status == 403             # Review Focus 5
# two viewers: B newer sets the size; B leaves -> A's size; A leaves -> unpinned (Review Focus 4)
rb = get(f"/api/term/stream?sid={SID}&cols=50&rows=20"); evb = events(rb); next(evb)
assert pane_size(tty) == (50, 20)
rb.close(); wait_until(lambda: pane_size(tty) == (80, 24), 25)
post("/api/term/resize", {"sid": SID, "vid": vid, "cols": 70, "rows": 22}); assert pane_size(tty) == (70, 22)
sock_of(r).shutdown(socket.SHUT_RDWR)                          # vanish without closing (Review Focus 1)
wait_until(lambda: window_size_option(tty) != "manual" and clients() == "", 25)
r2 = get(f"/api/term/stream?sid={SID}&cols=80&rows=24"); ev2 = events(r2); next(ev2)
tmuxctl.kill(tty)                                              # chat ends while viewed (Review Focus 2)
assert any(n == "end" for n, _ in take(ev2, 50, timeout=10))
print("terminal view endpoints: ok")
```

- [ ] **Step 2: Run it to see it fail**
Run: `python3 tools/test_term_mirror.py`
Expected: primitives ok, then FAIL on the stream request with status 404 (`not found`)

- [ ] **Step 3: Implement `term_eligible`, the registry, the SSE handler and the two POST routes in `server.py`.** The stream handler writes its own headers (`send_response(200)`, `Content-Type: text/event-stream`, `Cache-Control: no-store`, `X-Accel-Buffering: no`), logs the request like `_send` does, and loops `viewer.read(0.25)`; a write error (`BrokenPipeError`, `ConnectionResetError`, `OSError`) ends the loop. Every exit path goes through one `term_close(vid)` (closes the viewer, removes it, re-sizes to the next owner or unpins). The terminfo folder is `~/.config/hailback/terminfo`. The POST routes sit after the existing `_do_post` guard, so its access rules apply unchanged. Add the startup cleanup and the `term` flag.

- [ ] **Step 4: Run all checks**
Run: `python3 tools/test_term_mirror.py && /usr/bin/python3 tools/test_term_mirror.py && python3 tools/test_access.py && python3 tools/test_tmux.py && ./tools/smoke_test.sh`
Expected: `terminal view endpoints: ok` (twice), `HTTP pairing, control and revocation passed`, `ALL OK`, `smoke test passed`

- [ ] **Step 5: Ruff, privacy check, commit**
```bash
git add server.py tools/test_term_mirror.py
git commit -m "Terminal view endpoints: stream a tmux client, type with send-keys, size to the active viewer"
```

---

### Task 3: Browser: Chat | Terminal switch with xterm.js (`index.html`, `sw.js`, `vendor/`)

**Files:**
- Create: `vendor/xterm/xterm.js`, `vendor/xterm/xterm.css`, `vendor/xterm/LICENSE` from `@xterm/xterm@5.5.0` (`npm pack @xterm/xterm@5.5.0` in a scratch folder; copy `lib/xterm.js`, `css/xterm.css`, `LICENSE`)
- Modify: `server.py` `do_GET` static map: serve `/vendor/xterm/xterm.js` (`application/javascript`) and `/vendor/xterm/xterm.css` (`text/css`), `cache="public, max-age=86400"`
- Modify: `sw.js` (bump `SHELL` to `shell-v86`; runtime-cache the two vendor files; not in the install list)
- Modify: `index.html` (switch, terminal view, key bar, CSS)
- Modify: `tools/check_private.py` only if the vendored files trip it (skip `vendor/` by path)

**Interfaces:**
- Consumes: `s.term` on sessions; the three endpoints and SSE events from Task 2.
- Produces (in `index.html`): `termView.open(sid)`, `termView.close()`, `termView.isOpen()`; `localStorage` key `chatmode` = `"chat"` | `"terminal"`.

- [ ] **Step 1: Vendor xterm.js and serve it**
Run: `curl -s -o /dev/null -w "%{http_code} %{content_type}\n" http://127.0.0.1:7790/vendor/xterm/xterm.js` (test server `python3 server.py 7790 --test`)
Expected: `200 application/javascript`

- [ ] **Step 2: Build the view in `index.html`.**
  - Header: a two-button segmented switch **Chat | Terminal** next to `#r-full`, shown only when `findS(readingSid)?.term`. Choice stored in `chatmode`, applied to every tmux chat you open.
  - Terminal mode: hide `#thread` and the live strip; show `#termbox` (fills the thread area) with an xterm `Terminal({ convertEol:false, scrollback:5000, fontFamily: <the page's monospace stack>, cursorBlink:true })`. Load `/vendor/xterm/xterm.css` + `.js` lazily on first open; if loading fails, stay in Chat and show "Terminal view couldn't load" in the existing note area.
  - Size: measure a cell (render one char in the terminal font), `cols = floor(width / cellW)`, `rows = floor(height / cellH)`, minimum font size 11 px on phones; open `new EventSource(/api/term/stream?sid&cols&rows)`. On `hello` keep `vid`; on `history` write the decoded bytes then `\r\n`; on `data` write decoded bytes (`Uint8Array`, so split UTF-8 sequences are handled by xterm); on `end` close the stream; if the reason is that the chat ended, write a dim "· chat ended" line; for any other reason (e.g. the session gained a second pane) switch back to Chat and show the reason in the note area.
  - Input: `term.onData` and `term.onBinary` → buffer, flush once per animation frame to `/api/term/input` via `postJSON` with base64 of the UTF-8 bytes.
  - Resize: a `ResizeObserver` on `#termbox` → recompute; if changed, `term.resize(cols, rows)` and POST `/api/term/resize` (debounced 150 ms). Focus or tap on the terminal also POSTs resize (marks this device active).
  - Page hidden (`visibilitychange`), chat switched, or switch back to Chat → `termView.close()` (closes the EventSource). Shown again → reopen.
  - The message box stays below (decision 5). Key bar (Esc, Tab, ⇧Tab, ↑, ↓, ←, →, ^C, ⏎) shown only on touch devices while the terminal has focus; each button sends the matching bytes (`\x1b`, `\t`, `\x1b[Z`, `\x1b[A`, `\x1b[B`, `\x1b[D`, `\x1b[C`, `\x03`, `\r`) through the same input path.

- [ ] **Step 3: Syntax check**
Run: `python3 tools/check_web.py`
Expected: `checked 3 scripts, 0 with errors`

- [ ] **Step 4: Check it in the browser** (test server on 7790, a New chat started in tmux): open the chat, switch to Terminal at 1400×900 and at 390×844; take screenshots; type `echo ok` + Enter in the terminal and see it run; tap the key bar's ↑ at phone size; switch back to Chat and confirm `tmux list-clients` shows no Hailback viewer and `window-size` is unset.
Expected: colours and Claude Code's input box visible; typed text appears in the pane; no viewer left after switching back.

- [ ] **Step 5: Privacy check, commit**
```bash
git add vendor/xterm index.html sw.js server.py tools/check_private.py
git commit -m "Chat | Terminal switch: the real tmux screen in xterm.js, typing straight into the pane"
```

---

### Task 4: Live QA against the real terminal, docs

**Files:**
- Modify: `qa/regression.md` (two checks: Terminal view matches `tmux attach` side by side; Mac tab gets its size back after the phone leaves)
- Modify: `docs/TERMINAL.md` (a "Terminal view" section: attach command, sizing rule, terminfo entry, endpoints)
- Modify: `README.md` (one line under *See what the terminal sees*)

- [ ] **Step 1: Side-by-side QA.** A Claude Code New chat (tmux, with its Terminal.app tab attached). Ask for a task with a diff, a to-do list and a `/diff` panel. Screenshot the Terminal.app window (`screencapture -l <window id>`) and the app's Terminal view at the same moment, desktop width, then phone width (Playwright 390×844).
Expected: same text, colours, panels, spinner and input box (wrapped to the phone's width on the phone).

- [ ] **Step 2: Size return.** While viewing at phone width, the Mac tab shows the narrow layout; close the app tab.
Expected: within 20 s the Mac tab is back to its full width (`tmux display -p '#{window_width}'` equals the Terminal window's columns).

- [ ] **Step 3: Answer a permission menu from the Terminal view** with ↓ and ⏎ from the key bar.
Expected: the agent continues; the chat view shows the step.

- [ ] **Step 4: Write the docs and regression lines; run the full CI suite locally**
Run: every command in `.github/workflows/checks.yml` for the Python and macOS jobs, plus `python3 tools/check_private.py --history`
Expected: all pass

- [ ] **Step 5: Commit**
```bash
git add qa/regression.md docs/TERMINAL.md README.md
git commit -m "Terminal view: QA checks and docs"
```
