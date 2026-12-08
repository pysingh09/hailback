"""tmux backend helpers (docs/TERMINAL.md). Standard library only.

An agent running inside tmux can be driven and read exactly: `send-keys` types text and presses real keys
(works while the screen is locked, on macOS and Linux, also over SSH), and `capture-pane -e` gives the screen
with its real colours and the pane's scrollback. Hailback uses this for any session whose terminal is a tmux
pane; other tabs keep their usual backend.
"""
import os
import re
import shutil
import shlex
import signal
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


def client_ttys(tty, skip_pids=()):
    """Terminals attached to the pane's session with `tmux attach` (e.g. the Terminal tab New chat opened),
    leaving out the clients whose process is in skip_pids (Hailback's own Terminal views)."""
    p = pane(tty)
    r = _run("list-clients", "-t", p["session"], "-F", "#{client_pid} #{client_tty}") if p else None
    out = []
    for line in (r.stdout.splitlines() if r and r.returncode == 0 else []):
        pid, _, t = line.partition(" ")
        if t.startswith("/dev/") and not (pid.isdigit() and int(pid) in skip_pids):
            out.append(t)
    return out


def kill(tty):
    """Close the pane (its window and session go too when it was the last one)."""
    p = pane(tty)
    r = _run("kill-pane", "-t", p["id"]) if p else None
    _panes["t"] = 0
    return bool(r and r.returncode == 0)


def new_session(name, folder, command, cols=200, rows=50):
    """Start a detached tmux session in `folder` running `command` (a login shell if empty). Returns its tty."""
    args = ["new-session", "-d", "-s", name, "-x", str(cols), "-y", str(rows), "-c", folder, "-P", "-F", "#{pane_tty}"]
    # a tmux server started from a since-deleted directory ignores -c, so cd explicitly as well
    # The pane is your login shell, like a new Terminal tab, so it has your PATH and setup (pyenv, ~/.local/bin…)
    # even when Hailback runs as a service with a minimal environment; the command is then typed into it, and
    # the pane stays open as a shell after the agent exits.
    shell = login_shell()
    args.append(f"cd {shlex.quote(folder)}; exec {shlex.quote(shell)} -l")  # a shell even if the folder can't be entered
    r = _run(*args, timeout=10)
    _panes["t"] = 0
    out = (r.stdout.strip() if r and r.returncode == 0 else "")
    if out.startswith("/dev/") and name.startswith("hb-"):
        _run("set-option", "-t", name, "status", "off")  # the Terminal view mirrors the pane, not tmux's status bar
    if out.startswith("/dev/") and command:
        # typed like you would, once the shell shows its prompt (a login shell can take a moment to start)
        deadline = time.time() + 5
        while time.time() < deadline:
            r2 = _run("capture-pane", "-p", "-t", name)
            if r2 and r2.returncode == 0 and r2.stdout.strip():
                break
            time.sleep(0.1)
        time.sleep(0.2)
        _run("send-keys", "-t", name, "-l", command)
        _run("send-keys", "-t", name, "Enter")
    return out if out.startswith("/dev/") else ""


def login_shell():
    """Your login shell from the user database (not $SHELL, which a service may not have)."""
    try:
        import pwd
        sh = pwd.getpwuid(os.getuid()).pw_shell
        if sh and os.path.exists(sh):
            return sh
    except (ImportError, KeyError):
        pass
    return os.environ.get("SHELL") or "/bin/sh"


# ---- Terminal view: a watch-only tmux client on a pty whose raw bytes are mirrored in the browser ----

def viewer_supported():
    """tmux >= 3.2 is installed and a pty is available (not Windows)."""
    if not tmux_bin():
        return False
    try:
        import pty  # noqa: F401
    except ImportError:
        return False
    r = _run("-V")
    m = re.search(r"(\d+)\.(\d+)", r.stdout) if r and r.returncode == 0 else None
    return bool(m) and (int(m.group(1)), int(m.group(2))) >= (3, 2)


