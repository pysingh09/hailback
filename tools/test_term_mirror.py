"""Terminal view primitives: attach a viewer to a tmux pane, read its raw bytes, resize, send bytes.
Runs where tmux >= 3.2 is installed; skipped otherwise. Uses its own tmux server."""
import os, sys, tempfile, time

os.environ["TMUX_TMPDIR"] = tempfile.mkdtemp()  # a private tmux server, not the user's
os.environ.pop("TMUX", None)  # $TMUX (set inside a tmux pane) beats TMUX_TMPDIR: without this, kill-server hits the real server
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
import base64, http.client, json, queue, socket, threading  # noqa: E402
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

# ---- wheel / touch scrolling: POST /api/term/wheel, decided by the pane's modes ----
READER = r"""
import binascii, os, sys, tty
sys.stdout.write({"mouse": "\033[?1049h\033[?1003h\033[?1006h", "x10": "\033[?1049h\033[?1000h",
                  "keys": "\033[?1049h", "appkeys": "\033[?1049h\033[?1h",
                  "stale": "\033[?1003h\033[?1006h"}[sys.argv[1]])
sys.stdout.write("READY\r\n")
sys.stdout.flush()
tty.setraw(0)
with open(sys.argv[2], "ab", 0) as f:
    while True:
        b = os.read(0, 1024)
        if not b:
            break
        f.write(binascii.hexlify(b) + b"\n")
"""
reader = os.path.join(work, "reader.py")
with open(reader, "w") as f:
    f.write(READER)
WSID = "term-wheel-session"


def got_bytes(path, want, secs=5):
    end = time.time() + secs
    while time.time() < end:
        data = b"".join(bytes.fromhex(x) for x in open(path).read().split()) if os.path.exists(path) else b""
        if len(data) >= len(want):
            return data
        time.sleep(0.1)
    return b"".join(bytes.fromhex(x) for x in open(path).read().split()) if os.path.exists(path) else b""


LAST = {}  # the latest wheel_view's hello and its event reader


def wheel_view(name, cmd):
    """A hb- session running `cmd` and an open Terminal view on it: (tty, response, vid). Its hello (with the
    pane's scroll mode) and event reader are in LAST."""
    t = tmuxctl.new_session(name, work, cmd, cols=100, rows=30)
    assert t
    server.sessions = lambda max_age=1.0: [{"session_id": WSID, "tty": t, "agent": "shell", "state": "idle"}]
    for _ in range(80):
        if "READY" in tmuxctl.plain(tmuxctl.capture(t, ansi=False)) or not cmd:
            break
        time.sleep(0.1)
    if not cmd:
        wait_prompt(t)
    r = get(f"/api/term/stream?sid={WSID}&cols=100&rows=30")
    assert r.status == 200, r.status
    ev = events(r)
    LAST["hello"], LAST["q"] = json.loads(next(ev)[1]), queue.Queue()

    def pump(ev=ev, q=LAST["q"]):  # the rest of the stream, read on its own thread so a wait can time out
        try:
            for item in ev:
                q.put(item)
        except Exception:  # the test closed the stream
            pass
    threading.Thread(target=pump, daemon=True).start()
    return t, r, LAST["hello"]["vid"]


def next_mode(secs=10):
    """The next "mode" event on the latest wheel_view's stream (None if none comes in `secs`)."""
    end = time.time() + secs
    while True:
        try:
            name, data = LAST["q"].get(timeout=max(0.01, end - time.time()))
        except queue.Empty:
            return None
        if name == "mode":
            return json.loads(data)["mode"]


