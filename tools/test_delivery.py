"""A message that got no answer: the app can ask what became of it and send it again with the same key, and it is typed once,
also when the server was restarted in between. And "Show all it said" gives the answer of that card, never a newer one.
Run: python tools/test_delivery.py"""
import http.client, json, os, stat, sys, tempfile, threading, time
from pathlib import Path
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))
tmp = tempfile.TemporaryDirectory()
os.environ.update(HOME=tmp.name, USERPROFILE=tmp.name, DASH_CONFIG=os.devnull, HAILBACK_SENT=os.path.join(tmp.name, "sent", "d.jsonl"))
sys.argv = ["x", "7789"]
import desk, sentonce, server  # noqa: E402

PATH = os.environ["HAILBACK_SENT"]
K = "req-" + "a" * 12
t0 = time.time()

# --- the memory itself ---
o = sentonce.Once(PATH)
assert not os.path.exists(PATH)                                              # nothing sent, nothing written
assert o.look(K, time.time())["state"] == "unknown" and o.look(K, t0 - 60)["state"] == "expired"  # before it kept anything: it can't know
e, new = o.claim(K)
assert new and o.claim(K) == (e, False) and o.look(K, t0)["state"] == "working"
o.finish(K, 200, json.dumps({"ok": True, "queued": True, "sid": "s", "text": "secret words"}))
assert o.look(K, t0) == {"state": "done", "resp": {"ok": True, "queued": True, "sid": "s", "text": "secret words"}}
again = sentonce.Once(PATH)                                                   # restarted
assert again.look(K, t0) == {"state": "done", "resp": {"ok": True, "queued": True, "sid": "s"}} and not again.claim(K)[1]
assert "secret" not in open(PATH).read()                                      # never the words
if os.name != "nt":
    assert stat.S_IMODE(os.stat(PATH).st_mode) == 0o600
again.claim("req-cut-000001")                                                 # stopped while it was being sent
third = sentonce.Once(PATH)
e, new = third.claim("req-cut-000001")
assert not new and third.look("req-cut-000001", t0)["state"] == "cut" and json.loads(e["resp"][1])["unsure"] is True  # it may have arrived: not done again
assert third.look("req-other-0001", time.time() - 3600)["state"] == "unknown"  # everything since yesterday is known now
assert third.look("req-other-0001", time.time() - 2 * 86400)["state"] == "expired"
third.claim("req-err-000001"); third.finish("req-err-000001", 500, '{"ok": false}')
assert third.look("req-err-000001", t0)["state"] == "cut"                     # it broke half way
with open(PATH, "a") as f:
    f.write('{"k": "req-half')                                                # the last line cut off by a stop
fourth = sentonce.Once(PATH)
assert fourth.look(K, t0)["state"] == "done" and fourth.look("req-x-00000001", time.time() - 3600)["state"] == "unknown"
open(PATH, "w").write('broken\n{"k": 1}\n\n[]\n' + json.dumps({"k": K, "t": t0}) + "\n" * 3 + json.dumps({"k": "req-b", "t": t0}) + "\n")
fifth = sentonce.Once(PATH)
assert fifth.look("req-x-00000001", t0 - 60)["state"] == "expired"            # part of it is lost: never "it didn't arrive"
with patch.object(sentonce, "MOST", 5):
    six = sentonce.Once(os.path.join(tmp.name, "six.jsonl"))
    for i in range(9):
        six.claim(f"req-{i:08d}"); six.finish(f"req-{i:08d}", 200, '{"ok": true}'); time.sleep(0.002)
    assert len(six.kept) <= 6 and six.look("req-00000000", t0)["state"] == "expired"  # pushed out: it can't know
nowhere = sentonce.Once(os.path.join(os.devnull, "x", "y.jsonl"))
assert nowhere.claim(K)[1] and not nowhere.claim(K)[1]                        # a disk that can't be written: known until a restart
print("deliveries are remembered: ok")

# --- the real server: typed once, whatever gets lost ---
os.remove(PATH)
server.SENT = sentonce.Once(PATH)
calls, hold = [], threading.Event()
SID = "11111111-2222-3333-4444-555555555555"
s = {"session_id": SID, "agent": "claude-code", "state": "done", "tty": "/dev/ttys999", "last_reply": "Hi", "last_prompt_ts": 1}


def slow(tty, text):
    calls.append(text)
    hold.wait(5)
    return "ok"


