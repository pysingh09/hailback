"""The read-aloud hook adds its note only while Hailback reads replies aloud (the flag file exists).
Run: python tools/test_voice_hook.py   (CI: Linux, macOS, Windows)"""
import json, os, subprocess, sys, tempfile

here = os.path.dirname(os.path.abspath(__file__))
home = tempfile.mkdtemp()
env = dict(os.environ, HOME=home, USERPROFILE=home)


def run():
    r = subprocess.run([sys.executable, os.path.join(here, "voice_hook.py")], input='{"prompt": "hi"}',
                       capture_output=True, text=True, env=env, timeout=30)
    assert r.returncode == 0, r.stderr
    return r.stdout.strip()


assert run() == "", "off: adds nothing"
os.makedirs(os.path.join(home, ".config", "hailback"))
open(os.path.join(home, ".config", "hailback", "voice-summary-on"), "w").close()
out = json.loads(run())["hookSpecificOutput"]
assert out["hookEventName"] == "UserPromptSubmit" and "Voice:" in out["additionalContext"], out
# the main chat is told what it is, by its id; no other chat is
sid = "11111111-2222-3333-4444-555555555555"
with open(os.path.join(home, ".config", "hailback", "main-chat.json"), "w") as f:
    json.dump({"session_id": sid}, f)
env.pop("HAILBACK_MAIN", None)


def said_to(s):
    r = subprocess.run([sys.executable, os.path.join(here, "voice_hook.py")], input=json.dumps({"session_id": s}), capture_output=True, text=True, env=env, timeout=30)
    return json.loads(r.stdout)["hookSpecificOutput"]["additionalContext"]


assert "main chat" in said_to(sid) and "hb.py" in said_to(sid) and "Voice:" in said_to(sid)
assert "main chat" not in said_to(sid.replace("1", "2"))
print("voice hook: ok")