httpd = None
try:
    httpd = server.ThreadingHTTPServer(("127.0.0.1", 0), server.H)
    PORT = httpd.server_port
    threading.Thread(target=httpd.serve_forever, daemon=True).start()
    py = sys.executable
    # alternate screen + mouse (any motion) + SGR: wheel events, SGR-encoded, at the cell under the pointer
    out = os.path.join(work, "mouse.hex")
    t, r, wv = wheel_view("hb-wheel-mouse", f"{py} {reader} mouse {out}")
    m = tmuxctl.pane_modes(t, tmuxctl.pane(t)["id"])
    assert m["alternate_on"] and m["mouse_any_flag"] and m["mouse_sgr_flag"], m
    assert LAST["hello"]["mode"] == "mouse", LAST["hello"]                # known from the start: no own scrollback
    res = post("/api/term/wheel", {"sid": WSID, "vid": wv, "dir": "up", "lines": 3, "col": 12, "row": 7})
    assert res == {"ok": True, "mode": "mouse"}, res
    want = b"\x1b[<64;12;7M" * 3
    assert got_bytes(out, want) == want, got_bytes(out, want)
    res = post("/api/term/wheel", {"sid": WSID, "vid": wv, "dir": "down", "lines": 1, "col": 999, "row": 0})
    assert res["mode"] == "mouse"
    want += b"\x1b[<65;100;1M"                                     # clamped to the pane (100 x 30)
    assert got_bytes(out, want) == want, got_bytes(out, want)
    # auth and the view's checks, as for input
    assert post_raw("/api/term/wheel", {"sid": WSID, "vid": wv, "dir": "up", "lines": 1, "col": 1, "row": 1},
                    xdash=False).status == 403
    assert not post("/api/term/wheel", {"sid": WSID, "vid": "nope", "dir": "up", "lines": 1, "col": 1, "row": 1})["ok"]
    assert not post("/api/term/wheel", {"sid": WSID, "vid": wv, "dir": "sideways", "lines": 1, "col": 1, "row": 1})["ok"]
    res = post("/api/term/wheel", {"sid": WSID, "vid": wv, "dir": "up", "lines": 0, "col": 1, "row": 1})
    assert res == {"ok": True, "mode": "mouse"}, res                # lines 0: only asks the mode
    time.sleep(0.3)
    assert got_bytes(out, want + b"x", 0.5) == want                # sent nothing
    r.close()
    tmuxctl.kill(t)
    wait_until(lambda: not server.TERM_VIEWERS, 10)
    # mouse without SGR: the legacy X10 encoding
    out = os.path.join(work, "x10.hex")
    t, r, wv = wheel_view("hb-wheel-x10", f"{py} {reader} x10 {out}")
    assert post("/api/term/wheel", {"sid": WSID, "vid": wv, "dir": "up", "lines": 1, "col": 5, "row": 4})["mode"] == "mouse"
    want = b"\x1b[M" + bytes([32 + 64, 32 + 5, 32 + 4])
    assert got_bytes(out, want) == want, got_bytes(out, want)
    r.close()
    tmuxctl.kill(t)
    wait_until(lambda: not server.TERM_VIEWERS, 10)
    # alternate screen without mouse: arrow keys (application cursor keys when that mode is on)
    out = os.path.join(work, "keys.hex")
    t, r, wv = wheel_view("hb-wheel-keys", f"{py} {reader} keys {out}")
    assert LAST["hello"]["mode"] == "keys", LAST["hello"]
    res = post("/api/term/wheel", {"sid": WSID, "vid": wv, "dir": "up", "lines": 2, "col": 1, "row": 1})
    assert res == {"ok": True, "mode": "keys"}, res
    assert post("/api/term/wheel", {"sid": WSID, "vid": wv, "dir": "down", "lines": 1, "col": 1, "row": 1})["mode"] == "keys"
    want = b"\x1b[A\x1b[A\x1b[B"
    assert got_bytes(out, want) == want, got_bytes(out, want)
    r.close()
    tmuxctl.kill(t)
    wait_until(lambda: not server.TERM_VIEWERS, 10)
    out = os.path.join(work, "appkeys.hex")
    t, r, wv = wheel_view("hb-wheel-appkeys", f"{py} {reader} appkeys {out}")
    assert post("/api/term/wheel", {"sid": WSID, "vid": wv, "dir": "up", "lines": 1, "col": 1, "row": 1})["mode"] == "keys"
    assert got_bytes(out, b"\x1bOA") == b"\x1bOA", got_bytes(out, b"\x1bOA")
    r.close()
    tmuxctl.kill(t)
    wait_until(lambda: not server.TERM_VIEWERS, 10)
    # mouse flags left on at the normal screen (a program that crashed): not mouse mode, nothing sent
    out = os.path.join(work, "stale.hex")
    t, r, wv = wheel_view("hb-wheel-stale", f"{py} {reader} stale {out}")
    assert LAST["hello"]["mode"] == "local", LAST["hello"]
    m = tmuxctl.pane_modes(t, tmuxctl.pane(t)["id"])
    assert m["mouse_any_flag"] and not m["alternate_on"], m
    res = post("/api/term/wheel", {"sid": WSID, "vid": wv, "dir": "up", "lines": 3, "col": 2, "row": 2})
    assert res == {"ok": True, "mode": "local"}, res
    time.sleep(0.5)
    assert got_bytes(out, b"x", 0.3) == b""                        # sent nothing
    r.close()
    tmuxctl.kill(t)
    wait_until(lambda: not server.TERM_VIEWERS, 10)
    # a plain shell (normal screen): nothing is sent, the page scrolls its own scrollback
    t, r, wv = wheel_view("hb-wheel-shell", "")
    assert LAST["hello"]["mode"] == "local", LAST["hello"]
    rb = get(f"/api/term/stream?sid={WSID}&cols=60&rows=20")       # a second view, the newer one: it sets the size
    evb = events(rb)
    vb = json.loads(next(evb)[1])["vid"]
    assert pane_size(t) == (60, 20)
    time.sleep(0.5)
    before = tmuxctl.capture(t, ansi=False)
    res = post("/api/term/wheel", {"sid": WSID, "vid": wv, "dir": "up", "lines": 5, "col": 3, "row": 3})
    assert res == {"ok": True, "mode": "local"}, res
    time.sleep(0.5)
    assert tmuxctl.capture(t, ansi=False) == before                # nothing typed
    assert server._term_owner(t)["viewer"] is server.TERM_VIEWERS[vb]["viewer"]   # local scrolling: no size change
    assert pane_size(t) == (60, 20)
    for bad in (float("inf"), "x"):                                # JSON Infinity and junk: an answer, not a 500
        assert not post("/api/term/wheel", {"sid": WSID, "vid": wv, "dir": "up", "lines": bad, "col": 1, "row": 1})["ok"]
    # a program taking the screen and leaving it: the stream says so ("mode"), with no wheel needed
    tmuxctl.send_bytes(t, b"printf '\\033[?1049h'; sleep 2; printf '\\033[?1049l'\r")
    assert next_mode() == "keys"
    assert next_mode() == "local"
    rb.close()
    r.close()
    tmuxctl.kill(t)
    wait_until(lambda: not server.TERM_VIEWERS, 10)
finally:
    if httpd:
        httpd.shutdown()
        httpd.server_close()
    tmuxctl._run("kill-server")
print("terminal view wheel: ok")

# ---- the viewer answers tmux's colour questions (OSC 10/11) with the app's colours ----
r, w = os.pipe()
v = tmuxctl.Viewer(0, w, "/dev/null", {"fg": "2e3138", "bg": "faf8f3"})
v._answer_colours(b"\x1b]10;?\x1b\\\x1b]11;?\x1b\\")
got = os.read(r, 200)
assert b"\x1b]10;rgb:2e2e/3131/3838\x1b\\" in got and b"\x1b]11;rgb:fafa/f8f8/f3f3\x1b\\" in got, got
v._answer_colours(b"\x1b]1")  # a question split across two reads is still answered
v._answer_colours(b"1;?\x07")
assert b"]11;rgb:fafa/f8f8/f3f3" in os.read(r, 200)
os.close(r)
os.close(w)
print("viewer colour answers: ok")
