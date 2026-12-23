"""The avatar's server side: feelings an agent sets, failed tools, and the hook note (only while the avatar shows).
Run: python tools/test_avatar.py   (CI: Linux, macOS, Windows)"""
import json, os, subprocess, sys, tempfile, time

here = os.path.dirname(os.path.abspath(__file__))
sys.argv = ["x", "7789"]
sys.path.insert(0, os.path.dirname(here))
import feelings, server  # noqa: E402

SID = "bc4ce82a-ddd4-4f50-9536-23dec722611f"
home = tempfile.mkdtemp()
env = dict(os.environ, HOME=home, USERPROFILE=home)
feelings.DIR = os.path.join(home, ".config", "hailback", "feelings")


def feel(*a):
    return subprocess.run([sys.executable, os.path.join(here, "feel.py"), *a], capture_output=True, text=True, env=env, timeout=30)


# feelings
assert feelings.read(SID) is None, "none set"
assert feel(SID, "curious", "0.9").returncode == 0
f = feelings.read(SID)
assert f["name"] == "curious" and f["strength"] == 0.9 and abs(f["at"] - time.time()) < 30, f
for bad in ((SID, "angry"), ("../../x", "warm"), (SID, "warm", "7"), (SID, "warm", "nan"), (SID, "warm", "x"), (SID,)):
    assert feel(*bad).returncode != 0, bad
assert os.listdir(feelings.DIR) == [SID + ".json"] and feelings.read(SID)["name"] == "curious", "a bad call writes nothing"
path = os.path.join(feelings.DIR, SID + ".json")
for junk in ("", "{", "[]", '{"name": "warm"}', '{"name": "angry", "strength": 1, "at": 1}', '{"name": [], "strength": 1, "at": 1}'):
    open(path, "w").write(junk)
    assert feelings.read(SID) is None, junk
os.utime(path, (1, 1))
other = SID.replace("bc", "aa", 1)
assert feelings.write(other, "warm") and os.listdir(feelings.DIR) == [other + ".json"], "old files go"


# failed tools
def result(error, text="boom", ts="2026-12-23T10:00:00.500Z"):
    return json.dumps({"type": "user", "timestamp": ts, "message": {"content": [
        {"type": "tool_result", "tool_use_id": "t", "is_error": error, "content": text}]}})


assert server.tool_failed_at([]) is None
assert server.tool_failed_at([result(True)]) == 1798020000.5
assert server.tool_failed_at([result(True), result(False)]) is None, "the newest result counts"
assert server.tool_failed_at([result(True), '{"type": "assistant"}', "{broken"]) == 1798020000.5
assert server.tool_failed_at([result(True, "The user doesn't want to proceed with this tool use.")]) is None, "you said no: not a failure"
assert server.tool_failed_at([result(True, ts="?")]) is None


# the tool running now
def use(i, name, step="m1"):
    return json.dumps({"type": "assistant", "message": {"id": step, "content": [{"type": "tool_use", "id": i, "name": name}]}})


def done(i):
    return json.dumps({"type": "user", "message": {"content": [{"type": "tool_result", "tool_use_id": i}]}})


say = json.dumps({"type": "assistant", "message": {"id": "m2", "content": [{"type": "text", "text": "hm"}]}})
you = json.dumps({"type": "user", "message": {"content": "hello"}})
for want, lines in (("Bash", [use("a", "Bash")]), (None, [use("a", "Bash"), done("a")]), (None, [use("a", "Bash"), done("a"), say]),
                    ("Bash", [use("a", "Bash"), use("b", "Read"), done("b")]), (None, [use("a", "Bash"), use("b", "Read"), done("b"), done("a")]),
                    ("Edit", [use("a", "Bash"), done("a"), use("c", "Edit", "m3")]), (None, [use("a", "Bash"), you]), (None, []), (None, ["{"]),
                    ("Bash", [use("a", "Bash"), '{"type": "system"}'])):
    assert server.tool_running(lines) == want, (want, lines)

# hook note
def hook(stdin=json.dumps({"prompt": "hi", "session_id": SID})):
    r = subprocess.run([sys.executable, os.path.join(here, "voice_hook.py")], input=stdin, capture_output=True, text=True, env=env, timeout=30)
    assert r.returncode == 0, r.stderr
    return json.loads(r.stdout)["hookSpecificOutput"]["additionalContext"] if r.stdout.strip() else ""


cfg = os.path.join(home, ".config", "hailback")
assert hook() == ""
open(os.path.join(cfg, "avatar-on"), "w").close()
n = hook()
assert "feel.py" in n and SID in n and "Voice:" not in n and all(x in n for x in feelings.NAMES), n
assert hook("not json") == "" and hook('{"session_id": "x; rm -rf"}') == "", "no usable session id: no note"
os.utime(os.path.join(cfg, "avatar-on"), (time.time() - 1000,) * 2)
assert hook() == "", "the app crashed: no note"
os.utime(os.path.join(cfg, "avatar-on"))
open(os.path.join(cfg, "voice-summary-on"), "w").close()
assert "Voice:" in hook() and "feel.py" in hook(), "both on: both notes"
print("avatar: ok")
