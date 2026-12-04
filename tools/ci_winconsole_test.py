"""CI (Windows): drive a real PowerShell console with winconsole.py, the way Hailback drives an agent's console."""
import os, subprocess, sys, tempfile, time

HERE = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
CREATE_NEW_CONSOLE, DETACHED_PROCESS = 0x10, 0x8
work = tempfile.mkdtemp()
ps = subprocess.Popen(["powershell", "-NoLogo", "-NoProfile", "-NoExit"], cwd=work, creationflags=CREATE_NEW_CONSOLE)
time.sleep(5)


def helper(*args, stdin=None):
    r = subprocess.run([sys.executable, os.path.join(HERE, "winconsole.py"), *map(str, args)], input=stdin,
                       capture_output=True, creationflags=DETACHED_PROCESS, timeout=30)
    out = r.stdout.decode("utf-8", "replace")
    assert r.returncode == 0, f"{args[0]} failed: {r.stderr.decode('utf-8', 'replace')}"
    return out


def wait_file(name, secs=15):
    p = os.path.join(work, name)
    for _ in range(secs * 4):
        if os.path.exists(p):
            time.sleep(0.3)
            return open(p, encoding="utf-8-sig").read().strip()
        time.sleep(0.25)
    raise AssertionError(f"{name} never appeared; screen:\n" + helper("read", ps.pid))


tricky = 'hello ; & % "q" ü'
# 1. type a command (from stdin, like the server) and press Enter
helper("type", ps.pid, "-", stdin=f"Set-Content -Encoding utf8 -LiteralPath typed.txt -Value '{tricky}'".encode())
helper("keys", ps.pid, "enter")
got = wait_file("typed.txt")
assert got == tricky, f"typed text arrived as {got!r}"
print("type + Enter: ok, text intact")

# 2. read the screen back
screen = helper("read", ps.pid)
assert "Set-Content" in screen, screen
assert "PS " in screen, screen
print("read screen: ok,", len(screen.splitlines()), "lines")
tail = helper("read", ps.pid, 3)
assert 0 < len(tail.splitlines()) <= 3, tail
print("read last 3 lines: ok")

# 3. title
t = helper("title", ps.pid).strip()
assert t.startswith(str(ps.pid)), t
print("title: ok,", repr(t.split("\t", 1)[-1][:40]))

# 4. keys are accepted (esc, arrows, digits, shift-tab)
helper("keys", ps.pid, "esc", "up", "down", "left", "right", "1", "shift-tab", "esc")
print("keys: ok")

# 5. Ctrl-C stops a running program; the shell survives and takes the next command
helper("type", ps.pid, "-", stdin=b"ping -t 127.0.0.1")
helper("keys", ps.pid, "enter")
time.sleep(3)
assert "127.0.0.1" in helper("read", ps.pid, 6), "ping didn't start"
helper("ctrlc", ps.pid)


def wait_prompt(secs=15):
    """ping prints its statistics after Ctrl-C; type only once PowerShell shows its prompt again."""
    for _ in range(secs * 4):
        last = [l for l in helper("read", ps.pid).splitlines() if l.strip()][-1:]
        if last and last[0].startswith("PS ") and last[0].rstrip().endswith(">"):
            return
        time.sleep(0.25)
    raise AssertionError("PowerShell's prompt didn't come back after Ctrl-C:\n" + helper("read", ps.pid))


wait_prompt()
assert ps.poll() is None, "PowerShell exited on Ctrl-C"
helper("type", ps.pid, "-", stdin=b"Set-Content -LiteralPath after.txt -Value ok")
helper("keys", ps.pid, "enter")
assert wait_file("after.txt") == "ok"
print("Ctrl-C: ok, ping stopped and the shell kept working")

ps.kill()
print("winconsole: all checks passed")
