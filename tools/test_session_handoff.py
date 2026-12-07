"""A New chat is listed under a stand-in id while Claude Code starts, then under its real session id.
Anything still holding the stand-in id (the open chat, an API call) reaches the real session, and a
rename, pin or queued message made during startup moves over to it.
Run: python tools/test_session_handoff.py   (CI: Linux, macOS, Windows)"""
import os, sys, tempfile

sys.argv = ["x", "7789"]
sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
import server, providers  # noqa: E402

orig_sessions = server.sessions
server.STATE_FILE = os.path.join(tempfile.mkdtemp(), "state.json")  # never the real state file
logged = []
server._log = logged.append  # nor the real log

TTY, ROOT, PID = "/dev/ttys990", 4100, 4242
providers._TAB_ROOT[TTY] = ROOT  # the tab's login process, as _foreground() records it
OLD = providers.tab_id(TTY, ROOT)  # the id the tab had while Claude Code was starting
NEW = "bc4ce82a-ddd4-4f50-9536-23dec722611f"
OTHER = "11111111-2222-3333-4444-555555555555"

starting = {"session_id": OLD, "tty": TTY, "pid": PID, "agent": "claude-code", "starting": True, "kind": "tab"}
real = {"session_id": NEW, "tty": TTY, "pid": PID, "agent": "claude-code", "kind": "interactive"}
other = {"session_id": OTHER, "tty": "/dev/ttys991", "pid": 5000, "agent": "codex", "kind": "tab"}

# while starting, the stand-in id is the session
lists = [[starting, other]]
server.sessions = lambda max_age=1.0: lists[0]
server.note_starting(lists[0])  # what sessions() does with every list it computes
assert server._session_of(OLD) is starting
# Claude Code finished starting: the old id resolves to the real session in the same tab
lists[0] = [real, other]
assert server._session_of(OLD) is real, server._session_of(OLD)
assert server._session_of(NEW) is real
assert server._session_of(OTHER) is other
assert server._session_of("99999999-9999-9999-9999-999999999999") is None  # an unknown id stays unknown
assert server._session_of("") is None
# another program's id in that tab (a different process) never resolves to it
assert server._session_of(providers.tab_id(TTY, 777)) is None
# only a Claude Code session takes over a stand-in id, not another agent sharing the tab's id scheme
lists[0] = [dict(real, agent="codex"), other]
assert server._session_of(OLD) is None
lists[0] = [real, other]
print("stand-in id resolves to the real session: ok")

# every action that takes a sid looks it up through the resolver, so none answers "no longer running"
src = open(server.__file__, encoding="utf-8").read()
raw = src.count('x["session_id"] == sid') + src.count('x["session_id"] == first')
assert raw == 1, f"{raw} lookups bypass _session_of"  # the one inside _session_of itself
print("actions use the resolver: ok")

# state made during startup (rename, pin, queued message) moves to the real id
server.save_state({"sessions": {OLD: {"title": "My chat", "pinned": True}, NEW: {"seen": 5},
                                OTHER: {"muted": True}},
                   "queue": {OLD: [{"id": "a1", "text": "first", "at": 1}],
                             NEW: [{"id": "b2", "text": "second", "at": 2}]}})
assert server.carry_over_state([real, other]) is True
st = server.load_state()
assert OLD not in st["sessions"] and OLD not in st["queue"], st
assert st["sessions"][NEW] == {"seen": 5, "title": "My chat", "pinned": True}, st["sessions"]
assert [x["id"] for x in st["queue"][NEW]] == ["a1", "b2"], st["queue"]  # startup messages go first
assert st["sessions"][OTHER] == {"muted": True}
assert server.carry_over_state([real, other]) is False  # nothing left to move: no write
assert logged == [f"handoff: state of {OLD[:8]} moved to {NEW[:8]}"], logged
# while the stand-in session is still listed, its state stays where it is
server.save_state({"sessions": {OLD: {"title": "x"}}, "queue": {}})
assert server.carry_over_state([starting, other]) is False
assert server.load_state()["sessions"] == {OLD: {"title": "x"}}
print("startup state moves to the real id: ok")

