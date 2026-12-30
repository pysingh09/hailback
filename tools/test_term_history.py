"""Terminal view: what the stream sends leaves the view's scrollback equal to the pane's own history, whatever way the
program draws (one update at a time, synchronized updates like Claude Code's, more than a screenful at once).
The stream's bytes are replayed into a second tmux pane, a real terminal with its own scrollback.
Runs where tmux >= 3.2 is installed; skipped otherwise. Uses its own tmux server."""
import base64, http.client, os, re, sys, tempfile, threading, time
from unittest.mock import patch

os.environ["TMUX_TMPDIR"] = tempfile.mkdtemp()  # a private tmux server, not the user's
os.environ.pop("TMUX", None)
sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
import tmuxctl  # noqa: E402

# ---- the parts that need no tmux ----
for whole in (b"", b"abc", b"\x1b[31mred\x1b[0m", "é✓🙂".encode(), b"\x1b]8;;http://x\x1b\\", b"\x1b]0;t\x07", b"\x1b7"):
    assert tmuxctl.ends_clean(whole), whole
for cut in (b"\x1b", b"a\x1b[", b"\x1b[38;5", b"\x1b]8;;http://x", b"\x1b]8;;http://x\x1b", "é".encode()[:1], "🙂".encode()[:3]):
    assert not tmuxctl.ends_clean(cut), cut
assert tmuxctl._own_styles(["\x1b[1ma", "b\x1b[31m", "c\x1b[0md", "e"]) == \
    ["\x1b[1ma", "\x1b[1mb\x1b[31m", "\x1b[1m\x1b[31mc\x1b[0md", "e"]
many = tmuxctl._own_styles(["\x1b[38;5;9mx\x1b[39m\x1b[48:2::1:2:3m", "\x1b[7;32mx\x1b[27m"] * 500)  # only what is still on
assert many[-1].startswith("\x1b[48:2::1:2:3m\x1b[7;32m") and max(map(len, many)) < 60, many[-1]

if not tmuxctl.viewer_supported():
    print("tmux not installed: skipped")
    sys.exit(0)
home = tempfile.mkdtemp()
with patch.dict(os.environ, {"HOME": home, "USERPROFILE": home, "DASH_CONFIG": os.devnull}):
    import server  # noqa: E402
server.STATE_FILE = os.path.join(home, "state.json")
server.TERM_DIR = os.path.join(home, "terminfo")

COLS, ROWS = 90, 24
# Like Claude Code: a few rows at the bottom are erased, then the new lines and those rows are drawn again.
PROGRAM = r"""
import sys, time
kind, bursts, go = sys.argv[1], [int(x) for x in sys.argv[2].split(",")], sys.argv[3]
import os
foot = "----\r\n> \r\n  auto mode"
sys.stdout.write("\x1b[2J\x1b[3J\x1b[HREADY\r\n" + foot); sys.stdout.flush()
while not os.path.exists(go): time.sleep(0.05)
n = 0
for b in bursts:
    out = "\x1b[2A\r\x1b[J"
    if b < 0: out, b = "\x1b[2J\x1b[3J\x1b[H", -b   # starts again on an empty screen, history cleared
    for _ in range(b):
        n += 1
        out += f"\x1b[3{n % 7 + 1}mLINE{n:05d}\x1b[0m \u2502 caf\u00e9 \u2713\r\n" if n % 5 else "\r\n"
    out += foot
    sys.stdout.write("\x1b[?2026h" + out + "\x1b[?2026l" if kind == "sync" else out); sys.stdout.flush()
    time.sleep(0.12)
sys.stdout.write("\x1b[2A\r\x1b[JDONE\r\n" + foot); sys.stdout.flush()
time.sleep(600)
"""
prog = os.path.join(home, "prog.py")
with open(prog, "w", encoding="utf-8") as f:
    f.write(PROGRAM)


def lines_of(tty_or_id, *extra):
    r = tmuxctl._run("capture-pane", "-p", "-t", tty_or_id, *extra)
    return [x.rstrip() for x in r.stdout.split("\n")[:-1]]


def history_of(pid, ansi=False):
    n = int(tmuxctl._run("display-message", "-p", "-t", pid, "#{history_size}").stdout)
    return lines_of(pid, "-S", "-", "-E", "-1", *(["-e"] if ansi else [])) if n else []


