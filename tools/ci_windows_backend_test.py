"""CI (Windows): Hailback's own terminal actions against a real console registered like a Claude Code session."""
import json, os, subprocess, sys, tempfile, time, uuid

HERE = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
home = os.path.expanduser("~")
work = tempfile.mkdtemp()
ps = subprocess.Popen(["powershell", "-NoLogo", "-NoProfile", "-NoExit"], cwd=work, creationflags=0x10)
time.sleep(5)
sid = str(uuid.uuid4())
sess_dir = os.path.join(home, ".claude", "sessions"); os.makedirs(sess_dir, exist_ok=True)
now = int(time.time() * 1000)
json.dump({"pid": ps.pid, "sessionId": sid, "cwd": work, "status": "idle", "kind": "interactive", "name": "ci",
           "startedAt": now, "updatedAt": now, "statusUpdatedAt": now, "version": "ci"},
          open(os.path.join(sess_dir, f"{ps.pid}.json"), "w"))

sys.argv = ["x", "7799"]; sys.path.insert(0, HERE)
import server  # noqa: E402

assert server.TERMINAL == "windows-console", server.TERMINAL
s = next((x for x in server.sessions(max_age=0) if x["session_id"] == sid), None)
assert s, "the console isn't listed as a session"
assert s["tty"] == f"win:{ps.pid}", s["tty"]
print("listed as", s["tty"], "| title:", repr(server.terminal_tabs().get(s["tty"], ""))[:60])

def wait_file(name, secs=15):
    p = os.path.join(work, name)
    for _ in range(secs * 4):
        if os.path.exists(p):
            time.sleep(0.3)
            return open(p, encoding="utf-8-sig").read().strip()
        time.sleep(0.25)
    raise AssertionError(f"{name} never appeared; screen:\n" + server.providers.screen_text(s["tty"], 40, max_age=0))

res = server.send_text(s["tty"], "Set-Content -Encoding utf8 -LiteralPath sent.txt -Value 'from Hailback ü'")
assert res == "ok", res
assert wait_file("sent.txt") == "from Hailback ü"
print("send_text: ok")

screen = server.providers.screen_text(s["tty"], 40, max_age=0)
assert "sent.txt" in screen, screen
print("screen_text: ok,", len(screen.splitlines()), "lines")

assert server.press_keys(sid, "esc")["ok"], "press_keys esc"
assert server.press_keys(sid, "x")["ok"] and server.press_keys(sid, "backspace")["ok"], "letter + backspace"
print("press_keys: ok")

server.send_text(s["tty"], "ping -t 127.0.0.1")
time.sleep(3)
r = server.interrupt(sid)
assert r["ok"], r
for _ in range(60):  # wait for PowerShell's prompt to come back before typing the next command
    last = [l for l in server.providers.screen_text(s["tty"], 40, max_age=0).splitlines() if l.strip()][-1:]
    if last and last[0].startswith("PS ") and last[0].rstrip().endswith(">"):
        break
    time.sleep(0.25)
assert ps.poll() is None, "PowerShell exited"
assert server.send_text(s["tty"], "Set-Content -LiteralPath after.txt -Value ok") == "ok"
assert wait_file("after.txt") == "ok"
print("interrupt (Ctrl-C): ok")

r = server.end_session(sid)
assert r["ok"], r
time.sleep(2)
assert ps.poll() is not None, "end_session didn't end the process"
print("end_session: ok")
print("windows backend: all checks passed")