# a listed shell tab has the same kind of id, but was never "starting": running `claude` in it by hand
# neither hands its id to Claude Code nor moves its mute, archive or queue
TTY2, ROOT2 = "/dev/ttys992", 6100
providers._TAB_ROOT[TTY2] = ROOT2
SHELL = providers.tab_id(TTY2, ROOT2)
shell = {"session_id": SHELL, "tty": TTY2, "pid": 6200, "agent": "shell", "kind": "tab"}
lists[0] = [shell, other]
assert server._session_of(SHELL) is shell
claude2 = {"session_id": "22222222-3333-4444-5555-666666666666", "tty": TTY2, "pid": 6300, "agent": "claude-code"}
lists[0] = [claude2, other]
assert server._session_of(SHELL) is None, "a shell tab's id must not resolve to Claude Code"
server.save_state({"sessions": {SHELL: {"muted": True, "archived": True}},
                   "queue": {SHELL: [{"id": "s1", "text": "ls", "at": 1}]}})
assert server.carry_over_state([claude2, other]) is False
st = server.load_state()
assert st["sessions"] == {SHELL: {"muted": True, "archived": True}} and list(st["queue"]) == [SHELL], st
# the real sequence: `claude` run by hand in that shell tab. While it starts (folder-trust question
# included) the tab is listed as "starting" under the shell chat's own id. That chat already has state, so
# its id never hands over: no state moves to Claude Code, and the id doesn't resolve to it
claude2_starting = {"session_id": SHELL, "tty": TTY2, "pid": 6300, "agent": "claude-code", "starting": True,
                    "kind": "tab"}
lists[0] = [claude2_starting, other]
server.note_starting(lists[0])
lists[0] = [dict(claude2, kind="interactive"), other]
providers._TAB_ROOT[TTY2] = ROOT2
assert server._session_of(SHELL) is None, "a shell chat's id must not resolve to Claude Code started in it"
assert server.carry_over_state(lists[0]) is False
st = server.load_state()
assert st["sessions"] == {SHELL: {"muted": True, "archived": True}} and list(st["queue"]) == [SHELL], st
# Claude Code exits: the shell chat comes back with its state
lists[0] = [shell, other]
assert server._session_of(SHELL) is shell
# the same with only a queued message (no per-chat entry)
TTY3, ROOT3 = "/dev/ttys993", 7100
providers._TAB_ROOT[TTY3] = ROOT3
CODEX = providers.tab_id(TTY3, ROOT3)
server.save_state({"sessions": {}, "queue": {CODEX: [{"id": "c1", "text": "hi", "at": 1}]}})
server.note_starting([dict(claude2_starting, session_id=CODEX, tty=TTY3), other])
claude3 = {"session_id": "33333333-4444-5555-6666-777777777777", "tty": TTY3, "pid": 7300, "agent": "claude-code"}
lists[0] = [claude3, other]
assert server._session_of(CODEX) is None
assert server.carry_over_state(lists[0]) is False and list(server.load_state()["queue"]) == [CODEX]
# a New chat tab has no state when first listed as starting: it still hands over, also state set later
TTY4, ROOT4 = "/dev/ttys994", 8100
providers._TAB_ROOT[TTY4] = ROOT4
NEWCHAT = providers.tab_id(TTY4, ROOT4)
server.save_state({"sessions": {}, "queue": {}})
server.note_starting([dict(claude2_starting, session_id=NEWCHAT, tty=TTY4), other])
server.save_state({"sessions": {NEWCHAT: {"pinned": True}}, "queue": {NEWCHAT: [{"id": "n1", "text": "go", "at": 1}]}})
server.note_starting([dict(claude2_starting, session_id=NEWCHAT, tty=TTY4), other])  # listed again: still fine
claude4 = {"session_id": "44444444-5555-6666-7777-888888888888", "tty": TTY4, "pid": 8300, "agent": "claude-code"}
lists[0] = [claude4, other]
assert server._session_of(NEWCHAT) is claude4
assert server.carry_over_state(lists[0]) is True
st = server.load_state()
assert st["sessions"] == {claude4["session_id"]: {"pinned": True}} and list(st["queue"]) == [claude4["session_id"]], st
print("a chat with saved state never hands over its id; a New chat still does: ok")
# a stand-in id last listed long ago no longer resolves
tty_, t_ = server._starting_seen[OLD]
server._starting_seen[OLD] = (tty_, t_ - server.STARTING_KEEP - 1)  # single-threaded here: no lock needed
lists[0] = [real, other]
assert server._handoff_target(OLD, lists[0]) is None
server._starting_seen[OLD] = (tty_, t_)
print("only ids listed as starting hand over: ok")

