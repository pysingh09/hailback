"""The state file (pins, queue, paired devices, push subscriptions) is never lost to a damaged file, and it and its
copies are private (0600). A bad "needs your Mac" flag file can't break the session list.
Run: python tools/test_state_file.py   (uses a throwaway HOME; never the real state file)"""
import json
import os
import stat
import sys
import tempfile
import threading
import time
from pathlib import Path

HOME = tempfile.mkdtemp(prefix="hb-state-test-")
os.environ.update(HOME=HOME, USERPROFILE=HOME, DASH_CONFIG=os.devnull)
sys.argv = ["server.py", "7799", "--test"]
sys.path.insert(0, str(Path(__file__).resolve().parent.parent))
import server  # noqa: E402

assert server.STATE_FILE.startswith(HOME), server.STATE_FILE  # never the real file
POSIX = os.name != "nt"


def mode(path):
    return stat.S_IMODE(os.stat(path).st_mode)


def fresh(name):
    d = Path(HOME) / name
    d.mkdir()
    server.STATE_FILE = str(d / "state.json")
    return d


def save(st):
    with server._state_lock:
        server.save_state(st)


DEVICES = {"abc123": {"id": "d1", "name": "Phone", "expires": 9e12}}

# 1. a new state file and its backup are private, and the backup is the version before the last save
d = fresh("new")
save({"paired_devices": DEVICES, "n": 1})
assert not os.path.exists(server.STATE_FILE + ".bak")
save({"paired_devices": DEVICES, "n": 2})
assert json.load(open(server.STATE_FILE))["n"] == 2
assert json.load(open(server.STATE_FILE + ".bak"))["n"] == 1
if POSIX:
    assert mode(server.STATE_FILE) == 0o600, oct(mode(server.STATE_FILE))
    assert mode(server.STATE_FILE + ".bak") == 0o600
assert not [p for p in os.listdir(d) if p.endswith(".tmp")], os.listdir(d)
print("new state file and backup are private: ok")

# 2. a damaged file (cut short mid-write): the last good copy is used, saved back, and the damaged one is kept
for damage in (b'{"paired_devices": {"abc', b"", b"[1, 2]", b"\xff\xfe not utf-8"):
    d = fresh(f"cut-{len(os.listdir(HOME))}")
    save({"paired_devices": DEVICES, "n": 1})
    save({"paired_devices": DEVICES, "n": 2})  # .bak now holds n=1, the file n=2
    Path(server.STATE_FILE).write_bytes(damage)
    st = server.load_state()
    assert st["paired_devices"] == DEVICES, (damage, st)
    st["sessions"]["x"] = {"seen": 1}  # what push_watcher does within seconds of starting
    save(st)
    now = json.load(open(server.STATE_FILE))
    assert now["paired_devices"] == DEVICES and now["sessions"] == {"x": {"seen": 1}}, now
    aside = [p for p in os.listdir(d) if ".corrupt-" in p]
    assert len(aside) == 1 and (d / aside[0]).read_bytes() == damage, aside
    assert json.load(open(server.STATE_FILE + ".bak"))["n"] == 1  # a damaged file never replaces the good backup
    if POSIX:
        assert mode(d / aside[0]) == 0o600
print("damaged state file: devices kept from the backup, damaged copy set aside: ok")

# 3. damaged and no backup: starts empty, but the damaged bytes are kept for recovery by hand
d = fresh("nobak")
Path(server.STATE_FILE).write_bytes(b'{"paired_devices": ')
st = server.load_state()
assert st["sessions"] == {} and "paired_devices" not in st
save(st)
aside = [p for p in os.listdir(d) if ".corrupt-" in p]
assert len(aside) == 1 and (d / aside[0]).read_bytes() == b'{"paired_devices": ', aside
assert not os.path.exists(server.STATE_FILE + ".bak")  # nothing good to back up
print("damaged with no backup: damaged copy kept, not overwritten: ok")

