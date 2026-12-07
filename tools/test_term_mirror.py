"""Terminal view primitives: attach a viewer to a tmux pane, read its raw bytes, resize, send bytes.
Runs where tmux >= 3.2 is installed; skipped otherwise. Uses its own tmux server."""
import os, sys, tempfile, time

os.environ["TMUX_TMPDIR"] = tempfile.mkdtemp()  # a private tmux server, not the user's
sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
import tmuxctl  # noqa: E402

if not tmuxctl.viewer_supported():
    print("tmux not installed: skipped")
    sys.exit(0)


def read_until(v, needle, secs):
    out, end = b"", time.time() + secs
    while time.time() < end and needle not in out:
        d = v.read(0.2)
        if d is None:
            break
        out += d
    return out


def wait_prompt(tty):
    for _ in range(120):  # a login shell can take a while to start
        rows = [r for r in tmuxctl.plain(tmuxctl.capture(tty, ansi=False)).splitlines() if r.strip()]
        if rows and rows[-1].rstrip()[-1:] in "$#%>❯":
            return
        time.sleep(0.25)


work = tempfile.mkdtemp()
v = None
try:
    tty = tmuxctl.new_session("hb-term-test", work, "")          # hb- session: status line off
    assert tty
    assert tmuxctl._run("show-options", "-v", "-t", "hb-term-test", "status").stdout.strip() == "off"
    wait_prompt(tty)
    tmuxctl.send_bytes(tty, b"for i in $(seq 1 80); do printf '\\033[32mrow %d\\033[0m\\n' $i; done\r")
    ti = tmuxctl.ensure_terminfo(tempfile.mkdtemp())
    assert ti and os.path.exists(ti)
    sock = tmuxctl._run("display-message", "-p", "#{socket_path}").stdout.strip()
    os.environ["TMUX"] = sock + ",1,0"      # as if started inside a tmux pane: the viewer must still attach
    v = tmuxctl.Viewer.open(tty, 90, 24, ti)
    assert v
    out = read_until(v, b"row 80", 5)
    assert b"row 80" in out, out[-200:]
    assert b"\x1b[32m" in out or b"\x1b[0;32m" in out              # real colours
    assert b"\x1b[?1049h" not in out                               # no alternate screen
    assert "row 1" in tmuxctl.plain(tmuxctl.history(tty))          # scrolled-off rows are in history
    tmuxctl.resize(tty, 60, 20)
    assert tmuxctl.pane(tty) and (lambda p: (p["cols"], p["rows"]))(tmuxctl.panes(max_age=0)[tty]) == (60, 20)
    v.set_size(40, 50)                                             # a phone-sized viewer must not resize the window
    time.sleep(0.5)
    assert tmuxctl.panes(max_age=0)[tty]["cols"] == 60
    tmuxctl.unpin(tty)
    time.sleep(0.5)
    assert "manual" not in tmuxctl._run("show-options", "-wv", "-t", tmuxctl.pane(tty)["id"], "window-size").stdout
    assert tmuxctl.send_bytes(tty, "printf 'é✓🙂\\n'\r".encode())          # non-ASCII both ways
    time.sleep(1)
    assert "é✓🙂" in tmuxctl.plain(tmuxctl.capture(tty, ansi=False))
    assert tmuxctl.window_shape(tty) == (1, 1)
    v.close()
    v.close()  # idempotent
    time.sleep(0.3)
    assert tmuxctl._run("list-clients").stdout.strip() == ""      # nothing left behind
finally:
    if v:
        v.close()
    tmuxctl._run("kill-server")
print("terminal mirror primitives: ok")
