"""tmux backend (issue #35): Hailback lists a tmux pane, types into it, reads its real colours, closes it.
Runs where tmux is installed (CI: Linux and macOS); skipped otherwise. Uses its own tmux server."""
import os, subprocess, sys, tempfile, time

sock = tempfile.mkdtemp()
os.environ["TMUX_TMPDIR"] = sock  # a private tmux server, not the user's
os.environ.pop("TMUX", None)  # $TMUX (set inside a tmux pane) beats TMUX_TMPDIR: without this, kill-server hits the real server
sys.argv = ["x", "7788", "--test"]
sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
import tmuxctl  # noqa: E402

if not tmuxctl.tmux_bin():
    print("tmux not installed: skipped")
    sys.exit(0)
import server, providers  # noqa: E402

work = tempfile.mkdtemp()
tty = tmuxctl.new_session("hbtest", work, "printf '\\033[1;31mred\\033[0m ready\\n'")
assert tty and server.TTY_RE.match(tty), tty
for _ in range(100):  # the command is typed into a login shell: wait for its output (slow CI shells)
    a = tmuxctl.capture(tty, ansi=True)
    if "red ready" in tmuxctl.plain(a):
        break
    time.sleep(0.1)
assert tmuxctl.pane(tty)["cwd"] == os.path.realpath(work)
assert "\x1b[1;31m" in a or "\x1b[31m" in a, repr(a[:200])          # the real colour codes
assert "red ready" in tmuxctl.plain(a)
assert providers.screen_cols(tty) == tmuxctl.pane(tty)["cols"]
print("capture with colours: ok")

for _ in range(120):  # wait for the shell's prompt (a login shell can take a while to start)
    rows = [r for r in tmuxctl.plain(tmuxctl.capture(tty, ansi=False)).splitlines() if r.strip()]
    if len(rows) >= 2 and rows[-1].rstrip()[-1:] in "$#%>❯":
        break
    time.sleep(0.25)
server.CONFIG["show_idle_shells"] = True
server.invalidate_sessions()
tab = next((x for x in server.sessions(max_age=0) if x.get("tty") == tty), None)
assert tab and tab["agent"] == "shell", [(x.get("tty"), x.get("agent")) for x in server.sessions(max_age=0)]
assert server.send_text(tty, "echo typed-by-hailback > out.txt") == "ok"    # dispatched to tmux
for _ in range(40):
    if os.path.exists(os.path.join(work, "out.txt")):
        break
    time.sleep(0.25)
assert open(os.path.join(work, "out.txt")).read().strip() == "typed-by-hailback"
print("listed as a chat, typing through tmux: ok")

assert server.press_keys(tab["session_id"], "x")["ok"] and server.press_keys(tab["session_id"], "backspace")["ok"]
assert server.interrupt(tab["session_id"])["ok"]
print("keys and Ctrl-C through tmux: ok")

assert server.end_session(tab["session_id"])["ok"]
time.sleep(0.5)
assert tmuxctl.pane(tty) is None
print("end closes the pane: ok")
# a tmux server started from a directory that was later deleted ignores `-c`: new panes must still open in the folder
tmuxctl._run("kill-server")
time.sleep(0.5)
gone = tempfile.mkdtemp()
subprocess.run([tmuxctl.tmux_bin(), "new-session", "-d", "-s", "hbanchor"], cwd=gone, check=True, timeout=10)
os.rmdir(gone)
good = tempfile.mkdtemp()
outf = os.path.join(tempfile.mkdtemp(), "cwd-out.txt")
for label, cmd in (("command", "pwd > " + outf), ("shell", "")):
    t = tmuxctl.new_session("hb-cwd-" + label, good, cmd)
    assert t, label
    if cmd:
        for _ in range(40):
            if os.path.exists(outf):
                break
            time.sleep(0.25)
        time.sleep(0.2)
        assert os.path.realpath(open(outf).read().strip()) == os.path.realpath(good), (label, open(outf).read())
    for _ in range(40):
        if tmuxctl.pane(t) and tmuxctl.pane(t)["cwd"] == os.path.realpath(good):
            break
        time.sleep(0.25)
    assert tmuxctl.pane(t)["cwd"] == os.path.realpath(good), (label, tmuxctl.pane(t))
print("new session opens in its folder even if the server's cwd was deleted: ok")
tmuxctl._run("kill-server")
print("ALL OK")