# 4. a file written before Hailback kept it private (0644) becomes 0600 at startup and on the next save
if POSIX:
    d = fresh("old")
    Path(server.STATE_FILE).write_text('{"push": true}')
    os.chmod(server.STATE_FILE, 0o644)
    server.make_private(server.STATE_FILE)
    assert mode(server.STATE_FILE) == 0o600
    os.chmod(server.STATE_FILE, 0o644)
    save(server.load_state())
    assert mode(server.STATE_FILE) == 0o600 and mode(server.STATE_FILE + ".bak") == 0o600
    print("an old world-readable state file is made private: ok")

# 5. many writers (under the lock) while readers read: a reader never sees a broken file, no temp files are left
d = fresh("busy")
save({"n": 0})
bad, stop = [], threading.Event()


def reader():
    while not stop.is_set():
        try:
            json.loads(server.read_shared(server.STATE_FILE))
            time.sleep(0.001)
        except FileNotFoundError:
            bad.append("missing")
        except ValueError as e:
            bad.append(repr(e))


def writer(k):
    for i in range(40):
        with server._state_lock:
            st = server.load_state()
            st[f"w{k}"] = i
            server.save_state(st)


readers = [threading.Thread(target=reader) for _ in range(2)]
writers = [threading.Thread(target=writer, args=(k,)) for k in range(4)]
for t in readers + writers:
    t.start()
for t in writers:
    t.join()
stop.set()
for t in readers:
    t.join()
assert not bad, bad[:3]
assert all(json.load(open(server.STATE_FILE))[f"w{k}"] == 39 for k in range(4))
assert not [p for p in os.listdir(d) if p.endswith(".tmp")], os.listdir(d)
# a file that's locked for a moment (Windows, while it's being replaced) isn't a damaged one
real_open, real_name, tries = open, os.name, []
def locked(path, *a, **k):
    if str(path) == server.STATE_FILE and len(tries) < 3:
        tries.append(1)
        raise PermissionError(13, "locked")
    return real_open(path, *a, **k)
server.open, server.os.name = locked, "nt"
try:
    assert server.load_state()["w0"] == 39 and len(tries) == 3
finally:
    del server.open
    server.os.name = real_name
print("concurrent saves: always a whole file, nothing lost: ok")

# 6. the inbox (events) file is private too
server.EVENTS_FILE = str(d / "events.json")
server.add_event({"session_id": "s1", "cwd": "/x/proj"}, "needs_you")
assert server.load_events()[0]["sid"] == "s1"
if POSIX:
    assert mode(server.EVENTS_FILE) == 0o600
print("events file is private: ok")

# 7. a hand-written or damaged "needs your Mac" flag file is ignored, not an error for the whole list
server.FLAG_DIR = str(d / "flags")
os.makedirs(server.FLAG_DIR)
sid = "12345678-1234-1234-1234-123456789abc"
for content in ('{"reason": "x", "ts": "soon"}', '{"reason": "x", "ts": null}', '{"reason": "x", "ts": [1]}'):
    Path(server.FLAG_DIR, f"{sid}.json").write_text(content)
    assert server.mac_flag(sid, 0) is None, content
Path(server.FLAG_DIR, f"{sid}.json").write_text('{"reason": "Allow it in System Settings", "ts": 100}')
assert server.mac_flag(sid, 50)["since"] == 100.0
assert server.mac_flag(sid, "bad") is None
print("bad flag files are ignored: ok")

# 8. "does the last reply ask you something": not for a ? inside code or a link
assert server.asks_you("Shall I run the tests?")
assert not server.asks_you("Done. See https://example.com/a?b=1 for the report.")
assert not server.asks_you("Fixed `x = a ? b : c` in the parser.")
assert not server.asks_you("Done:\n```js\nconst y = ok ? 1 : 2;\n```\nAll tests pass.")
assert server.classify("idle", False, "Want me to push it?") == "needs_you"
assert server.classify("idle", False, "Pushed to https://x.test/pr?id=3") == "done"
print("question detection ignores code and links: ok")

print("all state file checks passed")
