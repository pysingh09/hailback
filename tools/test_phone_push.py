"""Phone pushes only when you're away, only after a chat has waited long enough, bundled, at most 3 an hour.
Run: python tools/test_phone_push.py"""
import os, sys, time as real_time

sys.argv = ["x", "7789"]
sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
import server  # noqa: E402


class Stop(BaseException):
    pass


class World:
    """Fake clock, keyboard idle time, lock state and chats for one run of push_watcher."""
    def __init__(self):
        self.now, self.idle, self.locked, self.chats, self.sent = 1_000_000.0, 0, False, [], []
        self.steps = []

    # the parts of the time module push_watcher uses
    def time(self):
        return self.now

    def sleep(self, _):
        if not self.steps:
            raise Stop
        self.steps.pop(0)(self)

    def __getattr__(self, name):
        return getattr(real_time, name)


def chat(sid, state="needs_you", priority="", escalation=False, needs_mac=None):
    return {"session_id": sid, "state": state, "priority": priority, "pending_escalation": escalation,
            "needs_mac": needs_mac, "cwd": f"/x/{sid}", "muted": False, "since": 0}


def run(steps, chats_at_start=()):
    """steps: functions applied to the world between watcher ticks (each tick = one loop of push_watcher)."""
    w = World()
    w.chats = list(chats_at_start)
    w.steps = list(steps)
    server.time = w
    server.sessions = lambda: list(w.chats)
    server._idle_seconds = lambda: w.idle
    server.mac_locked = lambda: w.locked
    server._local_hour = lambda: 12
    server.load_state = lambda: {"sessions": {}, "away_after": 300}
    server.save_state = lambda st: None
    server.add_event = lambda *a, **k: None
    server.channels = lambda st: {"ntfy"}
    server.has_device = lambda st, kind: False
    server._log = lambda line: None
    server.deliver = lambda title, body, sid, **k: w.sent.append((title, body, k.get("device"))) or {"ntfy": 200}
    try:
        server.push_watcher()
    except Stop:
        pass
    return w.sent


def at(minutes, idle=None, locked=None, add=(), remove=()):
    def step(w):
        w.now = 1_000_000.0 + minutes * 60
        if idle is not None:
            w.idle = idle
        if locked is not None:
            w.locked = locked
        w.chats = [c for c in w.chats if c["session_id"] not in remove] + list(add)
    return step


fails = 0


def check(name, got, want):
    global fails
    ok = got == want
    fails += not ok
    print(("ok   " if ok else "FAIL ") + name + ("" if ok else f": got {got!r}, want {want!r}"))


# 1. At the laptop the whole time: a question waits 30 minutes, the phone never hears of it.
sent = run([at(0), at(0.1, add=[chat("a")])] + [at(m, idle=20) for m in range(1, 31)])
check("at the laptop: no phone push", sent, [])

# 2. Away: a plain question reaches the phone after 15 minutes, once.
sent = run([at(0), at(0.1, idle=400, add=[chat("a")])] + [at(m, idle=400 + m * 60) for m in range(1, 31)])
check("away, question: one push", len(sent), 1)
check("away, question: names the chat", sent[0][0], "Claude needs your answer")

steps = [at(0), at(0.1, idle=400, add=[chat("a")])] + [at(m, idle=400 + m * 60) for m in range(1, 14)]
check("away, question: nothing before 15 minutes", run(steps), [])

# 3. Away: a blocked tool (approval) reaches the phone after 5 minutes, not before.
steps = [at(0), at(0.1, idle=400, add=[chat("a", state="approval")])] + [at(m, idle=400 + m * 60) for m in range(1, 5)]
check("away, approval: nothing before 5 minutes", run(steps), [])
sent = run(steps + [at(5.2, idle=800)])
check("away, approval: push at 5 minutes", [s[0] for s in sent], ["Claude needs approval"])

# 4. You come back before it's due: no phone push, even later while you stay.
steps = [at(0), at(0.1, idle=400, add=[chat("a")]), at(10, idle=1000), at(11, idle=5)] + [at(m, idle=30) for m in range(12, 40)]
check("back before it was due: no phone push", run(steps), [])

# 5. Several due at once: one push, "2 chats need you".
steps = [at(0), at(0.1, idle=400, add=[chat("a", state="approval"), chat("b", state="approval")]), at(6, idle=800)]
sent = run(steps)
check("two due together: one bundled push", [s[0] for s in sent], ["2 chats need you"])

# 6. Hourly cap: 4 separate waits in one hour, only 3 pushes; P0 still gets through.
steps = [at(0)]
for i, sid in enumerate("abcd"):
    steps += [at(i * 10 + 0.1, idle=4000, add=[chat(sid, state="approval")]), at(i * 10 + 6, idle=4000),
              at(i * 10 + 7, idle=4000, remove=[sid])]
steps += [at(45, idle=4000, add=[chat("p", priority="P0")]), at(46.5, idle=4000)]
sent = run(steps)
check("hourly cap: 3 pushes, then only the P0", len(sent), 4)
check("hourly cap: the 4th is the P0", "(P0)" in sent[-1][0], True)

# 7. An escalation the agent marked P2 never reaches the phone.
steps = [at(0), at(0.1, idle=4000, add=[chat("a", priority="P2", escalation=True)])] + [at(m, idle=4000) for m in range(1, 60, 5)]
check("P2 escalation: never the phone", run(steps), [])

# 8. P0: away a minute and waiting a minute is enough.
steps = [at(0), at(0.1, idle=70, add=[chat("a", priority="P0")]), at(1.2, idle=140)]
check("P0: push after a minute away", len(run(steps)), 1)

# 9. A "needs your Mac" flag counts as urgent (5 minutes), with its reason.
mf = {"reason": "Turn on screen recording", "since": 1, "remind": False}
steps = [at(0), at(0.1, idle=400, add=[chat("a", needs_mac=mf)]), at(5.2, idle=800)]
sent = run(steps)
check("needs-mac: push at 5 minutes with the reason", "Turn on screen recording" in (sent[0][1] if sent else ""), True)

server.time = real_time
sys.exit(1 if fails else 0)