server.send_text, server._session_of, server.invalidate_sessions = slow, lambda sid, max_age=1.0: s, lambda: None
LOCAL = {"Host": "localhost:7788", "Origin": "http://localhost:7788", "X-Dash": "1", "Content-Type": "application/json"}
with server.ThreadingHTTPServer(("127.0.0.1", 0), server.H) as httpd:
    threading.Thread(target=httpd.serve_forever, daemon=True).start()

    def ask(method, path, body=None, key=None, timeout=20):
        c = http.client.HTTPConnection("127.0.0.1", httpd.server_port, timeout=timeout)
        try:
            c.request(method, path, json.dumps(body) if body else None, {**LOCAL, **({"X-Hb-Req": key} if key else {})})
            return json.loads(c.getresponse().read())
        finally:
            c.close()

    fate = lambda key: ask("GET", f"/api/delivered?key={key}&at={time.time()}")["state"]
    msg = {"sid": SID, "text": "fix it", "view": server.voicectl.view(s)}
    try:
        ask("POST", "/api/voice/send", msg, "req-lost-0001", timeout=0.4)      # the app gives up before the answer comes
        raise AssertionError("it should have timed out")
    except (TimeoutError, OSError):
        pass
    assert fate("req-lost-0001") == "working" and fate("req-never-001") == "unknown"
    hold.set()
    end = time.time() + 5
    while fate("req-lost-0001") != "done" and time.time() < end:
        time.sleep(0.02)
    assert ask("POST", "/api/voice/send", msg, "req-lost-0001")["ok"] and calls == ["fix it"]
    server.SENT = sentonce.Once(PATH)                                         # and after a restart
    assert ask("POST", "/api/voice/send", msg, "req-lost-0001")["ok"] and calls == ["fix it"]
    s["state"] = "working"                                                    # a busy chat looks the same after it's queued: only the key stops a second one
    msg["view"] = server.voicectl.view(s)
    server.queue_action = lambda sid, action, text="", qid="": calls.append(text) or {"ok": True}
    for _ in range(3):
        assert ask("POST", "/api/voice/send", msg, "req-queue-001")["queued"]
    assert calls == ["fix it"] * 2
    server.queue_action = lambda *a, **k: 1 / 0
    ask("POST", "/api/voice/send", msg, "req-crash-001")
    assert fate("req-crash-001") == "cut" and ask("POST", "/api/voice/send", msg, "req-crash-001")["unsure"] is True
    # who may ask: only this computer, like the Desk itself
    with patch.object(server.H, "_local", lambda self: False), patch.object(server.H, "_authed", lambda self: True):
        assert ask("GET", f"/api/delivered?key=req-lost-0001&at={t0}")["ok"] is False and ask("GET", f"/api/desk/answer?sid={SID}&reply=x")["ok"] is False
    httpd.shutdown()
print("sent once: ok")

# --- all of the answer a card is about ---
def line(kind, content, **k):
    return json.dumps({"type": kind, "timestamp": "2026-01-01T00:00:00Z", "message": {"content": content}, **k})


text = lambda t: [{"type": "text", "text": t}]
first = [line("user", "fix the header"), line("assistant", text("Looking.")), line("assistant", [{"type": "tool_use", "id": "1", "name": "Bash", "input": {}}]),
         line("user", [{"type": "tool_result", "tool_use_id": "1", "content": "ok"}]), line("assistant", text("The header is fixed.")), line("assistant", text("Two tests were skipped.\nVoice: It's fixed."))]
later = [line("user", "and the footer"), line("assistant", text("The footer is fixed too."))]


def card_id(lines):  # as the chat list makes it
    info = {"last_prompt": "", "last_reply": "", "last_tool": "", "choices": [], "pending_tool": None}
    server._scan(lines, info)
    return desk.reply_key(info)


a, b = card_id(first), card_id(first + later)
folder = os.path.join(server.PROJ_DIR, "-x")
os.makedirs(folder)
log = os.path.join(folder, SID + ".jsonl")
open(log, "w").write("\n".join(first + later) + "\n")
assert a != b and server.desk_answer(SID, a) == {"ok": True, "text": "The header is fixed.\n\nTwo tests were skipped."}, server.desk_answer(SID, a)
assert server.desk_answer(SID, b)["text"] == "The footer is fixed too."
no = server.desk_answer(SID, "ffffffffffff")
assert not no["ok"] and "any more" in no["error"] and "text" not in no           # never another answer in its place
assert not server.desk_answer(SID, "")["ok"] and not server.desk_answer("../../x", a)["ok"]
open(log, "a").write("\n".join([line("user", "go"), line("assistant", text("Starting.")), line("assistant", [{"type": "tool_use", "id": "2", "name": "Bash", "input": {}}])]) + "\n")
s.update(session_id=SID); server._session_of = lambda sid, max_age=1.0: None
assert "ended" in server.desk_answer(SID.replace("1", "9"), a)["error"] and server.desk_answer(SID, a)["ok"]  # the chat is closed: its log is still there
print("the card's own answer: ok")
tmp.cleanup()
