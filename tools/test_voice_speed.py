"""What keeps the wait before a reply is read aloud short: the voice service makes all speech in one thread, and the
session list is fresh as soon as a chat's status changes. No voice model needed (a pretend one is used)."""
import json, os, sys, tempfile, threading, time, types, urllib.error, urllib.request
from http.server import ThreadingHTTPServer
from unittest.mock import patch

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
sys.path[:0] = [ROOT, os.path.join(ROOT, "tools")]
home = tempfile.mkdtemp()

# ---- the voice service ----
threads, busy = [], []


class Kokoro:
    def __init__(self, *a):
        pass

    def get_voices(self):
        return ["af_bella", "bf_emma", "hf_alpha"]

    def create(self, text, voice, speed, lang):
        assert not busy, "two at once"
        busy.append(1)
        threads.append(threading.get_ident())
        time.sleep(0.02)
        busy.pop()
        if text == "fail":
            raise ValueError("no")
        return f"{text}|{voice}|{lang}", 24000


open(os.path.join(home, "kokoro-v1.0.int8.onnx"), "w").close()
fake = {"numpy": types.ModuleType("numpy"), "kokoro_onnx": types.ModuleType("kokoro_onnx")}
fake["kokoro_onnx"].Kokoro = Kokoro
with patch.dict(sys.modules, fake), patch.object(sys, "argv", ["kokoro_server.py", home]):
    import kokoro_server as ks
ks.wav_bytes = lambda samples, rate: samples.encode()
threading.Thread(target=ks.worker, daemon=True).start()
httpd = ThreadingHTTPServer(("127.0.0.1", 0), ks.H)
threading.Thread(target=httpd.serve_forever, daemon=True).start()


def say(text, voice="af_bella"):
    r = urllib.request.Request(f"http://127.0.0.1:{httpd.server_port}/tts", json.dumps({"text": text, "voice": voice}).encode())
    return urllib.request.urlopen(r, timeout=10).read().decode()


got = {}
ts = [threading.Thread(target=lambda i=i: got.update({i: say(f"line {i}")})) for i in range(4)]
[t.start() for t in ts]
[t.join() for t in ts]
assert got == {i: f"line {i}|af_bella|en-us" for i in range(4)}, got    # each request gets its own speech
assert say("hello", "bf_emma") == "hello|bf_emma|en-gb"
try:
    say("fail")
    raise SystemExit("a failure must be reported")
except urllib.error.HTTPError as e:
    assert e.code == 500
assert say("after") == "after|af_bella|en-us"                            # and the worker lives on
assert len(set(threads)) == 1, "speech must be made in one thread"
httpd.shutdown()
print("voice service: one worker: ok")

# ---- the session list ----
with patch.dict(os.environ, {"HOME": home, "USERPROFILE": home, "DASH_CONFIG": os.devnull}), patch.object(sys, "argv", ["server.py"]):
    import server
server.SESS_DIR = os.path.join(home, "sessions")
os.makedirs(server.SESS_DIR)
f = os.path.join(server.SESS_DIR, "1.json")
made = []
server._sessions_uncached = lambda: made.append(1) or []


def status(s, at):
    with open(f, "w") as h:
        json.dump({"status": s}, h)
    os.utime(f, ns=(at, at))


status("busy", 10**18)
for _ in range(20):
    server.sessions(max_age=60)
assert len(made) == 1, made                                              # from memory while nothing changes
status("idle", 10**18 + 10**6)
server.sessions(max_age=60)
server.sessions(max_age=60)
assert len(made) == 2, made                                              # a finished chat shows at once, computed once
os.remove(f)
server.sessions(max_age=60)
assert len(made) == 3, made                                              # so does an ended one
print("session list: fresh when a chat's status changes: ok")

# ---- marked idle before the closing text is saved ----
import importlib  # noqa: E402
importlib.reload(server)  # its own _sessions_uncached again
server.SESS_DIR, server.PROJ_DIR = os.path.join(home, "sessions"), os.path.join(home, "projects")
os.makedirs(os.path.join(server.PROJ_DIR, "p"))
sid = "11111111-2222-4333-8444-555555555555"
tr = os.path.join(server.PROJ_DIR, "p", sid + ".jsonl")


def line(kind, content, stop=None):
    with open(tr, "a") as h:
        h.write(json.dumps({"type": kind, "message": {"role": kind, "content": content, "stop_reason": stop}}) + "\n")


def chat(status, ago=0.0):
    with open(f, "w") as h:
        json.dump({"pid": os.getpid(), "sessionId": sid, "status": status, "cwd": home, "statusUpdatedAt": (time.time() - ago) * 1000}, h)


def now():
    x = next(x for x in server.sessions(max_age=60) if x["session_id"] == sid)
    assert "settling" not in x
    return x["state"], x["last_reply"]


text = lambda t: [{"type": "text", "text": t}]  # noqa: E731
with patch.object(server, "terminal_tabs", dict), patch.object(server, "pid_ttys", dict), patch.object(server, "_not_a_chat", lambda pid: False):
    line("user", "do it")
    line("assistant", text("Looking first.") + [{"type": "tool_use", "id": "t", "name": "Bash", "input": {}}], "tool_use")
    line("user", [{"type": "tool_result", "tool_use_id": "t", "content": "ok"}])
    chat("busy")
    assert now()[0] == "working"
    chat("idle")
    assert now() == ("working", "Looking first."), now()                 # not "finished" with the older words
    line("assistant", [{"type": "thinking", "thinking": "hm"}], "end_turn")
    assert now()[0] == "working"
    line("assistant", text("Shall I install it?"), "end_turn")
    assert now()[0] == "needs_you", now()                                # at once, though the list is "60 s" fresh
    line("user", "again")
    chat("idle", ago=5)
    assert now()[0] != "working", now()                                  # never held for long
    chat("busy")
    line("user", text("[Request interrupted by user]"))
    chat("idle")
    assert now()[0] != "working", now()                                  # Esc: nothing more is coming
print("session list: finished only once the closing text is there: ok")