def ensure_terminfo(folder):
    """Compile a private terminal type `hailback` (xterm-256color without the alternate screen) into `folder`, once.
    Returns the folder (for TERMINFO), or "" if infocmp or tic isn't available."""
    if os.path.isdir(folder) and any(os.path.exists(os.path.join(folder, d, "hailback")) for d in os.listdir(folder)):
        return folder
    try:
        src = subprocess.run(["infocmp", "-x", "xterm-256color"], capture_output=True, text=True, timeout=10)
        if src.returncode != 0:
            return ""
        body = "\n".join(x for x in src.stdout.splitlines() if not x.startswith("#"))
        body = re.sub(r"^xterm-256color\|[^,]*,", "hailback|hailback viewer,", body, flags=re.M)
        body = re.sub(r"\s*(smcup|rmcup)=[^,]*,", "", body)
        os.makedirs(folder, exist_ok=True)
        path = os.path.join(folder, "hailback.src")
        with open(path, "w") as f:
            f.write(body + "\n")
        r = subprocess.run(["tic", "-x", "-o", folder, path], capture_output=True, text=True, timeout=10)
    except (OSError, subprocess.SubprocessError):
        return ""
    return folder if r.returncode == 0 else ""


def history(tty, lines=2000):
    """Scrollback above the pane's screen, with colours ("" if none)."""
    p = pane(tty)
    if not p:
        return ""
    r = _run("capture-pane", "-e", "-p", "-J", "-S", f"-{int(lines)}", "-E", "-1", "-t", p["id"], timeout=8)
    return r.stdout.rstrip("\n") if r and r.returncode == 0 else ""


def send_bytes(tty, data, pane_id=None):
    """Send raw bytes to the pane as if typed (hex via send-keys -H), in chunks of at most 512 bytes.
    With `pane_id`, only if that is still the pane on `tty` (a closed pane's tty can be reused)."""
    p = pane(tty)
    if not p or (pane_id is not None and p["id"] != pane_id):
        return False
    for i in range(0, len(data), 512):
        r = _run("send-keys", "-t", p["id"], "-H", *[f"{b:02x}" for b in data[i:i + 512]], timeout=10)
        if not r or r.returncode != 0:
            return False
    return True


PANE_MODES = ("alternate_on", "mouse_any_flag", "mouse_button_flag", "mouse_standard_flag", "mouse_sgr_flag",
              "keypad_cursor_flag", "pane_width", "pane_height")


def pane_modes(tty, pane_id=None):
    """The pane's screen and input modes (alternate screen, mouse tracking and its encoding, application cursor
    keys) and size, as ints keyed by tmux format name: one tmux call. None if the pane is gone (or, with
    `pane_id`, if that isn't the pane on `tty` any more)."""
    p = pane(tty)
    if not p or (pane_id is not None and p["id"] != pane_id):
        return None
    r = _run("display-message", "-p", "-t", p["id"], "\t".join("#{%s}" % k for k in PANE_MODES))
    try:
        vals = r.stdout.rstrip("\n").split("\t")
        return {k: int(v or 0) for k, v in zip(PANE_MODES, vals)} if len(vals) == len(PANE_MODES) else None
    except (AttributeError, ValueError, TypeError):
        return None


def resize(tty, cols, rows):
    """Set the pane's window to cols x rows (this also pins the window size, tmux's `manual`)."""
    p = pane(tty)
    if not p:
        return False
    cols, rows = max(20, min(500, int(cols))), max(5, min(200, int(rows)))
    r = _run("resize-window", "-t", p["id"], "-x", str(cols), "-y", str(rows))
    _panes["t"] = 0
    return bool(r and r.returncode == 0)


def unpin(tty):
    """Let tmux size the window by itself again."""
    p = pane(tty)
    r = _run("set-option", "-wu", "-t", p["id"], "window-size") if p else None
    _panes["t"] = 0
    return bool(r and r.returncode == 0)


