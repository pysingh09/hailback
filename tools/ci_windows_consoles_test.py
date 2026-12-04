"""CI (Windows): other programs' consoles are listed and usable; needs-mac.ps1; the background service.
Consoles are opened with `start` (their launcher exits, like a window opened from Explorer)."""
import json, os, subprocess, sys, tempfile, time, urllib.request, uuid

HERE = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
work = tempfile.mkdtemp(prefix="hb ci ")  # a space in the folder on purpose
sys.argv = ["x", "7796"]; sys.path.insert(0, HERE)
import server, providers, winproc  # noqa: E402

server.CONFIG["show_idle_shells"] = True  # list idle shells too

# --- winproc and program names ---
assert winproc.cwd(os.getpid()).lower() == os.getcwd().rstrip("\\").lower(), (winproc.cwd(os.getpid()), os.getcwd())
assert "ci_windows_consoles_test" in winproc.cmdline(os.getpid())
assert providers._prog(r'"C:\Program Files\nodejs\node.exe" C:\u\npm\node_modules\@openai\codex\bin\codex.js') == "codex"
assert providers._prog(r'node C:\u\npm\node_modules\@google\gemini-cli\dist\index.js') == "gemini"
assert providers._prog(r'"C:\Program Files\PowerShell\7\pwsh.exe" -NoLogo') == "pwsh"
assert providers._prog(r'C:\Windows\system32\PING.EXE -t 127.0.0.1') == "ping"
print("winproc + program names: ok")


def open_console(title, command=""):
    script = f"$host.UI.RawUI.WindowTitle = '{title}'" + (f"; {command}" if command else "")
    subprocess.run(["cmd", "/c", "start", "", "/D", work, "powershell", "-NoLogo", "-NoProfile", "-NoExit", "-Command", script])


def find(title, secs=30, ready=lambda x: True):
    for _ in range(secs * 2):
        server._win_titles["t"] = 0
        server.invalidate_sessions()
        hit = next((x for x in server.sessions(max_age=0) if title in (x.get("tab_title") or "") or
                    title in server.terminal_tabs().get(x["tty"], "")), None)
        if hit and ready(hit):
            return hit
        time.sleep(0.5)
    print("consoles:", json.dumps({t: [r[3][:80] for r in c["procs"]] for t, c in providers.windows_consoles(0).items()}, indent=1))
    print("titles:", server.terminal_tabs())
    raise AssertionError(f"console {title!r} isn't listed")


open_console("hb-ci-shell")
shell = find("hb-ci-shell")
print("shell tab:", shell["tty"], shell["agent"], shell["program"], shell["cwd"], shell["state"])
assert shell["agent"] == "shell" and shell["program"] == "powershell", shell
assert os.path.normcase(os.path.expanduser(shell["cwd"])) == os.path.normcase(work), shell["cwd"]
assert server.send_text(shell["tty"], "Set-Content -LiteralPath typed.txt -Value ok") == "ok"
for _ in range(40):
    if os.path.exists(os.path.join(work, "typed.txt")):
        break
    time.sleep(0.25)
assert open(os.path.join(work, "typed.txt"), encoding="utf-8-sig").read().strip() == "ok"
print("shell tab: listed, folder, typing: ok")

open_console("hb-ci-ping", "ping -t 127.0.0.1")
ping = find("hb-ci-ping", ready=lambda x: x["program"] == "ping")  # the title is set before ping starts
print("ping tab:", ping["tty"], ping["program"], ping["state"], ping.get("last_cmd", ""))
assert ping["program"] == "ping" and ping["state"] == "working", ping
# a console whose tree holds a Claude Code session (here: pretend ping is one) is that session's, not a second chat
child = next(r[0] for r in providers.windows_consoles(0)[ping["tty"]]["procs"] if r[0] != int(ping["tty"][4:]))
assert all(x["tty"] != ping["tty"] for x in providers.other_tabs({f"win:{child}"}, server.terminal_tabs())), "claimed tab listed twice"
print("claimed consoles skipped: ok")
assert server.interrupt(ping["session_id"])["ok"]
for _ in range(40):
    server._win_titles["t"] = 0
    server.invalidate_sessions()
    now = next((x for x in server.sessions(max_age=0) if x["tty"] == ping["tty"]), None)
    if now and now["program"] == "powershell":
        break
    time.sleep(0.5)
assert now and now["program"] == "powershell", now
print("running program shown and Ctrl-C: ok")

assert server.end_session(shell["session_id"])["ok"] and server.end_session(ping["session_id"])["ok"]

# --- needs-mac.ps1 ---
sid, flags = str(uuid.uuid4()), tempfile.mkdtemp()
r = subprocess.run(["cmd", "/c", os.path.join(HERE, "bin", "needs-mac.cmd"), "Approve the prompt ü", sid],
                   env={**os.environ, "HAILBACK_FLAG_DIR": flags}, capture_output=True, text=True)
print(r.stdout.strip(), r.stderr.strip())
f = json.load(open(os.path.join(flags, f"{sid}.json"), encoding="utf-8-sig"))
assert f["reason"] == "Approve the prompt ü" and abs(f["ts"] - time.time()) < 60, f
print("needs-mac.ps1: ok")

# --- background service ---
ps = ["powershell", "-NoProfile", "-ExecutionPolicy", "Bypass", "-File", os.path.join(HERE, "windows", "install-service.ps1")]
r = subprocess.run(ps + ["-Port", "7797"], capture_output=True, text=True)
print(r.stdout, r.stderr)
assert r.returncode == 0


def answers(port, secs):
    for _ in range(secs * 2):
        try:
            return urllib.request.urlopen(f"http://127.0.0.1:{port}/", timeout=2).status == 200
        except OSError:
            time.sleep(0.5)
    return False


task = subprocess.run(["schtasks", "/Query", "/TN", "Hailback", "/V", "/FO", "LIST"], capture_output=True, text=True).stdout
assert "run-server.pyw" in task, task
started = answers(7797, 30)
print("started by Task Scheduler:", started)
if not started:  # CI has no signed-in desktop session for the task to run in: check the launcher itself
    pyw = os.path.join(os.path.dirname(sys.executable), "pythonw.exe")
    subprocess.Popen([pyw, os.path.join(HERE, "windows", "run-server.pyw"), "7797"])
    assert answers(7797, 30), "run-server.pyw didn't start the server"
log = os.path.join(os.environ["LOCALAPPDATA"], "Hailback", "hailback.log")
assert "7797" in open(log, encoding="utf-8").read(), "nothing in the log"
r = subprocess.run(ps + ["-Uninstall"], capture_output=True, text=True)
print(r.stdout, r.stderr)
assert not subprocess.run(["schtasks", "/Query", "/TN", "Hailback"], capture_output=True).returncode == 0, "task still there"
time.sleep(2)
assert not answers(7797, 2), "server still running after -Uninstall"
print("service install / start / uninstall: ok")
print("ALL OK")
