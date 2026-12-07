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
    gone = os.path.join(tempfile.mkdtemp(), "removed")               # a folder that can't be entered:
    bad = tmuxctl.new_session("hb-term-nodir", gone, "")             # the shell still opens
    assert bad
    time.sleep(1.5)
    assert bad in tmuxctl.panes(max_age=0), "the pane closed when cd failed"
    tmuxctl.kill(bad)
    v.close()
    v.close()  # idempotent
    time.sleep(0.3)
    assert tmuxctl._run("list-clients").stdout.strip() == ""      # nothing left behind
finally:
    if v:
        v.close()
    tmuxctl._run("kill-server")
print("terminal mirror primitives: ok")

# ---- HTTP part: the stream, input and resize endpoints of server.py, against a private tmux server ----
import base64, http.client, json, socket, threading  # noqa: E402
from unittest.mock import patch  # noqa: E402

os.environ.pop("TMUX", None)
_home = tempfile.mkdtemp()
with patch.dict(os.environ, {"HOME": _home, "USERPROFILE": _home, "DASH_CONFIG": os.devnull}):
    import server  # noqa: E402
server.STATE_FILE = os.path.join(_home, "state.json")
server.TERM_DIR = os.path.join(_home, "terminfo")
SID = "term-test-session"


def b64(b):
    return base64.b64encode(b).decode()


def conn(timeout=20):
    return http.client.HTTPConnection("127.0.0.1", PORT, timeout=timeout)


def get(path, headers=None):
    c = conn()
    c.request("GET", path, headers=headers or {})
    return c.getresponse()


def post_raw(path, body, xdash=True):
    c = conn()
    h = {"Content-Type": "application/json", "Origin": f"http://127.0.0.1:{PORT}"}
    if xdash:
        h["X-Dash"] = "1"
    c.request("POST", path, json.dumps(body), h)
    r = c.getresponse()
    r.body = r.read()
    c.close()
    return r


def post(path, body):
    r = post_raw(path, body)
    assert r.status == 200, (r.status, r.body)
    return json.loads(r.body)


def events(r):
    name, data = "", []
    while True:
        line = r.readline()
        if not line:
            return
        line = line.decode().rstrip("\r\n")
        if not line:
            if name:
                yield name, "\n".join(data)
            name, data = "", []
        elif line.startswith("event: "):
            name = line[7:]
        elif line.startswith("data: "):
            data.append(line[6:])


def wait_data(ev, needle, secs=10):
    seen, end = b"", time.time() + secs
    while time.time() < end:
        n, d = next(ev)
        if n == "data":
            seen += base64.b64decode(d)
            if needle in seen:
                return True
    return False


def take(ev, n, timeout):
    out, end = [], time.time() + timeout
    try:
        while len(out) < n and time.time() < end:
            out.append(next(ev))
            if out[-1][0] == "end":
                break
    except (StopIteration, OSError):
        pass
    return out


def wait_until(cond, secs):
    end = time.time() + secs
    while time.time() < end:
        if cond():
            return True
        time.sleep(0.2)
    raise AssertionError("timed out")


def pane_size(tty):
    p = tmuxctl.panes(max_age=0).get(tty) or {}
    return p.get("cols"), p.get("rows")


def window_size_option(tty):
    return tmuxctl._run("show-options", "-wv", "-t", tmuxctl.pane(tty)["id"], "window-size").stdout.strip()


def clients():
    return tmuxctl._run("list-clients").stdout.strip()


def sock_of(r):
    return r.fp.raw._sock