def check(name, kind, bursts, limit=2000):
    if name not in os.environ.get("ONLY", name).split(","):  # ONLY=sync,limit runs just those
        return
    go = os.path.join(home, name + ".go")
    tmuxctl._run("set-option", "-g", "history-limit", str(limit))
    tty = tmuxctl.new_session("hb-" + name, home, "", cols=COLS, rows=ROWS)
    pid = tmuxctl.panes(max_age=0)[tty]["id"]
    tmuxctl._run("respawn-pane", "-k", "-t", pid, f"exec '{sys.executable}' '{prog}' {kind} {bursts} '{go}'")
    end = time.time() + 15
    while "READY" not in "".join(lines_of(pid)) and time.time() < end:
        time.sleep(0.05)
    tty = tmuxctl._run("display-message", "-p", "-t", pid, "#{pane_tty}").stdout.strip()
    tmuxctl.panes(max_age=0)
    server.sessions = lambda max_age=1.0: [{"session_id": name, "tty": tty, "agent": "shell", "state": "idle"}]
    c = http.client.HTTPConnection("127.0.0.1", PORT, timeout=20)
    c.request("GET", f"/api/term/stream?sid={name}&cols={COLS}&rows={ROWS}")
    r = c.getresponse()
    assert r.status == 200, r.status
    got, ev, done, end = b"", "", 0.0, time.time() + 40
    while time.time() < end and not (done and time.time() > done):  # a moment more after DONE is on the screen
        line = r.readline().decode().rstrip("\r\n")
        if line.startswith("event: "):
            ev = line[7:]
        elif line.startswith("data: ") and ev in ("history", "data"):
            got += base64.b64decode(line[6:]) + (b"\r\n" * ROWS if ev == "history" and line[6:] else b"")  # like the views
            if ev == "data" and not os.path.exists(go):
                open(go, "w").close()
            if b"DONE" in got and not done:
                done = time.time() + 1.5
                tmuxctl._run("send-keys", "-t", pid, "x")  # echoed: something to read once the wait is over
                threading.Timer(1.7, lambda: tmuxctl._run("send-keys", "-t", pid, "y")).start()
    assert done, f"{name}: the program's last line never arrived"
    want, want_screen = history_of(pid), lines_of(pid)
    want_ansi = history_of(pid, ansi=True)
    c.close(); r.close()
    # replay into a fresh terminal of the same size
    raw = os.path.join(home, name + ".raw")
    with open(raw, "wb") as f:
        f.write(got)
    tmuxctl._run("set-option", "-g", "history-limit", "5000")
    v = tmuxctl._run("new-session", "-d", "-s", "view-" + name, "-x", str(COLS), "-y", str(ROWS), "-P", "-F", "#{pane_id}",
                     f"stty raw -echo; cat '{raw}'; touch '{raw}.shown'; sleep 600").stdout.strip()
    tmuxctl._run("set-option", "-t", "view-" + name, "status", "off")
    end = time.time() + 10
    while not os.path.exists(raw + ".shown") and time.time() < end:
        time.sleep(0.05)
    time.sleep(0.5)
    have = history_of(v)
    blank = 0
    while blank < len(have) and not have[blank] and (not want or want[0]):
        blank += 1
    have = have[blank:]
    kept = have[-len(want):] if want else have  # at tmux's limit the view may keep older lines than tmux does
    assert kept == want, (f"{name}: scrollback has {len(have)} lines, the pane {len(want)}; missing "
                          f"{sorted(set(want) - set(have))[:5]}")
    if limit == 2000:
        assert len(have) == len(want), f"{name}: {len(have) - len(want)} lines too many"
        color = lambda ls: [re.findall(r"\x1b\[3(\d)mLINE(\d+)", x) for x in ls]  # noqa: E731
        assert color(history_of(v, ansi=True)[blank:]) == color(want_ansi), f"{name}: colours differ"
    assert [x.replace("x", "").replace("y", "") for x in lines_of(v)] == \
        [x.replace("x", "").replace("y", "") for x in want_screen], f"{name}: the screen differs"
    print(f"  {name}: {len(want)} lines, all there once")
    tmuxctl._run("kill-session", "-t", "hb-" + name)
    tmuxctl._run("kill-session", "-t", "view-" + name)


httpd = None
try:
    tmuxctl._run("new-session", "-d", "-s", "keep", "sleep 600")
    # tmux as the replaying terminal would copy a cleared screen into its scrollback; xterm.js and SwiftTerm don't
    tmuxctl._run("set-option", "-gw", "scroll-on-clear", "off")
    httpd = server.ThreadingHTTPServer(("127.0.0.1", 0), server.H)
    PORT = httpd.server_port
    threading.Thread(target=httpd.serve_forever, daemon=True).start()
    mixed = "1,3,1,12,2,30,1,60,4,8,1,1,1,300,5"
    check("plain", "plain", mixed)
    check("sync", "sync", mixed)
    check("short", "sync", "2,3")                          # nothing has scrolled off yet
    check("cleared", "sync", "40,30,-50,6,20")             # the program clears its history and draws again
    check("limit", "sync", "90,60,70,3,80,2,60,30", limit=100)   # tmux drops its oldest lines on the way
finally:
    if httpd:
        httpd.shutdown()
        httpd.server_close()
    tmuxctl._run("kill-server")
print("terminal view keeps every line: ok")