# request threads look ids up while sessions() records new lists: never an error (a 500) from that
import threading  # noqa: E402
errors, stop_at = [], server.time.time() + 0.5
burst = [dict(starting, session_id=providers.tab_id(TTY, n), tty=f"/dev/ttys{n}") for n in range(200)]


def hammer(i):
    try:
        while server.time.time() < stop_at:
            if i % 2:
                server.note_starting(burst[i * 7 % 150:] + [starting])
                with server._starting_lock:  # an expired entry: the next pass drops it, maybe two threads at once
                    server._starting_seen[burst[i]["session_id"]] = (TTY, 0.0)
            else:
                server._session_of(OLD)
                server._handoff_target(burst[i]["session_id"], lists[0])
    except Exception as e:  # noqa: BLE001
        errors.append(repr(e))


threads = [threading.Thread(target=hammer, args=(i,)) for i in range(8)]
for t in threads:
    t.start()
for t in threads:
    t.join()
assert not errors, errors[:3]
assert server._session_of(OLD) is real
print("concurrent lookups and updates: ok")

# a page opening an id it doesn't know (a reload or bookmark with the old #s=, a push notification sent during
# the folder-trust question) asks GET /api/resolve which session that id is now
import http.client, json  # noqa: E402,E401
TTY5, ROOT5 = "/dev/ttys995", 9100
providers._TAB_ROOT[TTY5] = ROOT5
NEVER = providers.tab_id(TTY5, ROOT5)  # a shell tab's id, never listed as starting
claude5 = {"session_id": "55555555-6666-7777-8888-999999999999", "tty": TTY5, "pid": 9300, "agent": "claude-code"}
lists[0] = [real, other, claude5]
with server.ThreadingHTTPServer(("127.0.0.1", 0), server.H) as httpd:
    threading.Thread(target=httpd.serve_forever, daemon=True).start()
    port = httpd.server_port

    def resolve(sid, headers=None):
        conn = http.client.HTTPConnection("127.0.0.1", port, timeout=5)
        try:
            conn.request("GET", f"/api/resolve?sid={sid}", headers=headers or {"Host": f"127.0.0.1:{port}"})
            r = conn.getresponse()
            body = r.read()
            return r.status, json.loads(body) if r.status == 200 else body
        finally:
            conn.close()

    try:
        assert resolve(OLD) == (200, {"sid": NEW}), resolve(OLD)  # the stand-in id: the real session
        assert resolve(NEW) == (200, {"sid": NEW})  # a listed id is itself
        assert resolve("99999999-9999-9999-9999-999999999999")[0] == 404  # unknown
        assert resolve(NEVER)[0] == 404, "a shell tab's id never resolves to Claude Code started in it"
        assert resolve("")[0] == 404 and resolve("not-an-id")[0] == 404
        # a remote request that isn't from a paired device gets nothing
        assert resolve(OLD, {"Host": "test.invalid", "X-Forwarded-Proto": "https"})[0] == 403
    finally:
        httpd.shutdown()
lists[0] = [real, other]
print("GET /api/resolve: ok")

# sessions() does the move itself once the real session shows up, and lists it with the moved state
server.save_state({"sessions": {OLD: {"title": "Renamed while starting"}}, "queue": {}})
calls = []


def fake_uncached():
    calls.append(1)
    st = server.load_state()
    return [dict(real, tab_title=(st["sessions"].get(NEW) or {}).get("title", "")), other]


server._sessions_uncached = fake_uncached
server.sessions = orig_sessions
server.invalidate_sessions()
got = server.sessions(max_age=0)
assert got[0]["tab_title"] == "Renamed while starting", got
assert server.load_state()["sessions"] == {NEW: {"title": "Renamed while starting"}}
print("sessions() hands the state over: ok")
