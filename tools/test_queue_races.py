"""A queued message is typed into its tab once: "Send now" and the queue worker can't both type it, a send that may
have typed it (timeout, error midway, server stopped) is held instead of retyped, and two senders never type into
the same tab at the same time.
Run: python tools/test_queue_races.py   (uses a throwaway HOME and a fake send; nothing is typed anywhere)"""
import os
import sys
import tempfile
import threading
import time
from pathlib import Path

HOME = tempfile.mkdtemp(prefix="hb-queue-test-")
os.environ.update(HOME=HOME, USERPROFILE=HOME, DASH_CONFIG=os.devnull)
sys.argv = ["server.py", "7799", "--test"]
sys.path.insert(0, str(Path(__file__).resolve().parent.parent))
import server  # noqa: E402

server.STATE_FILE = os.path.join(HOME, "state.json")
server.EVENTS_FILE = os.path.join(HOME, "events.json")
server._log = lambda line: None
server._menu_on_screen = lambda x: False
SID = "12345678-1234-1234-1234-123456789abc"
TTY = "win:990" if os.name == "nt" else "/dev/ttys990"  # the shape the server accepts on this system
CHAT = {"session_id": SID, "state": "done", "tty": TTY, "agent": "shell"}
server._session_of = lambda sid, max_age=1.0: CHAT if sid == SID else None
server.sessions = lambda max_age=1.0: [CHAT]

calls, calls_lock = [], threading.Lock()
answer = {"res": "ok", "delay": 0.0, "raise": None}


def fake_send(tty, text):
    with calls_lock:
        calls.append(text)
    time.sleep(answer["delay"])
    if answer["raise"]:
        raise answer["raise"]
    return answer["res"]


server.send_text = fake_send


def reset(*texts, **extra):
    calls.clear()
    answer.update({"res": "ok", "delay": 0.0, "raise": None})
    with server._state_lock:
        st = server.load_state()
        st["queue"] = {SID: [{"id": f"q{i}", "text": t, "at": 1.0} for i, t in enumerate(texts)]} if texts else {}
        st.pop("queue_sending", None)
        st.update(extra)
        server.save_state(st)


def queue():
    return (server.load_state().get("queue") or {}).get(SID, [])


def tick(**state):
    """One queue-worker look at the chat, as if it has been idle long enough."""
    now = time.time()
    server.queue_tick(SID, queue(), {**CHAT, **state}, now, {SID: now - 60}, {}, {}, {})


# 1. the worker is typing the message when you press Send now on it: typed once
reset("hello")
answer["delay"] = 0.5
t = threading.Thread(target=tick)
t.start()
time.sleep(0.15)
r = server.queue_action(SID, "now", qid="q0")
t.join()
assert calls == ["hello"], calls
assert not r["ok"] and "already sent" in r["error"], r
assert queue() == [] and not server.load_state().get("queue_sending")
print("worker typing, then Send now: typed once: ok")

# 2. Send now is typing it when the worker looks: typed once
reset("hello")
answer["delay"] = 0.5
t = threading.Thread(target=lambda: server.queue_action(SID, "now", qid="q0"))
t.start()
time.sleep(0.15)
tick()
t.join()
assert calls == ["hello"], calls
print("Send now typing, then the worker: typed once: ok")

# 3. a working Claude Code chat (messages go straight in): the same, typed once
reset("steer")
answer["delay"] = 0.5
claude = {**CHAT, "agent": "claude-code", "state": "working"}
server.sessions = lambda max_age=1.0: [claude]
t = threading.Thread(target=lambda: server.queue_tick(SID, queue(), claude, time.time(), {}, {}, {}, {}))
t.start()
time.sleep(0.15)
r = server.queue_action(SID, "now", qid="q0")
t.join()
server.sessions = lambda max_age=1.0: [CHAT]
assert calls == ["steer"] and not r["ok"], (calls, r)
print("working agent, worker and Send now: typed once: ok")

# 4. a send that may have typed it (timeout): held at the front, the worker never retypes it, Send now does
reset("first", "second")
answer["res"] = f"{server.UNSURE}: the Mac didn't respond"
tick()
q = queue()
assert [x["text"] for x in q] == ["first", "second"] and q[0]["held"] and "respond" in q[0]["error"], q
answer["res"] = "ok"
for _ in range(3):
    tick()
assert calls == ["first"], calls  # nothing more typed: not "first" again, and not "second" ahead of it
r = server.queue_action(SID, "now", qid="q0")
assert r["ok"] and calls == ["first", "first"] and [x["text"] for x in queue()] == ["second"], (r, calls, queue())
tick()
assert calls == ["first", "first", "second"] and queue() == [], calls
print("unsure send is held, sent again only by Send now: ok")

# 5. an error midway through typing counts as unsure too
reset("boom")
answer["raise"] = RuntimeError("osascript went away")
tick()
assert queue()[0]["held"] and "RuntimeError" in queue()[0]["error"], queue()
print("an error while typing holds the message: ok")

# 6. a plain refusal (a menu is open, nothing typed) goes back unheld and is retried later
reset("later")
answer["res"] = "a menu is open in that tab: answer it first"
tick()
assert [x["text"] for x in queue()] == ["later"] and not queue()[0].get("held"), queue()
print("a refused send goes back to the queue for a retry: ok")

# 7. Hailback stopped while typing: the message comes back held at startup, before the rest of its queue
reset("next", queue_sending={"q9": {"sid": SID, "item": {"id": "q9", "text": "cut off", "at": 0.5}, "at": 2.0}})
assert server.queue_restore_sending() == 1
q = queue()
assert [x["text"] for x in q] == ["cut off", "next"] and q[0]["held"], q
assert "queue_sending" not in server.load_state()
assert server.queue_restore_sending() == 0
print("a message cut off by a stop is held at startup: ok")

# 8. cancelling a held message works, and the queue then carries on
r = server.queue_action(SID, "cancel", qid="q9")
assert r["ok"] and [x["text"] for x in queue()] == ["next"]
calls.clear()
tick()
assert calls == ["next"], calls
print("cancelling a held message lets the queue carry on: ok")

# 9. typing into one tab is one sender at a time (different tabs don't wait for each other)
server.TERMINAL = None            # the fallback below is the "backend": nothing reaches a real terminal
server._tmux_target = lambda a: None
active, peak, lock = {}, {}, threading.Lock()


def typing(tty, text):
    with lock:
        active[tty] = active.get(tty, 0) + 1
        peak[tty] = max(peak.get(tty, 0), active[tty])
        peak["all"] = max(peak.get("all", 0), sum(active.values()))
    time.sleep(0.2)
    with lock:
        active[tty] -= 1
    return "ok"


typing.__name__ = "send_text"
wrapped = server.terminal_action(typing)(typing)
threads = [threading.Thread(target=wrapped, args=(tty, "x")) for tty in (TTY, TTY, TTY, "/dev/ttys991")]
for t in threads:
    t.start()
for t in threads:
    t.join()
assert peak[TTY] == 1, peak
assert peak["all"] == 2, peak  # the other tab typed alongside
print("one sender at a time per tab: ok")

print("all queue race checks passed")
