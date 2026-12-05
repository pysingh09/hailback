"""tmux backend helpers (docs/TERMINAL.md). Standard library only.

An agent running inside tmux can be driven and read exactly: `send-keys` types text and presses real keys
(works while the screen is locked, on macOS and Linux, also over SSH), and `capture-pane -e` gives the screen
with its real colours and the pane's scrollback. Hailback uses this for any session whose terminal is a tmux
pane; other tabs keep their usual backend.
"""
import os
import re
import shutil
import subprocess
import time

_BIN = {"v": None}
_panes = {"t": 0.0, "v": {}}
KEYS = {  # Hailback key names -> tmux key names
    "enter": "Enter", "esc": "Escape", "tab": "Tab", "shift-tab": "BTab", "space": "Space", "backspace": "BSpace",
    "up": "Up", "down": "Down", "left": "Left", "right": "Right", "ctrl-c": "C-c",
}
ANSI_RE = re.compile(r"\x1b\[[0-9;:?]*[A-Za-z]|\x1b\][^\x07\x1b]*(\x07|\x1b\\)")


def tmux_bin():
    """Path of the tmux program, or "" if it isn't installed."""
    if _BIN["v"] is None:
        extra = os.pathsep.join(["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", os.path.expanduser("~/.local/bin")])
        _BIN["v"] = shutil.which("tmux", path=os.environ.get("PATH", "") + os.pathsep + extra) or ""
    return _BIN["v"]


def _run(*args, timeout=5, text=True):
    b = tmux_bin()
    if not b:
        return None
    try:
        return subprocess.run([b, *args], capture_output=True, text=text, timeout=timeout)
    except (OSError, subprocess.SubprocessError):
        return None


def panes(max_age=2.0):
    """tty -> pane info for every tmux pane on this computer (the default tmux server). {} without tmux."""
    if time.time() - _panes["t"] < max_age:
        return _panes["v"]
    fmt = "\t".join(["#{pane_tty}", "#{pane_id}", "#{session_name}", "#{window_index}", "#{window_name}", "#{pane_title}",
                     "#{pane_width}", "#{pane_height}", "#{pane_current_path}", "#{pane_pid}", "#{pane_current_command}"])
    r = _run("list-panes", "-a", "-F", fmt)
    v = {}
    for line in (r.stdout.splitlines() if r and r.returncode == 0 else []):
        f = line.split("\t")
        if len(f) < 11 or not f[0].startswith("/dev/"):
            continue
        v[f[0]] = {"id": f[1], "session": f[2], "window": f[3], "window_name": f[4], "title": f[5], "cols": int(f[6] or 0),
                   "rows": int(f[7] or 0), "cwd": f[8], "pid": int(f[9] or 0), "command": f[10]}
    _panes.update(t=time.time(), v=v)
    return v


def pane(tty):
    """The tmux pane whose terminal is `tty`, or None."""
    return panes().get(tty) if tty and tmux_bin() else None


def title(p):
    """A tab title for a pane (what the program set, e.g. Claude Code's task title), or "" when it's only tmux's
    default (the computer's name, the shell, the running program) so the usual naming applies."""
    import socket
    host = {socket.gethostname(), socket.gethostname().split(".")[0]}
    for t in (p.get("title"), p.get("window_name")):
        if t and t not in host and t not in (p.get("command"), "zsh", "bash", "fish", "sh", "tmux") and not t.endswith(".local"):
            return t
    return ""


def capture(tty, ansi=True, history=0):
    """The pane's screen (with colour escape codes if ansi), plus `history` lines of scrollback above it."""
    p = pane(tty)
    if not p:
        return ""
    args = ["capture-pane", "-p", "-t", p["id"]] + (["-e"] if ansi else []) + (["-S", f"-{int(history)}"] if history else [])
    r = _run(*args, timeout=8)
    if not r or r.returncode != 0:
        return ""
    rows = [x.rstrip() for x in r.stdout.split("\n")]
    while rows and not ANSI_RE.sub("", rows[-1]).strip():
        rows.pop()
    return "\n".join(rows)


def plain(text):
    return ANSI_RE.sub("", text or "")


def type_text(tty, text):
    """Type text literally into the pane (no Enter)."""
    p = pane(tty)
    if not p:
        return False
    r = _run("send-keys", "-t", p["id"], "-l", "--", text, timeout=10)
    return bool(r and r.returncode == 0)


def keys(tty, *names):
    """Press keys in the pane: Hailback key names (enter, esc, up…), digits or single letters."""
    p = pane(tty)
    if not p:
        return False
    for i, n in enumerate(names):
        k = KEYS.get(n)
        r = _run("send-keys", "-t", p["id"], k) if k else _run("send-keys", "-t", p["id"], "-l", "--", n)
        if not r or r.returncode != 0:
            return False
        if i < len(names) - 1:
            time.sleep(0.06)
    return True


def select(tty):
    """Make the pane the active one in its window (shown in any attached terminal)."""
    p = pane(tty)
    if not p:
        return False
    r1 = _run("select-window", "-t", f"{p['session']}:{p['window']}")
    r2 = _run("select-pane", "-t", p["id"])
    return bool(r1 and r2 and r1.returncode == 0 and r2.returncode == 0)


def kill(tty):
    """Close the pane (its window and session go too when it was the last one)."""
    p = pane(tty)
    r = _run("kill-pane", "-t", p["id"]) if p else None
    _panes["t"] = 0
    return bool(r and r.returncode == 0)


def new_session(name, folder, command, cols=200, rows=50):
    """Start a detached tmux session in `folder` running `command` (a login shell if empty). Returns its tty."""
    args = ["new-session", "-d", "-s", name, "-x", str(cols), "-y", str(rows), "-c", folder, "-P", "-F", "#{pane_tty}"]
    if command:
        # keep the pane open as a shell after the agent exits, like a terminal tab
        shell = os.environ.get("SHELL", "/bin/sh")
        args.append(f"{command}; exec {shell} -l")
    r = _run(*args, timeout=10)
    _panes["t"] = 0
    out = (r.stdout.strip() if r and r.returncode == 0 else "")
    return out if out.startswith("/dev/") else ""