httpd = None
try:
    tty = tmuxctl.new_session("hb-term-http", work, "")
    assert tty
    wait_prompt(tty)
    tmuxctl.send_bytes(tty, b"for i in $(seq 1 80); do printf '\\033[32mrow %d\\033[0m\\n' $i; done\r")
    time.sleep(1)
    assert server.term_eligible({"tty": tty}) == ""
    assert server.term_eligible({"tty": "/dev/ttys999"}) != ""
    server.sessions = lambda max_age=1.0: [{"session_id": SID, "tty": tty, "agent": "shell", "state": "idle"}]
    httpd = server.ThreadingHTTPServer(("127.0.0.1", 0), server.H)
    PORT = httpd.server_port
    threading.Thread(target=httpd.serve_forever, daemon=True).start()

    assert get("/api/term/stream?sid=nope&cols=80&rows=24").status == 404
    r = get(f"/api/term/stream?sid={SID}&cols=80&rows=24")
    assert r.status == 200 and r.getheader("Content-Type") == "text/event-stream", r.status
    ev = events(r)
    name, hello = next(ev)
    assert name == "hello" and json.loads(hello)["cols"] == 80
    name, hist = next(ev)
    assert name == "history"
    assert b"row 1" in base64.b64decode(hist)
    # lines end in \r\n: the page's terminal doesn't turn a bare \n into a new line (each would start where
    # the previous one ended)
    h = base64.b64decode(hist)
    assert h.count(b"\n") == h.count(b"\r\n") > 10, h[:200]
    assert wait_data(ev, b"\x1b[")
    vid = json.loads(hello)["vid"]
    assert post("/api/term/input", {"sid": SID, "vid": vid, "data": b64(b"echo hi-from-test\r")})["ok"]
    assert wait_data(ev, b"hi-from-test")
    assert post_raw("/api/term/input", {"sid": SID, "vid": vid, "data": b64(b"x")}, xdash=False).status == 403
    assert get(f"/api/term/stream?sid={SID}", {"X-Forwarded-For": "192.0.2.10"}).status == 403
    assert not post("/api/term/input", {"sid": SID, "vid": "nope", "data": b64(b"x")})["ok"]
    with patch.object(server, "TERM_MAX", 1):
        assert get(f"/api/term/stream?sid={SID}&cols=50&rows=20").status == 429
    # two viewers: the newer one sets the size; when it leaves, the older one's size; the last leaving unpins
    rb = get(f"/api/term/stream?sid={SID}&cols=50&rows=20")
    evb = events(rb)
    next(evb)
    assert pane_size(tty) == (50, 20)
    assert window_size_option(tty) == "manual"
    assert tmuxctl.pane(tty)["id"] in json.load(open(server.STATE_FILE)).get("term_pinned", [])
    post("/api/term/resize", {"sid": SID, "vid": vid, "cols": 72, "rows": 23})   # a resize takes ownership
    assert pane_size(tty) == (72, 23)
    assert server.TERM_VIEWERS and len(server.TERM_VIEWERS) == 2
    vidb = next(v for v in server.TERM_VIEWERS if v != vid)
    assert post("/api/term/input", {"sid": SID, "vid": vidb, "data": ""})["ok"]   # so does input
    assert pane_size(tty) == (50, 20)
    rb.close()
    wait_until(lambda: pane_size(tty) == (72, 23), 25)
    post("/api/term/resize", {"sid": SID, "vid": vid, "cols": 70, "rows": 22})
    assert pane_size(tty) == (70, 22)
    sock_of(r).shutdown(socket.SHUT_RDWR)                         # vanish without closing
    wait_until(lambda: window_size_option(tty) != "manual" and clients() == "", 25)
    assert not server.TERM_VIEWERS
    assert json.load(open(server.STATE_FILE)).get("term_pinned", []) == []
    r2 = get(f"/api/term/stream?sid={SID}&cols=80&rows=24")
    ev2 = events(r2)
    vid2 = json.loads(next(ev2)[1])["vid"]
    # keys go to the pane the view was opened on, not whatever pane has that tty now
    good = server.TERM_VIEWERS[vid2]["pane"]
    server.TERM_VIEWERS[vid2]["pane"] = "%9999"
    assert not post("/api/term/input", {"sid": SID, "vid": vid2, "data": b64(b"echo wrong-pane\r")})["ok"]
    server.TERM_VIEWERS[vid2]["pane"] = good
    assert post("/api/term/input", {"sid": SID, "vid": vid2, "data": b64(b"echo right-pane\r")})["ok"]
    assert wait_data(ev2, b"right-pane")
    # the server stopping unpins the windows it viewed and forgets recorded ids (also stale ones)
    assert window_size_option(tty) == "manual"
    st = json.load(open(server.STATE_FILE))
    st["term_pinned"] = st.get("term_pinned", []) + ["%9999"]
    json.dump(st, open(server.STATE_FILE, "w"))
    # a recorded id that is now a pane of a session you made (tmux reuses pane ids after it restarts): Hailback
    # pinned only its own hb- sessions' windows that way, so this one keeps the size you set; the id is forgotten
    own = tmuxctl._run("new-session", "-d", "-s", "mine", "-x", "77", "-y", "21", "-P", "-F", "#{pane_tty}").stdout.strip()
    tmuxctl.panes(max_age=0)
    tmuxctl.resize(own, 77, 21)
    assert window_size_option(own) == "manual"
    st = json.load(open(server.STATE_FILE))
    st["term_pinned"] = st.get("term_pinned", []) + [tmuxctl.panes(max_age=0)[own]["id"]]
    json.dump(st, open(server.STATE_FILE, "w"))
    server.term_unpin_all()
    assert window_size_option(tty) != "manual"
    assert window_size_option(own) == "manual"
    assert "term_pinned" not in json.load(open(server.STATE_FILE))
    tmuxctl.kill(tty)                                              # the chat ends while viewed
    got = take(ev2, 50, timeout=10)
    assert any(n == "end" for n, _ in got), got[-3:]
    wait_until(lambda: not server.TERM_VIEWERS, 10)
finally:
    if httpd:
        httpd.shutdown()
        httpd.server_close()
    tmuxctl._run("kill-server")
print("terminal view endpoints: ok")