def window_shape(tty):
    """(windows in the pane's session, panes in its window); (0, 0) if the pane is gone."""
    p = pane(tty)
    r = _run("display-message", "-p", "-t", p["id"], "#{session_windows}\t#{window_panes}") if p else None
    try:
        a, b = r.stdout.strip().split("\t")
        return int(a), int(b)
    except (AttributeError, ValueError):
        return 0, 0


class Viewer:
    """A tmux client attached to the pane's session on its own pty; read() gives the raw terminal bytes.

    Nothing is typed into the pty, so it only watches; typing goes through send_bytes(). It is not attached with
    `-f read-only`: tmux then refuses every `send-keys` for that session ("client is read-only"). The one thing
    written back is the answer to tmux's own colour question (OSC 10/11), when the viewer's colours are known:
    tmux passes them on to programs that ask (Claude Code's "auto" theme picks light or dark from it)."""

    def __init__(self, pid, fd, tty, colors=None):
        self.pid, self.fd, self.tty = pid, fd, tty
        self.colors = colors  # {"fg": "rrggbb", "bg": "rrggbb"} or None
        self._tail = b""

    @classmethod
    def open(cls, tty, cols, rows, terminfo="", colors=None):
        import pty
        p = pane(tty)
        b = tmux_bin()
        if not p or not b:
            return None
        env = dict(os.environ, TERM="hailback" if terminfo else "xterm-256color")
        env.pop("TMUX", None)  # tmux refuses to attach "nested" when these are inherited from a pane
        env.pop("TMUX_PANE", None)
        if terminfo:
            env["TERMINFO"] = terminfo
        try:
            pid, fd = pty.fork()
        except OSError:
            return None
        if pid == 0:
            try:
                os.execve(b, [b, "attach-session", "-t", p["session"], "-f", "ignore-size"], env)
            finally:
                os._exit(127)
        v = cls(pid, fd, tty, colors)
        v._winsz(cols, rows)
        return v

    def _winsz(self, cols, rows):
        import fcntl, struct, termios
        fcntl.ioctl(self.fd, termios.TIOCSWINSZ, struct.pack("HHHH", int(rows), int(cols), 0, 0))

    def read(self, timeout):
        """Bytes the client wrote (b"" if none within `timeout`), or None once it has exited."""
        import select
        if self.fd is None:
            return None
        try:
            if not select.select([self.fd], [], [], timeout)[0]:
                return b""
            d = os.read(self.fd, 65536)
        except (OSError, ValueError):
            return None
        if d and self.colors:
            self._answer_colours(d)
        return d or None

    def _answer_colours(self, d):
        """Answer tmux's OSC 10 (text) / 11 (background) questions with this viewer's colours."""
        seen, self._tail = self._tail + d, d[-16:]
        for n, key in ((10, "fg"), (11, "bg")):
            h = self.colors.get(key, "")
            if f"\x1b]{n};?".encode() in seen and len(h) == 6:
                rgb = "/".join(h[i:i + 2] * 2 for i in (0, 2, 4))
                try:
                    os.write(self.fd, f"\x1b]{n};rgb:{rgb}\x1b\\".encode())
                except OSError:
                    pass

    def set_size(self, cols, rows):
        if self.fd is None:
            return
        try:
            self._winsz(cols, rows)
            os.kill(self.pid, signal.SIGWINCH)
        except OSError:
            pass

    def close(self):
        if self.fd is None:
            return
        fd, self.fd = self.fd, None
        try:
            os.kill(self.pid, signal.SIGTERM)
        except OSError:
            pass
        try:
            os.close(fd)
        except OSError:
            pass
        try:
            end = time.time() + 1.0
            while os.waitpid(self.pid, os.WNOHANG)[0] == 0:
                if time.time() > end:
                    os.kill(self.pid, signal.SIGKILL)
                    os.waitpid(self.pid, 0)
                    break
                time.sleep(0.02)
        except OSError:
            pass
