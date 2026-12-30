#!/usr/bin/env python3
"""Hailback: one local page showing every running terminal agent (Claude Code, Codex, shells…)
session on this Mac and whether it is working, needs you, or is done.

Data sources (read-only, nothing is written to any session):
  ~/.claude/sessions/<pid>.json        live status per session (busy/idle/shell)
  ~/.claude/projects/*/<id>.jsonl      transcript: last prompt, last reply, current tool
  ~/.claude/escalations/pending-<id>   optional escalation marker = blocked on you
  Terminal.app (osascript)             tab title per tty, and "focus tab" action

Run:  python3 server.py [port]     then open http://127.0.0.1:7788
Stdlib only. Binds to 127.0.0.1.
"""
import glob, json, os, re, secrets, signal, subprocess, sys, tempfile, threading, time
from hashlib import sha256
from ssl import SSLSocket
import desk
import sentonce
import feelings
import voicectl
import providers
import tmuxctl
import commands
import complete
import search
from http.cookies import SimpleCookie
from urllib.parse import parse_qs, urlsplit
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

HOME = os.path.expanduser("~")
SESS_DIR = f"{HOME}/.claude/sessions"
PROJ_DIR = f"{HOME}/.claude/projects"
ESC_DIR = f"{HOME}/.claude/escalations"
ARGS = [a for a in sys.argv[1:] if not a.startswith("--")]
TOKEN_FILE = f"{HOME}/.claude/dashboard-token"


def write_private(path, data):
    """Replace `path` with `data` (bytes) so it's never half-written or readable by other users: a private (0600)
    temp file in the same folder, flushed to disk, then renamed over the old file in one step. Each writer gets
    its own temp file, so two writers can't mix their bytes."""
    folder = os.path.dirname(path) or "."
    os.makedirs(folder, exist_ok=True)
    fd, tmp = tempfile.mkstemp(prefix=os.path.basename(path) + ".", suffix=".tmp", dir=folder)  # mode 0600
    try:
        with os.fdopen(fd, "wb") as f:
            f.write(data)
            f.flush()
            os.fsync(f.fileno())
        for attempt in range(100):
            try:
                os.replace(tmp, path)
                break
            except PermissionError:  # Windows: a reader has the file open for a moment; try again shortly
                if os.name != "nt" or attempt == 99:
                    raise
                time.sleep(0.02)
    except BaseException:
        try:
            os.remove(tmp)
        except OSError:
            pass
        raise


def read_shared(path):
    """The bytes of a file that write_private may be replacing right now. On Windows it can't be opened for that
    moment; that's not a damaged or missing file, so wait for it."""
    for attempt in range(100):
        try:
            with open(path, "rb") as f:
                return f.read()
        except PermissionError:
            if os.name != "nt" or attempt == 99:
                raise
            time.sleep(0.02)


def write_private_json(path, obj, indent=None):
    write_private(path, json.dumps(obj, indent=indent).encode("utf-8"))


def make_private(path):
    """Owner-only permissions on a file written before Hailback kept them private. No-op if it isn't there."""
    try:
        if os.name != "nt" and os.stat(path).st_mode & 0o077:
            os.chmod(path, 0o600)
    except OSError:
        pass


def load_token():
    if not os.path.exists(TOKEN_FILE):
        os.makedirs(os.path.dirname(TOKEN_FILE), exist_ok=True)  # first run, or no Claude Code installed
        fd = os.open(TOKEN_FILE, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
        os.write(fd, secrets.token_urlsafe(24).encode())
        os.close(fd)
    return open(TOKEN_FILE).read().strip()


TOKEN = load_token()

# Personal/deployment values live in a private config file, never in the code (open-source ready).
CONFIG_FILE = os.environ.get("DASH_CONFIG") or next(
    (p for p in (f"{HOME}/.config/hailback/config.json", f"{HOME}/.config/claude-dashboard/config.json") if os.path.exists(p)),
    f"{HOME}/.config/hailback/config.json")  # the second path: installs from before the rename
try:
    CONFIG = json.load(open(CONFIG_FILE))
except Exception:
    CONFIG = {}
providers.add_known(CONFIG.get("agent_programs"))  # your own agent CLIs: {"program": "Label"}
PHONE_MARK = f"{HOME}/.claude/dashboard-phone-active"
# ffmpeg for voice messages: config "ffmpeg", else PATH, else Homebrew (Apple silicon, then Intel).
import shutil
FFMPEG = CONFIG.get("ffmpeg") or shutil.which("ffmpeg") or next(
    (p for p in ("/opt/homebrew/bin/ffmpeg", "/usr/local/bin/ffmpeg") if os.path.exists(p)), "ffmpeg")

# How the dashboard can be reached (docs/ACCESS.md). Command-line arguments win over the config.
#   port             default 7788
#   tailscale_users  logins allowed to pair and connect through `tailscale serve`
PORT = int(ARGS[0]) if ARGS else int(CONFIG.get("port", 7788))
TAILSCALE_USERS = {u.strip().lower() for u in CONFIG.get("tailscale_users", []) if u.strip()}
# Optional direct addresses for this same computer (e.g. a Tailscale HTTPS name). The page tries them in
# order and uses the first that answers and recognises you, else the address it was opened from.
#   "endpoints": [{"name": "Tailscale", "url": "https://<computer>.<tailnet>.ts.net"}]
ENDPOINTS = [{"name": str(e.get("name") or e.get("url")), "url": str(e["url"]).rstrip("/")}
             for e in CONFIG.get("endpoints", []) if isinstance(e, dict) and str(e.get("url", "")).startswith(("https://", "http://"))]
# Same install, whatever address it's reached on (derived from the key, which it doesn't reveal).
INSTANCE_ID = __import__("hashlib").sha256(b"hailback:" + TOKEN.encode()).hexdigest()[:16]


def _origin_of(url):
    u = urlsplit(url or "")
    return f"{u.scheme}://{u.netloc}" if u.scheme in ("http", "https") and u.netloc else ""


def page_origins():
    """Addresses the page itself may be opened from; only these may call a direct address cross-origin."""
    st_url = ""
    try:
        st_url = json.load(open(STATE_FILE)).get("public_url", "")
    except Exception:
        pass
    o = {_origin_of(CONFIG.get("public_url", "")), _origin_of(st_url), f"http://127.0.0.1:{PORT}", f"http://localhost:{PORT}"}
    o |= {_origin_of(e["url"]) for e in ENDPOINTS}
    o |= {_origin_of(u) for u in CONFIG.get("page_origins", [])}
    o.discard("")
    return o

# Cloudflare Access in front of the tunnel (your public hostname). Requests that come through it
# carry a signed login token (Cf-Access-Jwt-Assertion); we verify it here too, per Cloudflare's
# guidance, so the tunnel can't be used without a valid Access login.
ACCESS_TEAM = CONFIG.get("access_team_domain", "")  # e.g. "<team>.cloudflareaccess.com"
# Optional extra check: comma-separated emails in DASH_ACCESS_EMAILS. The Access policy in Cloudflare
# already allows only the owner's email, so by default any valid token for this app is accepted.
ACCESS_EMAILS = {e.strip().lower() for e in os.environ.get("DASH_ACCESS_EMAILS", "").split(",") if e.strip()}
try:
    ACCESS_AUD = CONFIG.get("access_aud") or open(os.path.expanduser(CONFIG.get("access_aud_file", "~/.config/hailback/access.aud"))).read().strip()
except Exception:
    ACCESS_AUD = ""
_certs = {"t": 0, "keys": {}}


def _access_keys():
    import urllib.request
    if time.time() - _certs["t"] > 3600 or not _certs["keys"]:
        from cryptography.hazmat.primitives.asymmetric.rsa import RSAPublicNumbers
        data = json.load(urllib.request.urlopen(f"https://{ACCESS_TEAM}/cdn-cgi/access/certs", timeout=10))
        b = lambda x: int.from_bytes(__import__("base64").urlsafe_b64decode(x + "=" * (-len(x) % 4)), "big")
        _certs["keys"] = {k["kid"]: RSAPublicNumbers(b(k["e"]), b(k["n"])).public_key() for k in data["keys"]}
        _certs["t"] = time.time()
    return _certs["keys"]


def access_ok(jwt):
    """True if jwt is a valid Cloudflare Access token for this app (and, if set, an allowed email)."""
    if not jwt or not ACCESS_AUD or not ACCESS_TEAM:
        return False
    try:
        import base64
        from cryptography.hazmat.primitives import hashes
        from cryptography.hazmat.primitives.asymmetric import padding
        d = lambda x: base64.urlsafe_b64decode(x + "=" * (-len(x) % 4))
        h64, c64, s64 = jwt.split(".")
        head, claims = json.loads(d(h64)), json.loads(d(c64))
        if head.get("alg") != "RS256":
            return False
        key = _access_keys().get(head.get("kid"))
        if key is None:
            _certs["t"] = 0  # keys rotate; refetch once
            key = _access_keys().get(head.get("kid"))
        key.verify(d(s64), f"{h64}.{c64}".encode(), padding.PKCS1v15(), hashes.SHA256())
        aud = claims.get("aud")
        aud = aud if isinstance(aud, list) else [aud]
        return (ACCESS_AUD in aud and claims.get("iss") == f"https://{ACCESS_TEAM}"
                and claims.get("exp", 0) > time.time()
                and (not ACCESS_EMAILS or claims.get("email", "").lower() in ACCESS_EMAILS))
    except Exception:
        return False
HERE = os.path.dirname(os.path.abspath(__file__))
TTY_RE = re.compile(r"^win:\d+$" if os.name == "nt" else r"^/dev/(ttys\d{3}|pts/\d+)$")  # macOS ttysNNN, Linux pts/N; Windows: the agent's console, by process id

# ---------- terminal backend ----------
# Every action that drives the terminal app is marked @terminal_action. Together they are the interface a
# terminal backend must provide (docs/TERMINAL.md). Today the only backend is macOS Terminal.app (AppleScript /
# System Events). Elsewhere each action returns its usual failure with NOT_AVAILABLE, so the dashboard still
# runs (sessions, transcripts, push) without pretending it can type into a terminal. Windows: issue #1.
TERMINAL = "macos-terminal" if sys.platform == "darwin" else "windows-console" if os.name == "nt" else None
NOT_AVAILABLE = (f"controlling the terminal isn't available on {sys.platform} yet "
                 "(macOS Terminal only for now; see github.com/pysingh09/hailback/issues/1)")
TERMINAL_ACTIONS = []
WINDOWS_ACTIONS = {}  # action name -> Windows console implementation (registered below with @windows_action)
TMUX_ACTIONS = {}     # action name -> tmux implementation, used for any session whose terminal is a tmux pane


def new_chat_in(st=None):
    """Where New chat opens: tmux by default when it's installed (exact live view, works while locked), else a tab."""
    return (st or load_state()).get("new_chat_in") or ("tmux" if tmuxctl.tmux_bin() else "tab")


def tmux_action(name):
    def wrap(fn):
        TMUX_ACTIONS[name] = fn
        return fn
    return wrap


def _tmux_target(args):
    """The tmux pane an action is for (its first argument is a tab's tty or a session id), or None."""
    first = args[0] if args else None
    if not isinstance(first, str) or not first:
        return None
    if first.startswith("/dev/"):
        return tmuxctl.pane(first)
    if SID_RE.match(first) and tmuxctl.panes():
        s = _session_of(first)
        return tmuxctl.pane(s.get("tty", "")) if s else None
    return None


def windows_action(name):
    def wrap(fn):
        WINDOWS_ACTIONS[name] = fn
        return fn
    return wrap


# Typing into a tab, one sender at a time: the queue worker, a reply from the app, "Send now" and an answer from
# a "needs your Mac" button can otherwise type into the same tab at once and mix their keystrokes. Re-entrant,
# because send_text types its Enter with _type_in_tab.
TYPING_ACTIONS = {"send_text", "_type_in_tab"}
_tty_locks = {}
_tty_locks_lock = threading.Lock()


def tty_lock(tty):
    with _tty_locks_lock:
        return _tty_locks.setdefault(tty, threading.RLock())


def terminal_action(fallback):
    """Mark a function as a terminal-backend action; without a backend it returns fallback() instead."""
    def wrap(fn):
        import functools
        TERMINAL_ACTIONS.append(fn.__name__)

        @functools.wraps(fn)
        def inner(*a, **k):
            if fn.__name__ in TYPING_ACTIONS and a and isinstance(a[0], str):
                with tty_lock(a[0]):
                    return dispatch(*a, **k)
            return dispatch(*a, **k)

        def dispatch(*a, **k):
            name = fn.__name__
            if name in TMUX_ACTIONS and _tmux_target(a):  # a tmux pane, on any system: tmux drives it
                return TMUX_ACTIONS[name](*a, **k)
            if name == "new_session" and tmuxctl.tmux_bin() and (new_chat_in() == "tmux" or TERMINAL is None):
                return TMUX_ACTIONS["new_session"](*a, **k)  # New chats open in: tmux (Linux: always, there's no other way)
            if TERMINAL == "macos-terminal":
                v = fn(*a, **k)
            elif TERMINAL == "windows-console" and name in WINDOWS_ACTIONS:
                v = WINDOWS_ACTIONS[name](*a, **k)
            else:
                v = fallback(*a, **k)
            if name == "terminal_tabs" and tmuxctl.tmux_bin():  # tmux panes are tabs too
                v = {**v, **{tty: tmuxctl.title(p) for tty, p in tmuxctl.panes().items()}}
            return v
        return inner
    return wrap


_tabs_cache = {"t": 0, "v": {}}
_tr_cache = {}  # path -> (mtime, size, info)


def alive(pid):
    """Is this process still running? Never sends anything to it."""
    if os.name == "nt":
        # On Windows os.kill(pid, 0) means "send Ctrl+C" (signal 0 is CTRL_C_EVENT), which could stop the
        # agent. Ask Windows instead: open the process for a status query and read its exit code.
        import ctypes
        k32 = ctypes.windll.kernel32
        h = k32.OpenProcess(0x1000, False, int(pid))  # PROCESS_QUERY_LIMITED_INFORMATION
        if not h:
            return False
        code = ctypes.c_ulong()
        ok = k32.GetExitCodeProcess(h, ctypes.byref(code))
        k32.CloseHandle(h)
        return bool(ok) and code.value == 259  # STILL_ACTIVE
    try:
        os.kill(pid, 0)
        return True
    except ProcessLookupError:
        return False
    except PermissionError:
        return True


def pid_ttys():
    if os.name == "nt":  # no ttys: each agent is reached through its own console (winconsole.py)
        m = {}
        for f in glob.glob(f"{SESS_DIR}/*.json"):
            try:
                pid = int(os.path.basename(f)[:-5])
            except ValueError:
                continue
            if alive(pid):
                m[pid] = f"win:{pid}"
        return m
    out = subprocess.run(["ps", "-axo", "pid=,tty="], capture_output=True, text=True).stdout
    m = {}
    for line in out.splitlines():
        parts = line.split()
        if len(parts) == 2 and parts[1] != "??":
            m[int(parts[0])] = "/dev/" + parts[1]
    return m


@terminal_action(lambda *a, **k: {})
def terminal_tabs():
    """tty -> tab title, cached 3s (osascript is ~100ms)."""
    if time.time() - _tabs_cache["t"] < 3:
        return _tabs_cache["v"]
    script = '''
    set out to ""
    tell application "Terminal"
      repeat with w in windows
        try
          repeat with t in tabs of w
            try
              set out to out & (tty of t) & "|" & (custom title of t) & linefeed
            end try
          end repeat
        end try
      end repeat
    end tell
    return out'''
    v = {}
    try:
        r = subprocess.run(["osascript", "-e", script], capture_output=True, text=True, timeout=4)
        for line in r.stdout.splitlines():
            if "|" in line:
                tty, title = line.split("|", 1)
                v[tty.strip()] = title.strip()
    except Exception:
        pass
    _tabs_cache.update(t=time.time(), v=v)
    return v


def _text_of(content):
    if isinstance(content, str):
        return content
    if isinstance(content, list):
        return " ".join(c.get("text", "") for c in content
                        if isinstance(c, dict) and c.get("type") == "text"
                        and not c.get("text", "").lstrip().startswith("<system-reminder>"))
    return ""


def _tool_brief(block):
    name = block.get("name", "")
    if name.startswith("mcp__"):  # mcp__plugin_playwright_playwright__browser_type -> playwright browser_type
        parts = name.split("__")
        name = f"{parts[1].split('_')[-1]} {parts[-1]}" if len(parts) >= 3 else name
    inp = block.get("input") or {}
    detail = inp.get("description") or inp.get("command") or inp.get("file_path") or inp.get("pattern") or inp.get("prompt") or ""
    return f"{name}: {str(detail)[:90]}" if detail else name


def tool_failed_at(lines):
    """When the newest tool result is an error: its time (epoch). None if it worked or you declined it."""
    from datetime import datetime
    for line in reversed(lines):
        if '"tool_result"' not in line:
            continue
        try:
            e = json.loads(line)
            r = [b for b in e["message"]["content"] if isinstance(b, dict) and b.get("type") == "tool_result"]
            if not r:
                continue
            if not r[-1].get("is_error") or "user doesn't want to" in str(r[-1].get("content")):
                return None
            return datetime.fromisoformat(e["timestamp"].replace("Z", "+00:00")).timestamp()
        except (ValueError, KeyError, TypeError, AttributeError):
            continue
    return None


def tool_running(lines):
    """The tool running right now, or None: every tool of the newest step has its result (the agent is thinking or
    writing). `pending_tool` can't tell: it keeps the last tool until the next message."""
    finished, step = set(), None
    for line in reversed(lines):
        if '"assistant"' not in line and '"user"' not in line:
            continue
        try:
            e = json.loads(line)
            msg = e.get("message") or {}
            blocks = msg.get("content")
        except (ValueError, AttributeError):
            continue
        blocks = [b for b in blocks if isinstance(b, dict)] if isinstance(blocks, list) else []
        if e.get("isSidechain") or e.get("isMeta"):
            continue
        if e.get("type") == "user":
            results = {b.get("tool_use_id") for b in blocks if b.get("type") == "tool_result"}
            if not results or step:
                return None  # your message, or the step before
            finished |= results
        elif e.get("type") == "assistant":
            if step and msg.get("id") != step:
                return None
            step = msg.get("id") or "?"
            for b in reversed(blocks):
                if b.get("type") == "tool_use" and b.get("id") not in finished:
                    return b.get("name") or None
    return None


def transcript_info(session_id):
    paths = glob.glob(f"{PROJ_DIR}/*/{session_id}.jsonl")
    if not paths:
        return {}
    path = max(paths, key=os.path.getmtime)
    st = os.stat(path)
    cached = _tr_cache.get(path)
    if cached and cached[0] == st.st_mtime and cached[1] == st.st_size:
        return cached[2]
    info = {"last_prompt": "", "last_reply": "", "last_tool": "", "last_activity": st.st_mtime}
    # Read the tail first; widen (up to 8 MB) only if the last prompt wasn't in it.
    for window in (400_000, 8_000_000):
        info.update(last_prompt="", last_reply="", last_tool="", choices=[], pending_tool=None)
        with open(path, "rb") as f:
            f.seek(max(0, st.st_size - window))
            lines = f.read().decode("utf-8", "replace").split("\n")  # not splitlines(): a reply can hold U+2028
        _scan(lines, info)
        if info["last_prompt"] or window >= st.st_size:
            break
    info["claude_ts"] = _claude_times(lines)
    info["tool_failed_at"] = tool_failed_at(lines)
    info["tool_running"] = tool_running(lines)
    _tr_cache[path] = (st.st_mtime, st.st_size, info)
    return info


SKIP_PREFIXES = ("<command-", "<local-command", "<task-notification", "<bash-",
                 "This session is being continued from a previous conversation")


SID_RE = re.compile(r"^[0-9a-f-]{36}$")

# POST idempotency: the app sends X-Hb-Req with every POST and reuses it when it retries the same request
# on another address (a direct address that didn't answer in time). A repeat gets the first answer instead
# of doing the action again (typing a message twice). Keys are kept a few minutes, at most REQ_KEEP_MAX.
REQ_RE = re.compile(r"^req-[A-Za-z0-9_-]{8,64}$")
REQ_KEEP_S, REQ_KEEP_MAX, REQ_WAIT_S = 180, 500, 60
_req_seen = {}  # key -> {"t", "done": Event, "resp": (code, body, ctype)}
_req_lock = __import__("threading").Lock()


def _req_claim(key):
    """(entry, True) the first time a key is seen (do the request), else (entry of the first one, False)."""
    now = time.time()
    with _req_lock:
        if len(_req_seen) >= REQ_KEEP_MAX or any(now - e["t"] > REQ_KEEP_S for e in list(_req_seen.values())[:20]):
            for k, e in sorted(_req_seen.items(), key=lambda kv: kv[1]["t"]):
                if now - e["t"] > REQ_KEEP_S or len(_req_seen) >= REQ_KEEP_MAX:
                    _req_seen.pop(k, None)
        e = _req_seen.get(key)
        if e and now - e["t"] <= REQ_KEEP_S:
            return e, False
        e = {"t": now, "done": __import__("threading").Event()}
        _req_seen[key] = e
        return e, True


# What a chat got from you is remembered longer, also after a restart, so the app can ask what became of it and send it again safely.
SENT = sentonce.Once(os.environ.get("HAILBACK_SENT") or os.path.join(HOME, ".config", "hailback", f"delivered-{PORT}.jsonl"))
DELIVERS = {"/api/voice/send", "/api/voice/main", "/api/voice/answer", "/api/voice/end", "/api/voice/end-many", "/api/new", "/api/key",
            "/api/screen-choose", "/api/interrupt", "/api/send"}


def _clean_prompt(t):
    t = re.sub(r"<system-reminder>.*?</system-reminder>", "", t, flags=re.S)
    t = re.sub(r"</?pasted_content[^>]*>", "", t)
    return t.strip()


_conv_cache = {}


def _cap_lines(text, max_lines=60, max_chars=6000, tail=True):
    """Keep the end of long output (like a terminal), or the start for file contents."""
    text = (text or "").rstrip("\n")
    lines = text.splitlines()
    cut = len(lines) > max_lines
    lines = lines[-max_lines:] if tail else lines[:max_lines]
    out = "\n".join(lines)
    if len(out) > max_chars:
        out, cut = (out[-max_chars:] if tail else out[:max_chars]), True
    return out, cut


def _result_text(content):
    if isinstance(content, str):
        return content
    if isinstance(content, list):
        return "\n".join(b.get("text", "") for b in content if isinstance(b, dict) and b.get("type") == "text")
    return ""


def _tool_detail(block, res):
    """What the terminal shows for one step: the command and its output, an edit's diff, the to-do list…
    res: {"text", "error", "tur"} from the matching tool_result (None while the step is still running)."""
    name, inp = block.get("name", ""), block.get("input") or {}
    tur = (res or {}).get("tur") if isinstance((res or {}).get("tur"), dict) else {}
    text = (res or {}).get("text", "")
    d = {"name": name, "done": res is not None, "error": bool((res or {}).get("error"))}
    if name in ("Bash", "Monitor") or "command" in inp and isinstance(inp.get("command"), str):
        d["cmd"] = str(inp.get("command", ""))[:2000]
        out = (tur.get("stdout") or "") + (("\n" + tur["stderr"]) if tur.get("stderr") else "") if tur else text
        if res is not None:
            d["out"], d["cut"] = _cap_lines(out)
    elif name in ("Edit", "MultiEdit", "Write", "NotebookEdit"):
        d["file"] = inp.get("file_path") or inp.get("notebook_path") or ""
        lines = []
        for h in (tur.get("structuredPatch") or [])[:20]:
            lines.append(f"@@ -{h.get('oldStart')},{h.get('oldLines')} +{h.get('newStart')},{h.get('newLines')} @@")
            lines += [str(x) for x in h.get("lines") or []]
        if not lines and name == "Write" and inp.get("content"):
            lines = ["+" + x for x in str(inp["content"]).splitlines()]
        if not lines and inp.get("old_string") is not None:
            lines = ["-" + x for x in str(inp.get("old_string", "")).splitlines()] + ["+" + x for x in str(inp.get("new_string", "")).splitlines()]
        d["diff"] = lines[:300]
        d["cut"] = len(lines) > 300
        if d["error"]:
            d["out"], _ = _cap_lines(text, 20)
    elif name == "TodoWrite":
        d["todos"] = [{"text": str(t.get("content") or t.get("activeForm") or "")[:200], "status": t.get("status", "pending")}
                      for t in (inp.get("todos") or [])[:40] if isinstance(t, dict)]
    elif name in ("Read", "Glob", "Grep", "LS"):
        d["arg"] = str(inp.get("file_path") or inp.get("pattern") or inp.get("path") or "")[:300]
        if name != "Read" and res is not None:
            d["out"], d["cut"] = _cap_lines(text, 40, tail=False)
        elif name == "Read" and res is not None:
            d["note"] = f"{len(text.splitlines())} lines read"
    elif name in ("Task", "Agent"):
        d["arg"] = str(inp.get("description") or "")[:200]
        d["prompt"], _ = _cap_lines(str(inp.get("prompt", "")), 12, 1500, tail=False)
        if res is not None:
            d["out"], d["cut"] = _cap_lines(text, 40, 4000, tail=False)
    else:
        d["arg"] = json.dumps(inp, ensure_ascii=False)[:600] if inp else ""
        if res is not None:
            d["out"], d["cut"] = _cap_lines(text, 30, 3000, tail=False)
    return d


# Search across chats (GET /api/search): a small text-only index of every transcript, kept up to date as you search
SEARCH = search.Index(PROJ_DIR, os.path.join(HOME, ".cache", "hailback", "search"),
                      clean=lambda t: _clean_prompt(t), skip=SKIP_PREFIXES)


def search_chats(q):
    live = {x["session_id"]: x.get("tab_title") or x.get("name") or "" for x in sessions() if x.get("agent") == "claude-code"}
    return SEARCH.search(q, live=live)


# Listen with natural voices: the local Kokoro service (tools/kokoro_server.py, set up by tools/kokoro_setup.sh)
TTS_VOICE_RE = re.compile(r"^[a-z]{2}_[a-z]{2,20}$")


def tts_url(path):
    return CONFIG.get("tts_url", "http://127.0.0.1:8179").rstrip("/") + path


def tts_voices():
    import urllib.request
    try:
        return json.load(urllib.request.urlopen(tts_url("/voices"), timeout=3)).get("voices", [])
    except Exception:
        return []


def tts(text, voice, speed):
    """(wav bytes, "") or (None, why)."""
    import urllib.request
    text = (text or "").strip()[:4000]
    if not text:
        return None, "no text"
    body = {"text": text, "voice": voice if TTS_VOICE_RE.match(voice or "") else "bf_emma"}
    try:
        body["speed"] = min(2.0, max(0.5, float(speed or 1.0)))
    except (TypeError, ValueError):
        body["speed"] = 1.0
    req = urllib.request.Request(tts_url("/tts"), data=json.dumps(body).encode(), method="POST",
                                 headers={"Content-Type": "application/json"})
    try:
        return urllib.request.urlopen(req, timeout=60).read(), ""
    except Exception:
        return None, f"the voice service on the {HOST_INFO['kind']} isn't running (tools/kokoro_setup.sh)"


def conversation(session_id, limit=80):
    paths = glob.glob(f"{PROJ_DIR}/*/{session_id}.jsonl") if SID_RE.match(session_id or "") else []
    if paths:
        p = max(paths, key=os.path.getmtime)
        st = os.stat(p)
        key = (p, st.st_mtime, st.st_size, limit)
        if key in _conv_cache:
            return _conv_cache[key]
        v = _conversation_uncached(session_id, limit)
        if len(_conv_cache) > 64:
            _conv_cache.clear()
        _conv_cache[key] = v
        return v
    return _conversation_uncached(session_id, limit)


def _conversation_uncached(session_id, limit=80):
    """Recent turns of one session, oldest first: you / claude / tool entries."""
    if not SID_RE.match(session_id):
        return None
    paths = glob.glob(f"{PROJ_DIR}/*/{session_id}.jsonl")
    if not paths:
        return []
    path = max(paths, key=os.path.getmtime)
    size = os.path.getsize(path)
    # Read the end of the log, going further back while it holds too few messages (screenshots and big
    # tool results can fill megabytes with a handful of entries). Lines over 1 MB are skipped unparsed.
    window = 3_000_000
    while True:
        with open(path, "rb") as f:
            f.seek(max(0, size - window))
            lines = [x for x in f.read().decode("utf-8", "ignore").splitlines() if len(x) < 1_000_000]
        msgs = sum(1 for x in lines if '"type":"assistant"' in x or '"type":"user"' in x)
        if msgs >= limit * 3 or window >= size or window >= 32_000_000:
            break
        window *= 2
    results = {}  # tool_use_id -> what came back
    for line in lines:
        if '"tool_result"' not in line:
            continue
        try:
            e = json.loads(line)
        except Exception:
            continue
        c = (e.get("message") or {}).get("content")
        for b in c if isinstance(c, list) else []:
            if isinstance(b, dict) and b.get("type") == "tool_result" and b.get("tool_use_id"):
                results[b["tool_use_id"]] = {"text": _result_text(b.get("content")), "error": b.get("is_error"), "tur": e.get("toolUseResult")}
    out = []
    queued = []  # texts shown from queued_command attachments, so the same message logged again later shows once
    for line in lines:
        try:
            e = json.loads(line)
        except Exception:
            continue
        msg = e.get("message") or {}
        ts = e.get("timestamp", "")
        if e.get("type") == "attachment":
            # typed while Claude Code was busy: it takes the message mid-turn and logs it only as an attachment
            a = e.get("attachment") or {}
            if (a.get("type") == "queued_command" and (a.get("origin") or {}).get("kind", "human") == "human"
                    and a.get("commandMode", "prompt") == "prompt"):
                t = _clean_prompt(_text_of(a.get("prompt")))
                if t and not t.startswith(SKIP_PREFIXES):
                    out.append({"role": "you", "text": t[:20000], "ts": ts})
                    queued.append(t)
        elif e.get("type") == "user" and not e.get("isMeta"):
            c = msg.get("content")
            if isinstance(c, list) and any(isinstance(b, dict) and b.get("type") == "tool_result" for b in c):
                continue
            t = _clean_prompt(_text_of(c))
            if t in queued:
                queued.remove(t)
                continue
            if t.startswith("This session is being continued from a previous conversation"):
                out.append({"role": "event", "text": "Conversation was compacted here", "ts": ts})
            elif t and not t.startswith(SKIP_PREFIXES):
                out.append({"role": "you", "text": t[:20000], "ts": ts})
        elif e.get("type") == "assistant":
            for b in msg.get("content") or []:
                if not isinstance(b, dict):
                    continue
                if b.get("type") == "text" and b.get("text", "").strip():
                    out.append({"role": "claude", "text": b["text"].strip()[:40000], "ts": ts})
                elif b.get("type") == "tool_use":
                    out.append({"role": "tool", "text": _tool_brief(b), "ts": ts, "detail": _tool_detail(b, results.get(b.get("id")))})
    return out[-limit:]


def _claude_times(lines, keep=40):
    """Timestamps of Claude's recent text messages (for per-chat unread counts)."""
    from datetime import datetime
    out = []
    for line in reversed(lines):
        if '"assistant"' not in line or '"text"' not in line:
            continue
        try:
            e = json.loads(line)
        except Exception:
            continue
        if e.get("type") != "assistant":
            continue
        if any(isinstance(b, dict) and b.get("type") == "text" and b.get("text", "").strip()
               for b in (e.get("message") or {}).get("content") or []):
            try:
                out.append(datetime.fromisoformat(e.get("timestamp", "").replace("Z", "+00:00")).timestamp())
            except Exception:
                pass
            if len(out) >= keep:
                break
    return out


def parse_choices(text):
    """Numbered (1. 2. 3.) or lettered (A. B. / **A**) options in a reply that asks something."""
    if "?" not in text and not re.search(r"\b(pick|choose|which|option)\b", text, re.I):
        return []
    groups, cur, kind = [], [], None
    for line in text.splitlines():
        m = re.match(r"^\s*(?:\*\*)?(\d{1,2})[.)](?:\*\*)?\s+(.+)", line)
        k = "num"
        if not m:
            m = re.match(r"^\s*(?:[-*]\s+)?(?:\*\*)?(?:Option\s+)?([A-H])(?:\*\*)?[.):](?:\*\*)?\s+(.+)", line)
            k = "let"
        if m:
            if kind != k and cur:
                groups.append(cur); cur = []
            kind = k
            cur.append((m.group(1), m.group(2)))
        elif line.strip() and cur and not line.startswith((" ", "\t")):
            groups.append(cur); cur = []; kind = None
    if cur:
        groups.append(cur)
    for g in reversed(groups):  # the last option list is the one being asked about
        keys = [x[0] for x in g]
        seq = [str(i) for i in range(1, len(g) + 1)] if keys[0].isdigit() else [chr(65 + i) for i in range(len(g))]
        if 2 <= len(g) <= 8 and keys == seq:
            out = []
            for key, label in g:
                label = re.sub(r"[*_`]", "", label).strip()
                label = re.split(r"(?<=[.:;])\s|\s[–—-]\s", label)[0].rstrip(".:;")
                out.append({"key": key, "label": label[:70]})
            return out
    return []


def _ends_turn(kind, msg):
    """The newest message of a transcript is the end of a turn: Claude's closing text, or your Esc."""
    c = msg.get("content")
    if kind == "user":
        return "[Request interrupted" in str(c)[:200]
    if msg.get("stop_reason", "end_turn") in (None, "tool_use", "pause_turn"):
        return False
    return isinstance(c, str) or any(isinstance(b, dict) and b.get("type") == "text" for b in c or [])


SETTLE = 2.0  # seconds a finished chat may still show as working while its last text is being saved


def _settling(s, tr):
    """Claude Code marks a chat idle a moment before its closing text is in the transcript. Until it is, the newest
    reply there is an older one, so the chat isn't finished yet for anyone who reads, announces or judges it by that."""
    return (s.get("status") in ("idle", "shell") and not tr.get("settled", True)
            and 0 <= time.time() - (s.get("statusUpdatedAt") or 0) / 1000 < SETTLE)


def _scan(lines, info):
    seen_assistant, said = False, []  # said: everything the agent wrote since your last message, newest first
    for line in reversed(lines):
        try:
            e = json.loads(line)
        except Exception:
            if line.strip() and not info["last_prompt"]:
                said.append(line)  # unreadable: then last_reply isn't known to be all of it
            continue
        msg = e.get("message") or {}
        if "settled" not in info and e.get("type") in ("assistant", "user") and not e.get("isSidechain") and not e.get("isMeta"):
            info["settled"] = _ends_turn(e["type"], msg)
        if e.get("type") == "assistant":
            content = msg.get("content") or []
            if not seen_assistant:
                seen_assistant = True
                for b in reversed(content if isinstance(content, list) else []):
                    if isinstance(b, dict) and b.get("type") == "tool_use":
                        pt = {"id": b.get("id", ""), "name": b.get("name", ""), "brief": _tool_brief(b)}
                        if b.get("name") == "AskUserQuestion":
                            pt["questions"] = [
                                {"question": q.get("question", ""), "multi": bool(q.get("multiSelect")),
                                 "options": [{"label": o.get("label", ""), "description": o.get("description", "")}
                                             for o in q.get("options") or []]}
                                for q in (b.get("input") or {}).get("questions") or []]
                        info["pending_tool"] = pt
                        break
            # every text block, also the ones _text_of leaves out
            t = content if isinstance(content, str) else " ".join(str(b.get("text")) for b in content if isinstance(b, dict) and b.get("type") == "text")
            if t.strip() and not info["last_prompt"]:
                said.append(t.strip())
            if not info["last_tool"] and not info["last_reply"]:
                for b in reversed(content if isinstance(content, list) else []):
                    if isinstance(b, dict) and b.get("type") == "tool_use":
                        info["last_tool"] = _tool_brief(b)
                        break
            if not info["last_reply"]:
                t = _text_of(content).strip()
                if t:
                    paras = [x.strip() for x in re.split(r"\n\s*\n", t) if x.strip() and not x.strip().startswith("```")]
                    info["last_reply"] = (paras[-1] if paras else t)[-300:]
                    info["choices"] = parse_choices(t)
        elif e.get("type") == "user" and not e.get("isMeta") and not info["last_prompt"]:
            t = _text_of(msg.get("content")).strip()
            t = _clean_prompt(t)
            if t and not t.startswith(SKIP_PREFIXES) and "tool_result" not in str(msg.get("content"))[:200]:
                info["last_prompt"] = t[:300]
                try:
                    from datetime import datetime
                    info["last_prompt_ts"] = datetime.fromisoformat(e.get("timestamp", "").replace("Z", "+00:00")).timestamp()
                except Exception:
                    info["last_prompt_ts"] = 0
        if info["last_prompt"] and info["last_reply"]:
            break
    # is last_reply all of it? Not when the start of the turn wasn't found. And which text it was, to notice a new one
    info["reply_whole"] = bool(info["last_prompt"]) and said == [info["last_reply"]]
    info["reply_id"] = sha256("\n\n".join(said).encode("utf-8", "replace")).hexdigest()[:12]


def classify(raw, pending, reply):
    """raw status from Claude Code: busy | idle | shell (idle at the prompt
    while a background shell job it started is still running)."""
    if raw == "busy":
        return "working"
    if raw == "waiting":  # a permission prompt or question menu is open in the tab
        return "approval"
    if pending:
        return "needs_you"
    if raw in ("idle", "shell"):
        # last_reply is Claude's final paragraph: a question in it = waiting on you
        return "needs_you" if asks_you(reply) else "done"
    return raw or "unknown"


def asks_you(reply):
    """A question mark in the agent's last reply, outside code and links (`?x=1`, `a ? b : c` don't count)."""
    return "?" in re.sub(r"```.*?```|`[^`]*`|https?://\S+", "", reply or "", flags=re.S)


STATE_FILE = f"{HOME}/.claude/dashboard-state.json"
_state_lock = __import__("threading").Lock()
_pairing_codes = {}
PAIRING_SECONDS = 300
DEVICE_SECONDS = 30 * 86400


class StateUnreadable(ValueError):
    pass


def _read_state_file(path):
    """The saved state, {} if there is none yet. Raises StateUnreadable if the file is there but can't be used
    (cut short, not JSON, not an object, unreadable): then it must never be treated as empty and saved over."""
    try:
        raw = read_shared(path)
    except FileNotFoundError:
        return {}
    except OSError as e:
        raise StateUnreadable(f"can't read it ({e.strerror or e})")
    try:
        st = json.loads(raw.decode("utf-8"))
    except ValueError as e:
        raise StateUnreadable(f"not valid JSON ({str(e)[:80]})")
    if not isinstance(st, dict):
        raise StateUnreadable("not a JSON object")
    return st


_state_warned = {"key": None}


def _state_warn(key, line):
    """Log a state-file problem once per distinct problem (load_state runs every second or so)."""
    if _state_warned["key"] != key:
        _state_warned["key"] = key
        print(f"{time.strftime('%H:%M:%S')} state file: {line}", flush=True)


def load_state():
    """Hailback's saved state (pins, names, queue, paired devices, push subscriptions, settings). If the file is
    damaged, the last good copy (.bak, kept by save_state) is used instead; the next save then writes that back
    and moves the damaged file aside, so a bad file never silently turns into an empty state."""
    path = STATE_FILE
    try:
        st = _read_state_file(path)
    except StateUnreadable as e:
        try:
            if not os.path.exists(path + ".bak"):
                raise StateUnreadable("missing")
            st = _read_state_file(path + ".bak")
            _state_warn(("bak", path, str(e)), f"{path} is {e}; using the last good copy ({path}.bak)")
        except StateUnreadable as e2:
            st = {}
            _state_warn(("none", path, str(e)), f"{path} is {e} and its backup is {e2}; starting empty "
                                                 "(the damaged file is kept as .corrupt-<time> on the next save)")
    st.setdefault("push", True)
    st.setdefault("channel", "auto")   # auto | ntfy | app | both  (push=False switches all off)
    st.setdefault("webpush", [])       # browser push subscriptions from the installed app
    st.setdefault("public_url", "")    # e.g. the Cloudflare hostname, used in tap-to-open links
    st.setdefault("sessions", {})
    return st


def save_state(st):
    """Write the state (callers hold _state_lock). The version being replaced is kept as .bak when it's good; a
    damaged one is moved aside to .corrupt-<time> rather than overwritten, so it can still be recovered by hand.
    Every file is private (0600): it holds push-subscription keys and paired-device hashes."""
    path = STATE_FILE
    try:
        prev = read_shared(path)
    except FileNotFoundError:
        prev = None
    if prev is not None:
        try:
            good = isinstance(json.loads(prev.decode("utf-8")), dict)
        except ValueError:
            good = False
        if good:
            write_private(path + ".bak", prev)
        else:
            aside = f"{path}.corrupt-{time.strftime('%Y%m%d-%H%M%S')}-{secrets.token_hex(2)}"
            os.replace(path, aside)
            make_private(aside)
            print(f"{time.strftime('%H:%M:%S')} state file: moved the damaged {path} to {aside}", flush=True)
    write_private_json(path, st, indent=1)


def marker(sid):
    """escalate-pending.sh marker: priority, reason, epoch."""
    try:
        lines = open(f"{ESC_DIR}/pending-{sid}").read().splitlines()
        return {"priority": lines[0].strip(), "reason": lines[1].strip() if len(lines) > 1 else ""}
    except Exception:
        return None


# "Needs your Mac" flags: an agent writes ~/.claude/dashboard-flags/<session id>.json
# ({"reason": "...", "ts": epoch}) when the step it's blocked on can only be done at the computer
# (a system setting, a login, a hardware prompt). See bin/needs-mac. A flag lapses once you reply.
FLAG_DIR = f"{HOME}/.claude/dashboard-flags"


def mac_flag(sid, last_prompt_ts):
    path = f"{FLAG_DIR}/{sid}.json"
    try:
        f = json.load(open(path, encoding="utf-8-sig"))  # also written by needs-mac.ps1 on Windows
        ts = float(f.get("ts", 0))
        replied = float(last_prompt_ts or 0)
    except Exception:  # a damaged or hand-written flag file mustn't break the whole session list
        return None
    if ts < replied:
        try:
            os.remove(path)  # you've replied since it was set
        except OSError:
            pass
        return None
    return {"reason": str(f.get("reason", ""))[:300], "since": ts, "remind": bool(f.get("remind"))}


# Backup for agents that don't set the flag: Mac-only wording in the last reply. The explicit flag
# (bin/needs-mac) is the reliable signal; this only catches the common cases.
MAC_HINT = re.compile(
    r"System Settings|System Preferences|Privacy & Security|Keychain|Touch ID|Full Disk Access|Accessibility permission"
    r"|\b(?:on|at) (?:your|the) Mac\b|`! ?[a-z]|\btype ! ?[a-z]|\bsudo\b|in (?:your|the) (?:browser|Terminal) (?:yourself|on the Mac)"
    r"|(?:log|sign) in (?:on|in|to) .{0,40}(?:browser|Chrome|Safari)|plug (?:in|the)|\bUSB\b", re.I)


def mac_hint(reply):
    m = MAC_HINT.search(reply or "")
    if not m:
        return None
    start = max((reply or "").rfind(c, 0, m.start()) for c in ".\n!?:") + 1
    end = min([i for i in (reply.find(c, m.end()) for c in ".\n") if i != -1] or [len(reply)])
    return reply[start:end + 1].strip(" *`-")[:200]


def set_mac_flag(sid, **changes):
    """Update or remove a flag (creates one for an auto-detected flag). Returns True on success."""
    path = f"{FLAG_DIR}/{sid}.json"
    try:
        f = json.load(open(path))
    except Exception:
        if changes.get("remove") or "reason" not in changes:
            return False
        os.makedirs(FLAG_DIR, exist_ok=True)
        f = {"ts": time.time()}
    if changes.get("remove"):
        os.remove(path)
    else:
        f.update(changes)
        write_private_json(path, f)
    invalidate_sessions()
    return True


MAC_SKIP_MSG = ("I can't do that step right now: it needs my {kind} and I'm away from it. Skip it for now, note it as "
                "a pending item for later, and carry on with the rest of the task. If nothing else can be done "
                "without it, say so briefly and stop.")
MAC_DONE_MSG = "Done, I did that step on the {kind}. Please check it worked and continue."  # {kind}: Mac / PC / Linux computer


_sess_cache = {"t": 0.0, "v": None}
_sess_lock = __import__("threading").Lock()


def pending_print(s):
    """A short fingerprint of what this chat is asking right now, "" when it asks nothing. An answer that carries it
    counts only while the same request is still open (answer_key, answer_menu)."""
    pt = (s or {}).get("pending_tool")
    if not pt or s.get("state") != "approval":
        return ""
    menu = pt.get("screen_menu") or {}
    what = [s.get("session_id"), pt.get("id", ""), pt.get("name", ""), pt.get("brief", ""), pt.get("questions"),
            menu.get("question"), menu.get("options"), pt.get("seen")]  # seen: the whole box, brief can be cut; not which option is highlighted: that moves by itself
    return sha256(json.dumps(what, sort_keys=True).encode()).hexdigest()[:12]


def _still_asked(sid, seen):
    """Is the request the answer is for still the one on screen? No fingerprint (an older app) = not checked."""
    if not seen:
        return True
    invalidate_sessions()  # not the list from a second ago
    return pending_print(_session_of(sid)) == seen


def _request(name, inp):
    """What a tool call will really do, for the approval buttons: the command itself, not the agent's description."""
    what = inp.get("command") or inp.get("file_path") or inp.get("notebook_path") or inp.get("url") or inp.get("path") or ""
    if not what:
        what = json.dumps(inp, ensure_ascii=False) if inp else ""
    what = " ⏎ ".join(l for l in str(what).splitlines() if l.strip())
    label = "" if name in ("Bash", "PowerShell") else _tool_brief({"name": name})
    return _shorten(f"{label}: {what}" if label and what else label or what)


def _yes_and_more(option):
    """Is this the "Yes, and don't ask again" kind of option? Never the one that switches to auto mode."""
    return bool(option.startswith("Yes") and re.search(r"don.t ask again|always allow|accept edits|allow all edits", option) and "auto mode" not in option)


def _shorten(t, most=400):
    """Cut text says so at the start, where a short label still shows it."""
    return t if len(t) <= most else f"(LONG, {len(t)} characters: read all of it in the chat) {t[:most]}…"


def _box_shows(call, box, cwd):
    """Is this tool call surely the one in the permission box? Tools we don't know: no, then the box's own text is used."""
    name, inp = call
    tight = lambda t: re.sub(r"\s+", "", str(t or ""))
    if name == "Bash":
        return box["kind"] == "Bash command" and tight(inp.get("command")) == tight(box["body"])
    kinds, path = {"Write": ("Create file", "Overwrite file"), "Edit": ("Edit file",)}.get(name, ()), str(inp.get("file_path") or "")
    return bool(box["kind"] in kinds and path and box["shown"]
                and os.path.normpath(os.path.join(os.path.expanduser(cwd), box["shown"][0])) == os.path.normpath(path))


def _asked_for(s, pt):
    """The request a Claude Code chat waits on, as `pending_tool`. The transcript can be behind: it may still hold the
    request before, or several at once. So its text counts only when one call is open and the screen shows that one;
    otherwise the text comes from the screen."""
    calls = _open_calls(s["session_id"])
    text = providers.screen_text(s["tty"], lines=60, max_age=1.5) if TTY_RE.match(s.get("tty") or "") else ""
    menu, box = providers.screen_menu(text), voicectl.prompt_box(text)
    if not box and pt.get("name") == "AskUserQuestion" and any(n == "AskUserQuestion" for n, _ in calls):
        return pt  # with a permission box up, its keys would answer that instead
    one = calls[0] if len(calls) == 1 else None
    if one and not (_box_shows(one, box, s.get("cwd") or "") if box else one[0] == "ExitPlanMode"):  # a plan has no box
        one = None
    about = pt.get("brief", "") if one else ""
    if one:
        name, brief = one[0], _request(*one)
    elif box:
        name, brief = box["kind"], _shorten(" ⏎ ".join(x for x in ("" if box["kind"] == "Bash command" else box["kind"] + ":", *box["shown"]) if x).replace(": ⏎ ", ": "))
    elif calls or not menu:
        name, brief = "unknown", "(Can't tell which request is open: read it in the chat)"
    else:
        return None  # another menu: its own options become buttons
    options = [o.strip() for o in (menu or {}).get("options") or []]
    if options and not ("Yes" in options and any(re.match(r"No\b", o) for o in options)):
        # not a plain yes or no (a plan to accept...): its real options, not our three
        return {"name": "menu", "brief": brief, "about": about, "seen": desk.seen(box), "screen_menu": {**menu, "question": f"{brief} · {menu['question']}"}}
    return {"id": pt.get("id", "") if one else "", "name": name, "brief": brief, "about": about, "seen": desk.seen(box), "options": options,
            "second": next(iter([o for o in options if _yes_and_more(o)]), "")}  # what the middle button really does; "" = no such option


def _type_no(sid, s, index, same):
    """No, by its number: that needs no key press in front, so it works from any app and on a locked Mac. The Enter
    after it in Terminal finds an empty input box: a No ends the step, with the other requests in it."""
    return press_key(sid, str(index + 1)) if same(providers.screen_text(s.get("tty") or "", lines=60, max_age=0)) else "changed"


def answer_key(sid, key, seen=""):
    s = _session_of(sid) or {}
    pt = s.get("pending_tool") or {}
    ours = key in ("1", "2", "3") and os.name != "nt" and s.get("agent") == "claude-code" and s.get("state") == "approval" \
        and pt.get("name") and not pt.get("questions") and not pt.get("screen_menu")
    # a fresh look first: the check below then compares with the screen as it is now, not a second ago
    text = providers.screen_text(s.get("tty") or "", lines=60, max_age=0) if ours else ""
    if not _still_asked(sid, seen):
        return "changed"
    if not ours and s.get("agent") == "claude-code" and TTY_RE.match(s.get("tty") or ""):
        # the number has to mean what the app showed: not when a permission box or another menu is up now
        text = providers.screen_text(s["tty"], lines=60, max_age=0)
        menu, qs = providers.screen_menu(text), pt.get("questions")
        if voicectl.prompt_box(text) or (qs and not any(desk.on_screen(q, menu) for q in qs)):
            return "changed" if qs else "its options aren't a plain yes or no, so nothing was pressed. Answer it in the chat"
    if not ours:
        return press_key(sid, key)
    # The apps' Yes, "Yes, don't ask again" and No send 1, 2 and 3. On screen No can be 2, 3 or 4, and 3 (or 2) can be
    # "Yes, and switch to auto mode": find each by its words
    options = [o.strip() for o in (providers.screen_menu(text) or {}).get("options") or []]
    fits = {"1": lambda o: o == "Yes", "3": lambda o: re.match(r"No\b", o),
            "2": _yes_and_more}[key]
    at = [i for i, o in enumerate(options) if fits(o)]
    if len(at) != 1:
        return "that option isn't on its screen, so nothing was pressed. Answer it in the chat"
    # Yes: only Enter on the highlighted option, with the same box still up. In Terminal an Enter follows a typed
    # number, which could say yes to the next request
    was = voicectl.prompt_box(text)
    if not was and key != "3":
        return "couldn't read the whole request on its screen, so nothing was pressed. Answer it in the chat"
    same = lambda now: voicectl.prompt_box(now) == was and [o.strip() for o in (providers.screen_menu(now) or {}).get("options") or []] == options
    if key == "3":
        return _type_no(sid, s, at[0], same)
    r = screen_choose(sid, at[0], still=same)
    return "ok" if r.get("ok") else r.get("error") or "not answered"


def answer_menu(sid, index, seen=""):
    s = _session_of(sid) or {}
    if not seen or os.name == "nt" or not TTY_RE.match(s.get("tty") or ""):
        return screen_choose(sid, index) if _still_asked(sid, seen) else {"ok": False, "error": "changed"}
    # the screen as it is now, compared with what was shown; and it has to stay that way until Enter
    look = lambda text: (voicectl.prompt_box(text), *[(providers.screen_menu(text) or {}).get(k) for k in ("question", "options")])
    was = look(providers.screen_text(s["tty"], lines=60, max_age=0))
    if not _still_asked(sid, seen):
        return {"ok": False, "error": "changed"}
    return screen_choose(sid, index, still=lambda text: look(text) == was)


VOICE = voicectl.Claude()
_desk_claude = desk.Claude()
DESK = desk.Notes(_desk_claude, os.environ.get("HAILBACK_DESK") or os.path.join(HOME, ".config", "hailback", "desk-notes.json"))


def _not_a_chat(pid):
    """Hailback's own Claude processes: Claude Code records them like any other session."""
    return pid == VOICE.pid or pid in _desk_claude.pids


def _desk_note(s):
    """The summary of a chat's last answer, or None while it's being made."""
    def source():
        turns = (conversation(s["session_id"], 60) if s.get("agent") == "claude-code" else providers.conversation(s)) or []
        at = max((i for i, t in enumerate(turns) if t.get("role") == "you"), default=-1)
        # all it wrote after its last tool: an answer can be more than one text
        answer, last = [], turns[at + 1:]
        for t in reversed(last):
            if t.get("role") == "claude":
                answer.insert(0, str(t.get("text") or ""))
            elif answer:
                break
        return str(turns[at].get("text") or "") if at >= 0 else "", _VOICE_LINE.sub("", "\n\n".join(answer)).strip()
    return DESK.get(s["session_id"], desk.reply_key(s), source)


def _answers(lines):
    """Every answer in a transcript as _scan names it: {reply_id: what it wrote after its last tool}. An answer that went on later
    is there under each id it had."""
    said, last, out = [], [], {}
    for line in lines:
        try:
            e = json.loads(line)
        except ValueError:
            if line.strip():
                said.append(line)
            continue
        c = (e.get("message") or {}).get("content")
        if e.get("type") == "assistant":
            blocks = c if isinstance(c, list) else [{"type": "text", "text": c}] if isinstance(c, str) else []
            for b in blocks:
                if isinstance(b, dict) and b.get("type") == "tool_use":
                    last = []
                elif isinstance(b, dict) and b.get("type") == "text" and str(b.get("text") or "").strip():
                    last = [*last, str(b["text"]).strip()]
            t = c if isinstance(c, str) else " ".join(str(b.get("text")) for b in blocks if isinstance(b, dict) and b.get("type") == "text")
            if t.strip():
                said.append(t.strip())
                out[sha256("\n\n".join(reversed(said)).encode("utf-8", "replace")).hexdigest()[:12]] = "\n\n".join(last)
        elif e.get("type") == "user" and not e.get("isMeta"):
            t = _clean_prompt(_text_of(c).strip())
            if t and not t.startswith(SKIP_PREFIXES) and "tool_result" not in str(c)[:200]:
                said, last = [], []
    return out


def desk_answer(sid, reply):
    """All of the answer a Desk card is about, also when that chat has gone on since; never another one in its place."""
    no = lambda why: {"ok": False, "error": why}
    if not reply:
        return no("This card isn't about an answer.")
    paths = glob.glob(f"{PROJ_DIR}/*/{sid}.jsonl") if SID_RE.match(sid or "") else []
    if paths:
        path = max(paths, key=os.path.getmtime)
        try:
            for window in (3_000_000, 32_000_000):  # the newest are nearly always asked for
                with open(path, "rb") as f:
                    f.seek(max(0, os.path.getsize(path) - window))
                    text = _answers(f.read().decode("utf-8", "replace").splitlines()).get(reply)
                if text is not None:
                    text = _VOICE_LINE.sub("", text).strip()
                    return {"ok": True, "text": text} if text else no("It ended with a step and wrote nothing after it.")
                if os.path.getsize(path) <= window:
                    break
        except OSError:
            return no("Its log can't be read right now.")
    s = _session_of(sid)
    if s and s.get("agent") != "claude-code" and desk.reply_key(s) == reply:
        parts = []
        for t in reversed(providers.conversation(s) or []):
            if t.get("role") == "claude":
                parts.insert(0, str(t.get("text") or ""))
            elif parts or t.get("role") == "you":
                break
        if parts:
            return {"ok": True, "text": "\n\n".join(parts)}
    return no("That answer isn't in the chat's log any more." if s or paths else "That chat has ended, and its log isn't on this computer.")


# the line for reading aloud (tools/voice_hook.py) often leaves out what a yes would do: the summary is made without it
_VOICE_LINE = re.compile(r"^[ \t>*_-]*\**Voice:\**.*$", re.M | re.I)


def _desk_request(s):
    text = providers.screen_text(s["tty"], lines=60, max_age=0) if TTY_RE.match(s.get("tty") or "") else ""
    calls = _open_calls(s["session_id"]) if s.get("agent") == "claude-code" else []
    return desk.request(s.get("pending_tool") or {}, calls, voicectl.prompt_box(text), providers.screen_menu(text), s.get("cwd") or "", _box_shows)


def desk_cards():
    d = desk.cards(sessions(), _desk_note, _desk_request, voicectl.view, voicectl.title, time.time())
    with _state_lock:
        d["queued"] = {sid: len(q) for sid, q in (load_state().get("queue") or {}).items() if q}  # said to a chat, not yet given to it
    return d


def _voice_recent(s):
    """What you last said in a chat, so a vague command can be matched to it."""
    try:
        turns = conversation(s["session_id"], 40) if s.get("agent") == "claude-code" else providers.conversation(s)
        return [str(t.get("text", ""))[:160] for t in turns if t.get("role") == "you"][-4:]
    except Exception:
        return []


def _open_calls(sid):
    """Tool calls in the chat's transcript that have no result yet: [(name, input)]."""
    paths = glob.glob(f"{PROJ_DIR}/*/{sid}.jsonl") if SID_RE.match(sid or "") else []
    if not paths:
        return []
    with open(max(paths, key=os.path.getmtime), "rb") as f:
        f.seek(max(0, os.path.getsize(f.name) - 400_000))
        lines = f.read().decode("utf-8", "replace").split("\n")
    asked, done = {}, set()
    for line in lines:
        try:
            blocks = json.loads(line)["message"]["content"]
        except (ValueError, KeyError, TypeError):
            continue
        for b in blocks if isinstance(blocks, list) else []:
            if isinstance(b, dict) and b.get("type") == "tool_use":
                asked[b.get("id")] = (b.get("name") or "", b.get("input") if isinstance(b.get("input"), dict) else {})
            elif isinstance(b, dict) and b.get("type") == "tool_result":
                done.add(b.get("tool_use_id"))
    return [c for i, c in asked.items() if i not in done]


def _permission(s, text=None):
    """The permission prompt on a Claude Code chat's screen right now (voicectl.permission), or None."""
    if os.name == "nt" or s.get("agent") != "claude-code" or not TTY_RE.match(s.get("tty") or ""):
        return None  # Windows: its menu keys go in one burst, without a last look before Enter
    if text is None:
        text = providers.screen_text(s["tty"], lines=60, max_age=0)
    return voicectl.permission(text, providers.screen_menu(text), _open_calls(s["session_id"]), os.path.expanduser(s.get("cwd") or ""))


def voice_answer(sid, do, seen):
    """Answer the request that was read out, if that exact one is still on screen."""
    invalidate_sessions()
    s = _session_of(sid)
    p = _permission(s) if s and s.get("state") == "approval" else None
    if not p or not seen or p["print"] != seen or do not in ("approve", "deny") or (do == "approve" and not p["what"]):
        return {"ok": False, "error": "changed"}
    same = lambda text: (_permission(s, text) or {}).get("print") == seen
    if do == "deny":
        res = _type_no(s["session_id"], s, p["no"], same)
        return {"ok": res == "ok", "error": None if res == "ok" else res}
    return screen_choose(s["session_id"], p["yes"], still=same)


_voice_about = (None, 0.0)  # the chat you last named by voice, and when


def voice_decide(heard, open_sid, asked, open_mic=False, tasks=(), earlier=(), said=(), threads=()):
    global _voice_about
    ss = [s for s in sessions() if s.get("agent") != "shell" and not s.get("archived")]
    t0 = time.time()
    d = voicectl.decide(heard, open_sid, ss, asked, VOICE, _voice_recent, trust=bool(CONFIG.get("voice_trust")), look=_permission,
                        folders=[f["path"] for f in trusted_folders()[:30]], open_mic=open_mic, about=_voice_about[0] if t0 - _voice_about[1] < 180 else None, tasks=tasks, earlier=earlier, said=said, threads=threads)
    d["trust"] = bool(CONFIG.get("voice_trust"))  # the Desk asks only what `confirm` asks
    if (d.get("post") or {}).get("path") in desk.PRESSES:  # which request this answers, as the Desk's card knows it. Read after deciding: a newer one won't match
        invalidate_sessions()
        d["shown"] = (_session_of(str(d["post"]["body"].get("sid") or "")) or {}).get("pending_print") or ""
    if not d.get("ignored"):
        i = voicectl._named_chat(heard, ss)
        sid = ss[i]["session_id"] if i is not None else _voice_about[0] if t0 - _voice_about[1] < 180 else None
        _voice_about = (sid, t0)
    # what was decided and how long it took, never the words
    _log(f"voice: {d['do']} {(d.get('sid') or '')[:8]} in {time.time() - t0:.1f} s ({VOICE.count} asked, {VOICE.tokens} tokens since start)")
    return d


_whisper_used = 0.0


def _warm_whisper():
    """The first request after a while takes seconds (its model is read back into memory): done while you still speak."""
    global _whisper_used
    if time.time() - _whisper_used < 60:
        return
    _whisper_used = time.time()
    import struct
    import urllib.request
    n = 16000
    wav = b"RIFF" + struct.pack("<I", 36 + 2 * n) + b"WAVEfmt " + struct.pack("<IHHIIHH", 16, 1, 1, 16000, 32000, 2, 16) + b"data" + struct.pack("<I", 2 * n) + bytes(2 * n)
    form = b'--w\r\nContent-Disposition: form-data; name="file"; filename="a.wav"\r\nContent-Type: audio/wav\r\n\r\n' + wav + b"\r\n--w--\r\n"
    try:
        urllib.request.urlopen(urllib.request.Request(CONFIG.get("whisper_url", "http://127.0.0.1:8178/inference"), form,
                                                      {"Content-Type": "multipart/form-data; boundary=w"}), timeout=30).read()
    except Exception:
        pass  # not installed: the live words are used


def desk_decide(card, heard, asked, **k):
    """voice_decide for what you said or typed while a Desk card was in front of you."""
    def find(sid):
        invalidate_sessions()
        return _session_of(sid)
    return desk.on_card(card, find, voicectl.view, voicectl.title, lambda said: voice_decide(heard, "", asked, said=said, **k), _desk_request,
                        trust=bool(CONFIG.get("voice_trust")), words=0 if asked else len(heard.split()))


def voice_end(sid, seen):
    """End the chat you said yes to, unless something happened in it since you were asked."""
    invalidate_sessions()
    s = _session_of(sid)
    if not s:
        return {"ok": False, "error": "that session is no longer running"}
    if not seen or voicectl.view(s) != seen:
        return {"ok": False, "error": "changed"}
    return end_session(s["session_id"])


def voice_end_many(chats):
    """End the finished chats you said yes to, a few at a time (each takes seconds). One that changed since is left
    alone, and named."""
    from concurrent.futures import ThreadPoolExecutor

    def one(c):
        sid, seen = (str(c.get("sid", "")), str(c.get("view") or "")) if isinstance(c, dict) else ("", "")
        s = _session_of(sid)
        if not s:
            return "gone", ""
        r = voice_end(sid, seen) if s.get("state") == "done" else {"error": "changed"}
        return "ended" if r.get("ok") else "changed" if r.get("error") == "changed" else "failed", voicectl.title(s)
    with ThreadPoolExecutor(4) as ex:
        res = list(ex.map(one, chats[:10] if isinstance(chats, list) else []))
    of = lambda how: [t for h, t in res if h == how]
    said = f"Ended {len(of('ended'))}."
    if of("changed"):
        said += f" I left {', '.join(of('changed'))}: something changed there."
    if of("failed"):
        said += f" {', '.join(of('failed'))} didn't stop."
    if of("gone"):
        said += f" {len(of('gone'))} had already ended."
    return {"ok": bool(of("ended")), "said": said, "error": None if of("ended") else "changed"}


# The main chat: one Claude chat that runs the others for you (tools/hb.py), started when it's first needed.
MAIN_FILE = os.environ.get("HAILBACK_MAIN") or os.path.join(HOME, ".config", "hailback", "main-chat.json")
_main_lock = __import__("threading").Lock()
_main_early = []  # said while it was still starting


def _main_info():
    try:
        with open(MAIN_FILE, encoding="utf-8") as f:
            return json.load(f)
    except (OSError, ValueError):
        return {}


def _main_save(**kw):
    os.makedirs(os.path.dirname(MAIN_FILE), exist_ok=True)
    with os.fdopen(os.open(MAIN_FILE + ".tmp", os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600), "w", encoding="utf-8") as f:
        json.dump({**kw, "url": f"http://127.0.0.1:{PORT}"}, f)
    os.replace(MAIN_FILE + ".tmp", MAIN_FILE)


def _main_named(tty):
    """Wait for the new chat to be listed, then mark it: the hook tells it what it is by its id."""
    for _ in range(240):
        time.sleep(0.5)
        invalidate_sessions()
        s = next((x for x in sessions() if x["tty"] == tty and x.get("agent") == "claude-code" and not x.get("starting")), None)
        if not s:
            continue
        sid = s["session_id"]
        with _state_lock:
            st = load_state()
            st["sessions"].setdefault(sid, {}).update(title="Main chat", pinned=True)
            save_state(st)
        with _main_lock:
            _main_save(session_id=sid, tty=tty)
            early, _main_early[:] = _main_early[:], []
        invalidate_sessions()
        for t in early:
            queue_action(sid, "add", t)
        return
    with _main_lock:
        _main_early.clear()


def voice_main(text):
    """Give your words to the main chat; start it if it isn't open."""
    text = voicectl.plain_message(text)[:4000]
    if not text:
        return {"ok": False, "error": "nothing was said"}
    with _main_lock:
        info = _main_info()
        s = _session_of(info["session_id"]) if info.get("session_id") else None
        if not s and time.time() - info.get("starting", 0) < 120:
            _main_early.append(text)
            return {"ok": True, "queued": True}
        if not s:
            r = _tmux_new_session(str(CONFIG.get("main_chat") or "~"), text, "claude-code", terminal_tab=False)
            if not r.get("ok"):
                return r
            _main_save(starting=time.time(), tty=r["tty"])
            __import__("threading").Thread(target=_main_named, args=(r["tty"],), daemon=True).start()
            return {"ok": True, "tty": r["tty"]}
    if s.get("state") == "approval":
        return {"ok": False, "error": "the main chat is waiting for your approval first"}
    if s.get("state") == "working":
        res = queue_action(s["session_id"], "add", text)
        return {"ok": bool(res.get("ok")), "error": res.get("error"), "queued": True, "sid": s["session_id"]}
    res = send_text(s.get("tty") or "", text)
    return {"ok": res == "ok", "error": None if res == "ok" else res, "sid": s["session_id"]}


VOICE_HISTORY = os.path.expanduser("~/.config/hailback/voice-history.jsonl")
VOICE_KEEP = 1000  # newest entries
VOICE_OUTCOMES = {"done": "Done", "started": "The new chat was started", "failed": "It didn't work",
                  "unanswered": "No answer within 90 seconds, so nothing was done", "cancelled": "Cancelled, so nothing was done"}
_vh_lock = __import__("threading").Lock()


def voice_history():
    try:
        with open(VOICE_HISTORY, encoding="utf-8") as f:
            lines = f.read().split("\n")
    except OSError:
        return []
    out = []
    for line in lines:
        try:
            out.append(json.loads(line))
        except ValueError:
            continue
    return out


def note_voice(**e):
    """One line of the voice history: what was heard, what it answered, how it went. On this computer only, readable by
    you only, and only when the app asks for it (Settings). Never sound, and never the command of an approval."""
    e = {"ts": round(time.time(), 1), **{k: v[:600] if isinstance(v, str) else v for k, v in e.items() if v not in (None, "")}}
    with _vh_lock:
        rows = voice_history()[-VOICE_KEEP + 1:] + [e]
        os.makedirs(os.path.dirname(VOICE_HISTORY), exist_ok=True)
        tmp = VOICE_HISTORY + ".tmp"
        with os.fdopen(os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600), "w", encoding="utf-8") as f:
            f.write("".join(json.dumps(r, ensure_ascii=False) + "\n" for r in rows))
        os.replace(tmp, VOICE_HISTORY)


def _voice_result(r, keep):
    if keep:
        note_voice(do="result", answer="Queued" if r.get("queued") and r.get("ok") else "Done" if r.get("ok") else f"Not done: {r.get('error') or 'unknown reason'}")
    return r


def _approval_open():
    return any(s.get("state") == "approval" for s in sessions())


def _voice_said(d, waiting):
    """The answer as the history may keep it. `waiting`: a chat has an approval open, and Claude saw its command, so
    any words that could come from Claude or from that request are left out, not only the approval's own question."""
    path = (d.get("post") or {}).get("path")
    if path == "api/voice/answer":
        return re.split(r"[?:] ", d.get("confirm") or d.get("say") or "")[0] + " (the request itself isn't saved)"
    said = d.get("confirm") or d.get("say") or ""
    if said and (waiting or path in ("api/key", "api/screen-choose")) and path not in ("api/voice/end", "api/voice/end-many", "api/interrupt"):
        return "(not saved: a chat was waiting for an approval)"
    return said


def voice_send(sid, text, seen):
    """Send a spoken message by chat id, only if the chat still looks the way it did when you were asked."""
    text = voicectl.plain_message(text)
    if not text:
        return {"ok": False, "error": "there is no message to send"}
    invalidate_sessions()
    s = _session_of(sid)
    if not s:
        return {"ok": False, "error": "that session is no longer running"}
    if voicectl.view(s) != seen:
        return {"ok": False, "error": "changed"}
    if s.get("state") == "approval":
        return {"ok": False, "error": "that chat is waiting for an approval"}
    if s.get("state") == "working":
        res = queue_action(s["session_id"], "add", text)
        return {"ok": bool(res.get("ok")), "error": res.get("error"), "queued": True}
    res = send_text(s.get("tty") or "", text)
    return {"ok": res == "ok", "error": None if res == "ok" else res}


def _status_files():
    """Changes when a Claude Code chat starts, ends, or goes busy or idle (it rewrites its small file only then)."""
    out = []
    for f in glob.glob(f"{SESS_DIR}/*.json"):
        try:
            out.append((f, os.stat(f).st_mtime_ns))
        except OSError:
            pass
    return sorted(out)


def sessions(max_age=1.0):
    """Session list, computed at most once per `max_age` seconds however many clients poll, and at once when a
    Claude Code chat's status changed, so a finished reply is noticed (and read aloud) without that wait."""
    with _sess_lock:
        seen = _status_files()
        if _sess_cache["v"] is not None and time.time() - _sess_cache["t"] < max_age and seen == _sess_cache.get("seen"):
            return _sess_cache["v"]
        v = _sessions_uncached()
        note_starting(v)
        if carry_over_state(v):  # a pin, name or queued message from startup moved: list it under the real id
            v = _sessions_uncached()
        for s in v:
            s["pending_print"] = pending_print(s)
        if any([s.pop("settling", False) for s in v]):
            seen = None  # look again next time: its last text can be there any moment
        _sess_cache.update(t=time.time(), v=v, seen=seen)
        return v


# A New chat is listed under a stand-in id while Claude Code starts (providers.tab_id, flagged "starting"),
# then under its real session id once Claude Code writes its session file. The helpers below let anything
# still holding the stand-in id (an open chat, an API call, state saved meanwhile) carry on. Only ids really
# listed as "starting" count, and only if they had no saved state (per-chat entry or queue) when first listed
# so: a shell or Codex tab has the same id while `claude` run in it by hand starts (folder-trust question
# included), and that must not hand the tab's chat (its mute, archive, title, queue) to Claude Code. A New chat
# tab is new, so it has none. (Limiting this to tabs opened by New chat instead would miss Claude Code
# started in a fresh tab outside Hailback, and New chat on Windows, where the tab isn't known when it opens.)
STARTING_KEEP = 600.0  # a stand-in id still resolves this long after it was last listed
_starting_seen = {}    # stand-in id -> (tty, last time listed as starting); tty "" = had state, never hands over
_starting_lock = __import__("threading").Lock()  # request threads read it while sessions() updates it


def note_starting(ss):
    """Record the stand-in ids in a freshly computed session list (sessions() calls this for each one)."""
    now = time.time()
    listed = [x for x in ss if x.get("starting") and x.get("tty")]

    def with_state():  # ids of chats with saved state: first listed as starting, such a chat is someone else's tab
        st = load_state()
        return set(st.get("sessions") or {}) | {k for k, v in (st.get("queue") or {}).items() if v}
    with _starting_lock:
        fresh = any(x["session_id"] not in _starting_seen for x in listed)
    had = with_state() if fresh else None
    with _starting_lock:
        for x in listed:
            sid = x["session_id"]
            prev = _starting_seen.get(sid)
            if prev is None and had is None:  # dropped by another thread meanwhile (rare)
                had = with_state()
            ok = sid not in had if prev is None else bool(prev[0])
            _starting_seen[sid] = (x["tty"] if ok else "", now)
        for k, (_, t) in list(_starting_seen.items()):
            if now - t > STARTING_KEEP:
                _starting_seen.pop(k, None)


def _handoff_target(sid, ss):
    """The real Claude Code session that replaced the stand-in id `sid` (same tab), or None."""
    with _starting_lock:
        tty, t = _starting_seen.get(sid, ("", 0.0))
    if not tty or time.time() - t > STARTING_KEEP:
        return None
    return next((x for x in ss if x.get("agent") == "claude-code" and not x.get("starting") and x.get("tty") == tty
                 and sid in providers.starting_ids(x["tty"], x.get("pid"))), None)


def _session_of(sid, max_age=1.0):
    """The listed session with this id. An id a tab had while Claude Code was starting finds that tab's
    real session, so a chat opened (or an action started) during startup keeps working afterwards."""
    ss = sessions(max_age)  # already recorded its stand-in ids (note_starting) when it computed this list
    s = next((x for x in ss if x["session_id"] == sid), None)
    if s or not SID_RE.match(sid or ""):
        return s
    return _handoff_target(sid, ss)


def carry_over_state(ss):
    """Move per-chat state (name, pin, mute, seen, priority, park, queued messages) saved under a stand-in
    id to the real session that replaced it. Returns True if anything moved. Never waits for the state
    lock: a caller already holding it (it may be listing sessions) just has it done on the next look."""
    live = {x["session_id"] for x in ss}
    if not any(x.get("agent") == "claude-code" and not x.get("starting") and x.get("tty") for x in ss):
        return False
    if not _state_lock.acquire(blocking=False):
        return False
    try:
        st = load_state()
        per, qs = st.get("sessions") or {}, st.get("queue") or {}
        moved = False
        for old in [k for k in set(per) | set(qs) if k not in live]:
            x = _handoff_target(old, ss)
            if not x:
                continue
            new = x["session_id"]
            if old in per:
                per[new] = {**per.pop(old), **(per.get(new) or {})}  # anything set on the real id wins
            if old in qs:
                qs[new] = qs.pop(old) + qs.get(new, [])  # messages queued during startup go first
            _log(f"handoff: state of {old[:8]} moved to {new[:8]}")
            moved = True
        if moved:
            st["sessions"], st["queue"] = per, qs
            save_state(st)
        return moved
    finally:
        _state_lock.release()


def invalidate_sessions():
    _sess_cache["t"] = 0.0


def avatar_chats():
    """What the Mac app's avatar needs, once a second: from Claude Code's own files only. sessions() also asks the
    Terminal app about its tabs, which can take seconds."""
    st = load_state()
    out = []
    for f in glob.glob(f"{SESS_DIR}/*.json"):
        try:
            s = json.load(open(f))
        except Exception:
            continue
        sid = s.get("sessionId")
        if not s.get("pid") or not sid or _not_a_chat(s["pid"]) or not alive(s["pid"]):
            continue
        tr = transcript_info(sid)
        state = classify(s.get("status"), marker(sid) is not None, tr.get("last_reply", ""))
        mine = st["sessions"].get(sid, {})
        if state not in ("working", "approval"):
            if mine.get("archived") and state != "needs_you":
                continue
            if mine.get("parked"):
                state = "waiting_others"
        out.append({"id": sid, "state": state, "tool": tr.get("tool_running"), "tool_failed_at": tr.get("tool_failed_at"),
                    "last_activity": tr.get("last_activity") or 0, "feeling": feelings.read(sid)})
    return out


def _menu_on(tty):
    scr = providers.screen_text(tty, lines=60, max_age=1.5)
    qs = providers.screen_questions(scr)
    if qs:
        return {"name": "AskUserQuestion", "brief": "", "questions": qs, "from_screen": True}
    sm = providers.screen_menu(scr)
    return {"name": "menu", "brief": sm["question"], "screen_menu": sm} if sm else None


def _sessions_uncached():
    st = load_state()
    ttys = pid_ttys()
    tabs = terminal_tabs()
    out = []
    for f in glob.glob(f"{SESS_DIR}/*.json"):
        try:
            s = json.load(open(f))
        except Exception:
            continue
        pid = s.get("pid")
        if not pid or not s.get("sessionId") or _not_a_chat(pid) or not alive(pid):  # voice control's own Claude isn't a chat
            continue
        sid = s["sessionId"]
        tr = transcript_info(sid)
        mk = marker(sid)
        pending = mk is not None
        mine = st["sessions"].get(sid, {})
        settling = _settling(s, tr)
        if settling:
            s["status"] = "busy"
        state = classify(s.get("status"), pending, tr.get("last_reply", ""))
        parked = mine.get("parked")
        if parked and state in ("working", "approval"):
            parked = None  # it moved on; the park no longer applies
        mf = mac_flag(sid, tr.get("last_prompt_ts")) if state not in ("working", "approval") else None
        if not mf and state == "needs_you" and (h := mac_hint(tr.get("last_reply", ""))):
            mf = {"reason": h, "since": s.get("statusUpdatedAt", 0) / 1000, "remind": False, "auto": True}
        if mf:
            state, parked = "needs_you", None
        if parked:
            state = "waiting_others"
        tty = ttys.get(pid, "")
        title = tabs.get(tty, "")
        # an open question or prompt the transcript doesn't show yet (Claude Code writes it once answered):
        # read it from the screen instead
        screen_q = None
        if state == "approval" and not (tr.get("pending_tool") or {}).get("name") and TTY_RE.match(tty or ""):
            screen_q = _asked_for({"session_id": sid, "tty": tty, "cwd": s.get("cwd", "")}, {}) if voicectl.prompt_box(providers.screen_text(tty, lines=60, max_age=1.5)) else _menu_on(tty)
        # a menu Claude Code drew itself (/model, /resume, /config...): its options become buttons
        screen_m = None
        if state not in ("working", "approval") and TTY_RE.match(tty or ""):
            screen_m = providers.screen_menu(providers.screen_text(tty, lines=60, max_age=1.5))
            if screen_m:
                state, parked, mf = "approval", None, None
        out.append({
            "pid": pid,
            "session_id": sid,
            "name": s.get("name", ""),
            "cwd": s.get("cwd", "").replace(HOME, "~"),
            "raw_status": s.get("status", ""),
            "settling": settling,
            "state": state,
            "priority": mine.get("priority") or (mk or {}).get("priority") or "",
            "escalation_reason": (mk or {}).get("reason", ""),
            "parked": parked,
            "pinned": bool(mine.get("pinned")),
            # archived chats come back by themselves while they're busy or need you
            "archived": bool(mine.get("archived")) and state not in ("working", "approval", "needs_you"),
            "muted": bool(mine.get("muted")),
            "seen": mine.get("seen", 0),
            "agent": "claude-code", "agent_label": "Claude Code", "level": 2,
            "since": (s.get("statusUpdatedAt") or s.get("updatedAt") or 0) / 1000,
            "started": (s.get("startedAt") or 0) / 1000,
            "tty": tty,
            "tab_title": re.sub(r"^[✳◐◑◒◓⠂⠐·✻✽✶✢*]\s*", "", title),
            "pending_escalation": pending,
            "needs_mac": mf,
            "background_job": s.get("status") == "shell",
            "kind": s.get("kind", ""),
            "entrypoint": s.get("entrypoint", ""),  # "claude-desktop": a Code chat in the Claude desktop app (no terminal)
            "version": s.get("version", ""),
            **tr,
        })
        if screen_m:
            out[-1]["pending_tool"] = {"name": "menu", "brief": screen_m["question"], "screen_menu": screen_m}
        if screen_q:
            out[-1]["pending_tool"] = screen_q
        elif state == "approval" and (tr.get("pending_tool") or {}).get("name") and os.name != "nt":
            out[-1]["pending_tool"] = _asked_for({**out[-1], "tty": tty}, tr["pending_tool"]) or _menu_on(tty)
    # every other terminal tab (Codex, Gemini, shells, any program), through the agent providers
    try:
        tracked = set(st.get("tracked_ttys", []))
        for d in providers.other_tabs({x["tty"] for x in out if x["tty"]}, tabs,
                                      show_idle=lambda t: CONFIG.get("show_idle_shells", False) or t in tracked):
            mine = st["sessions"].get(d["session_id"], {})
            state = "approval" if (d.get("pending_tool") or {}).get("screen_menu") else \
                "working" if d["raw_status"] == "busy" else \
                ("needs_you" if d["level"] >= 1 and asks_you(d.get("last_reply", "")) else "done")
            parked = mine.get("parked") if state != "working" else None
            mf = mac_flag(d["session_id"], d.get("last_prompt_ts")) if state != "working" else None
            if mf:
                state, parked = "needs_you", None
            if parked:
                state = "waiting_others"
            d.update(needs_mac=mf, state=state, priority=mine.get("priority", ""), escalation_reason="", parked=parked,
                     pinned=bool(mine.get("pinned")), muted=bool(mine.get("muted")), seen=mine.get("seen", 0),
                     archived=bool(mine.get("archived")) and state not in ("working", "needs_you"),
                     pending_escalation=False, kind="tab", version="", name=d["name"])
            out.append(d)
    except Exception as e:
        print(f"providers error: {e!r:.200}", flush=True)
    qs = st.get("queue") or {}
    main_sid = _main_info().get("session_id")
    for x in out:
        x["queue"] = qs.get(x["session_id"], [])
        # a name you gave the chat wins over the Terminal tab title everywhere (list, pushes, alerts)
        custom = ((st.get("sessions") or {}).get(x["session_id"]) or {}).get("title")
        x["terminal_title"] = x.get("tab_title", "")
        if main_sid and x["session_id"] == main_sid:
            x["main"] = True
        x["term"] = term_eligible(x) == ""
        if custom:
            x["tab_title"], x["custom_title"] = custom, True
    order = {"approval": 0, "needs_you": 1, "working": 2, "waiting_others": 3, "done": 4}
    prio = {"P0": 0, "P1": 1, "P2": 2, "P3": 3}
    out.sort(key=lambda x: (order.get(x["state"], 9), prio.get(x["priority"], 5), -x["since"]))
    return out


@terminal_action(lambda *a, **k: False)
def focus_tab(tty):
    if not TTY_RE.match(tty):
        return False
    script = '''on run argv
      tell application "Terminal"
        repeat with w in windows
          repeat with t in tabs of w
            if tty of t is (item 1 of argv) then
              set selected of t to true
              set index of w to 1
              activate
              return "ok"
            end if
          end repeat
        end repeat
      end tell
      return "missing"
    end run'''
    r = subprocess.run(["osascript", "-e", script, tty], capture_output=True, text=True, timeout=5)
    return r.stdout.strip() == "ok"


INPUT_BUSY = re.compile(r"esc to interrupt|Working \(|Thinking|✻|· esc", re.I)


def _unsent(tty, text):
    """True if `text` still sits in the agent's input box: it starts on an input line (› > ❯) among the last
    lines of the screen, and the agent isn't working (a working agent took it, or queued it itself). An Enter
    in an empty box does nothing, so a wrong guess only costs a harmless extra Enter."""
    snippet = re.sub(r"\s+", " ", text).strip()[:20]
    rows = [r for r in providers.screen_text(tty, lines=40, max_age=0).splitlines() if r.strip()]
    tail = rows[-6:]
    if not snippet or any(INPUT_BUSY.search(r) for r in tail):
        return False
    at = max((i for i, r in enumerate(tail) if re.match(r"^[\s│┃]*[›>❯]\s", r) and snippet in re.sub(r"\s+", " ", r)),
             default=-1)
    # a reply below it (Codex "•", Claude "⏺") means it was taken and already answered
    return at >= 0 and not any(re.match(r"^\s*[•⏺]", r) for r in tail[at + 1:])


def _menu_open(tab):
    """A menu drawn on screen (update prompt, folder trust...): typed text would pick an option instead."""
    if tab.get("agent") == "shell" or not tab.get("tty"):
        return False
    return bool(providers.screen_menu(providers.screen_text(tab["tty"], lines=60, max_age=0)))


def _submit_check(tty, text, enter):
    """After typing into an agent, make sure the message was submitted: press Enter again (up to twice) while it
    still sits in the input box. Returns "ok" or an explanation for the app."""
    for _ in range(2):
        time.sleep(1.0)
        if not _unsent(tty, text):
            return "ok"
        enter()
    time.sleep(1.0)
    if _unsent(tty, text):
        return "typed into the tab, but the agent didn't take it: it's still in its input box (press Enter there)"
    return "ok"


def _picker_command(tab, text):
    """A slash command that opens a picker in an agent that reads Terminal's typed newline as a second Enter
    (Codex: `/permissions` would open its picker and confirm the highlighted option at once)."""
    m = re.match(r"^/([\w:.\-]+)$", text.strip())
    if not m or tab.get("agent") != "codex":
        return False
    return any(c["name"] == m.group(1) and c.get("kind") == "menu" for c in commands.BUILTIN.get("codex", []))


def _type_keys_then_enter(tty, text):
    """Type text with real key presses, then a separate Enter (System Events): no newline glued to the text.
    Needs an unlocked Mac and Accessibility permission. Gives focus back to the app you were in."""
    script = '''on run argv
      tell application "System Events" to set prevApp to name of first application process whose frontmost is true
      tell application "Terminal"
        repeat with w in windows
          try
            repeat with t in tabs of w
              if tty of t is (item 1 of argv) then
                set selected of t to true
                set index of w to 1
                activate
              end if
            end repeat
          end try
        end repeat
      end tell
      delay 0.25
      -- one character at a time: a fast burst counts as a paste in Codex, and its command menu then misreads it
      repeat with c in characters of (item 2 of argv)
        tell application "System Events" to keystroke (contents of c)
        delay 0.04
      end repeat
      delay 0.5
      tell application "System Events" to key code 36
      delay 0.1
      if prevApp is not "Terminal" then tell application prevApp to activate
      return "ok"
    end run'''
    try:
        r = subprocess.run(["osascript", "-e", script, tty, text], capture_output=True, text=True, timeout=15)
    except subprocess.TimeoutExpired:
        return "the Mac didn't respond"
    return "ok" if r.stdout.strip() == "ok" else (r.stderr.strip()[:200] or "couldn't press the keys")


def repl_lines(tab, text):
    """Lines to type one by one into an interactive prompt (python, psql...), or None for one-line input.
    Python's prompt ends a block at a blank line: blank lines inside are dropped and one is added where a block
    ends (before the next top-level line, and after an indented last line), so pasted code runs as in a file."""
    if not tab.get("repl") or "\n" not in text.strip():
        return None
    lines = [l.rstrip() for l in text.strip("\n").split("\n")]
    if tab["repl"] in ("Python", "IPython", "bpython", "ptpython", "Django shell"):
        out = []
        for l in (l for l in lines if l.strip()):
            # a top-level line after a block needs a blank line first (else/elif/except/finally continue it)
            if out and out[-1][:1] in (" ", "\t") and l[:1] not in (" ", "\t") and \
                    not re.match(r"(else|elif|except|finally|case)\b", l):
                out.append("")
            out.append(l)
        lines = out + ([""] if out and out[-1][:1] in (" ", "\t") else [])
    return lines[:200]


@terminal_action(lambda *a, **k: NOT_AVAILABLE)
def send_text(tty, text):
    """Type text into the session's Terminal tab, then Enter (like typing it there)."""
    if not TTY_RE.match(tty):
        return "bad tty"
    tab = next((x for x in sessions() if x["tty"] == tty), None)
    if not tab:
        return "that tab isn't listed in the dashboard"
    # agent TUIs (Claude Code, Codex, ...) need a separate Enter; a shell or plain program runs on the first
    enter_twice = "0" if tab.get("agent") == "shell" else "1"
    text = re.sub(r"[\x00-\x08\x0b-\x1f\x7f]", "", text)
    # A slash command runs on the first Enter, and many open a menu (/model, /resume, /config): a second
    # Enter would confirm whatever the menu highlights. Slash commands are short, so one Enter is enough.
    if text.lstrip().startswith("/"):
        enter_twice = "0"
    lines = repl_lines(tab, text)
    if lines is not None:  # interactive prompt: each line with its own Enter, like typing it there
        for line in lines:
            if not _type_in_tab(tty, line):
                return "couldn't type into the tab"
            time.sleep(0.15)
        return "ok"
    text = re.sub(r"\s*\n\s*", " ", text).strip()  # Enter would submit early
    if not text:
        return "empty message"
    if len(text) > 4000:
        return "message too long (4000 characters max)"
    if _menu_open(tab):
        return "a menu is open in that tab: answer it first (its options are shown in the chat)"
    if _picker_command(tab, text):
        if mac_locked():
            return f"{text.strip()} opens a picker in Codex, which needs the Mac unlocked (otherwise its first option would be picked by itself)"
        return _type_keys_then_enter(tty, text.strip())
    # agents read a fast burst of text as a paste, and an Enter right behind a long one becomes part of it
    gap = f"{min(0.5 + len(text) / 300, 1.5):.2f}"
    script = '''on run argv
      tell application "Terminal"
        repeat with w in windows
          try
            repeat with t in tabs of w
              if tty of t is (item 1 of argv) then
                do script (item 2 of argv) in t
                -- Claude Code: the newline that do script appends can land as a pasted line break;
                -- a separate empty do script is a real Enter, which submits. A shell already ran it.
                if (item 3 of argv) is "1" then
                  delay (item 4 of argv) as number
                  do script "" in t
                end if
                return "ok"
              end if
            end repeat
          end try
        end repeat
      end tell
      return "tab not found"
    end run'''
    try:
        r = subprocess.run(["osascript", "-e", script, tty, text, enter_twice, gap], capture_output=True, text=True, timeout=10)
    except subprocess.TimeoutExpired:
        return f"{UNSURE}: the Mac didn't respond"  # it may have typed it already: never retried by itself
    res = r.stdout.strip() or r.stderr.strip()[:200]
    if res == "ok" and enter_twice == "1":
        res = _submit_check(tty, text, lambda: _type_in_tab(tty, ""))
    return res


# ---------- message queue ----------
# Messages written while a session is busy wait here (in dashboard-state.json, so they survive the
# phone closing or the server restarting) and are typed in one at a time once the session is idle.
# Works for any agent: it only needs a working/idle state. "Send now" skips the wait (for Claude Code
# that steers the current turn, since Claude Code reads typed text at its next step).
QUEUE_MAX = 20
QUEUE_READY = ("done", "needs_you", "waiting_others")  # not "approval": typed text can't reach an open menu
# Agents that take messages while they work and hold them themselves (Claude Code reads them at its next step;
# Codex queues them): for these a message sent while working goes in right away, like typing it in the tab.
NATIVE_QUEUE = {"claude-code", "codex"}
NATIVE_GAP = 1.5      # seconds between two messages typed into a working agent
QUEUE_SETTLE = 3.0    # seconds a session must stay idle before the next message goes in
QUEUE_RETRY = 30.0    # still idle this long after a send (it didn't start)? allow the next one
QUEUE_ORPHAN = 600.0  # session gone this long: drop its queue
# A send that may or may not have typed the message (a timeout or an error midway). Such a message goes back to
# the front of its queue "held": it is never typed again by itself, only by Send now (or removed with ✕).
UNSURE = "not sure it was sent"


def _queue_take(st, sid, qid, head_only=False):
    """Inside _state_lock: take message `qid` off sid's queue and record it as being sent (state "queue_sending",
    put back held if the server stops mid-send). Returns the item, or None if it's gone: then someone else (Send
    now, the queue worker, a cancel) already took it, and it must not be typed again."""
    allq = st.setdefault("queue", {})
    q = allq.get(sid) or []
    item = next((x for x in q if x["id"] == qid), None)
    if not item or (head_only and q[0] is not item):
        return None
    q.remove(item)
    if not q:
        allq.pop(sid, None)
    st.setdefault("queue_sending", {})[qid] = {"sid": sid, "item": item, "at": time.time()}
    return item


def _queue_claim(sid, qid):
    """Take the head of sid's queue to type it (the queue worker). None if it's no longer the head."""
    with _state_lock:
        st = load_state()
        item = _queue_take(st, sid, qid, head_only=True)
        if item:
            save_state(st)
    if item:
        invalidate_sessions()
    return item


def _queue_finish(sid, item, res):
    """After typing a claimed message: forget it if it was sent, else put it back at the front of the queue
    (held when it may already be in the tab)."""
    with _state_lock:
        st = load_state()
        sending = st.get("queue_sending") or {}
        sending.pop(item["id"], None)
        if not sending:
            st.pop("queue_sending", None)
        if res != "ok":
            back = {**item, "held": True, "error": res[:200]} if res.startswith(UNSURE) else \
                {k: v for k, v in item.items() if k not in ("held", "error")}
            st.setdefault("queue", {}).setdefault(sid, []).insert(0, back)
        save_state(st)
    invalidate_sessions()


def _queue_send(sid, tty, item):
    """Type a claimed message into its tab. Returns send_text's answer; an error midway counts as unsure."""
    try:
        res = send_text(tty, item["text"]) if tty else "that session is no longer running"
    except Exception as e:
        res = f"{UNSURE}: {type(e).__name__}"
    _queue_finish(sid, item, res)
    return res


def queue_restore_sending():
    """At startup: messages that were being typed when the server stopped go back to their queue, held (they
    may or may not have reached the tab, so only you decide whether to send them again)."""
    with _state_lock:
        st = load_state()
        sending = st.pop("queue_sending", None) or {}
        if not sending:
            return 0
        for rec in sorted(sending.values(), key=lambda r: r.get("at", 0), reverse=True):
            item = {**rec["item"], "held": True, "error": f"{UNSURE}: Hailback stopped while typing it"}
            st.setdefault("queue", {}).setdefault(rec["sid"], []).insert(0, item)
        save_state(st)
    _log(f"queue: {len(sending)} message(s) were being typed when Hailback stopped; held for you to check")
    return len(sending)


def queue_action(sid, action, text="", qid=""):
    """add | edit | cancel | clear | now. Returns {"ok", "error"?, "queue"}."""
    if not SID_RE.match(sid or ""):
        return {"ok": False, "error": "bad session id"}
    text = (text or "").strip()
    send_item = None
    with _state_lock:
        st = load_state()
        allq = st.setdefault("queue", {})
        q = allq.setdefault(sid, [])
        if action == "add":
            if not text:
                return {"ok": False, "error": "empty message"}
            if len(text) > 4000:
                return {"ok": False, "error": "message too long (4000 characters max)"}
            if len(q) >= QUEUE_MAX:
                return {"ok": False, "error": f"the queue is full ({QUEUE_MAX} messages)"}
            q.append({"id": secrets.token_hex(6), "text": text, "at": time.time()})
        elif action == "edit":
            item = next((x for x in q if x["id"] == qid), None)
            if not item:
                return {"ok": False, "error": "that message was already sent"}
            if not text:
                return {"ok": False, "error": "empty message"}
            item["text"] = text[:4000]
        elif action == "cancel":
            if not any(x["id"] == qid for x in q):
                return {"ok": False, "error": "that message was already sent"}
            q[:] = [x for x in q if x["id"] != qid]
        elif action == "clear":
            q.clear()
        elif action == "now":
            send_item = _queue_take(st, sid, qid)
            if not send_item:
                return {"ok": False, "error": "that message was already sent"}
        else:
            return {"ok": False, "error": "unknown action"}
        if not q:
            allq.pop(sid, None)
        save_state(st)
    invalidate_sessions()
    if send_item:
        cur = _session_of(sid)
        res = _queue_send(sid, cur["tty"] if cur else "", send_item)
        if res != "ok":
            return {"ok": False, "error": res}
        _log(f"queue: sent now for {sid[:8]}")
    return {"ok": True, "queue": (load_state().get("queue") or {}).get(sid, [])}


def _activity_mark(x):
    """Changes when the session picks a message up, even if it finishes before we ever see it working."""
    return (x.get("last_prompt_ts"), x.get("last_prompt"), x.get("last_cmd"), x.get("last_activity"))


def _menu_on_screen(x):
    """An open menu (permission prompt, question, selector) on the tab's screen right now? Then typing must wait:
    an Enter would pick whatever the menu highlights."""
    try:
        return bool(providers.screen_menu(providers.screen_text(x["tty"], lines=60, max_age=0)))
    except Exception:
        return True  # can't tell: be safe


def queue_worker():
    idle_since, sent_at, gone_since = {}, {}, {}  # sent_at: sid -> (time, activity mark at send)
    native_at = {}  # sid -> when a message was last typed into the working agent
    while True:
        time.sleep(1)
        try:
            qs = load_state().get("queue") or {}
            if not qs:
                idle_since.clear(); sent_at.clear(); gone_since.clear()
                continue
            by = {x["session_id"]: x for x in sessions()}
        except Exception as e:
            print(f"queue worker error: {e!r:.200}", flush=True)
            continue
        now = time.time()
        for sid, q in list(qs.items()):
            try:  # one chat's trouble mustn't stop (or speed up) the others
                queue_tick(sid, q, by.get(sid), now, idle_since, sent_at, gone_since, native_at)
            except Exception as e:
                sent_at[sid] = (now, None)  # back off before trying this chat again
                print(f"queue worker error ({sid[:8]}): {e!r:.200}", flush=True)


def queue_tick(sid, q, x, now, idle_since, sent_at, gone_since, native_at):
    """One look at one chat's queue: type its first message in if the chat is ready for it."""
    if not x:
        gone_since.setdefault(sid, now)
        if now - gone_since[sid] > QUEUE_ORPHAN:
            queue_action(sid, "clear")
            _log(f"queue: dropped {len(q)} for ended session {sid[:8]}")
        return
    gone_since.pop(sid, None)
    if q and q[0].get("held"):
        return  # it may already be in the tab: waits for you (Send now or ✕), never retyped by itself
    if q and x.get("agent") in NATIVE_QUEUE and x["state"] == "working" and TTY_RE.match(x.get("tty") or ""):
        # the agent queues it itself: deliver now (one at a time), unless a menu just opened
        if now - native_at.get(sid, 0) < NATIVE_GAP or _menu_on_screen(x):
            return
        fresh = next((y for y in sessions(max_age=0) if y["session_id"] == sid), None)
        if not fresh or fresh["state"] != "working":
            return  # it just changed (finished, or asked something): the normal rules apply next tick
        item = _queue_claim(sid, q[0]["id"])
        if not item:
            return  # sent (Send now) or cancelled meanwhile
        native_at[sid] = now
        res = _queue_send(sid, x["tty"], item)
        _log(f"queue: typed 1 into working {x.get('agent')} {sid[:8]} ({len(q) - 1} left)" if res == "ok"
             else f"queue: typing into working {sid[:8]} failed: {res}")
        return
    if x["state"] not in QUEUE_READY or not q:
        idle_since.pop(sid, None)
        sent_at.pop(sid, None)  # it picked up the last one: the next idle spell may send again
        return
    idle_since.setdefault(sid, now)
    if now - idle_since[sid] < QUEUE_SETTLE:
        return
    if sid in sent_at:
        t, mark = sent_at[sid]
        if mark is not None and _activity_mark(x) != mark:  # picked up and already idle again: settle, then the next
            sent_at.pop(sid)
            idle_since[sid] = now
            return
        if now - t < QUEUE_RETRY:
            return  # just sent one; wait until it starts working (or the retry window passes)
    item = _queue_claim(sid, q[0]["id"])
    if not item:
        return
    res = _queue_send(sid, x["tty"], item)
    sent_at[sid] = (now, _activity_mark(x))  # sent: wait for it to start; failed: back off, then retry
    _log(f"queue: delivered 1 to {sid[:8]} ({len(q) - 1} left)" if res == "ok" else f"queue: send to {sid[:8]} failed: {res}")


# ---------- screen + keys (drive any menu in a tab) ----------
KEY_CODES = {"up": 126, "down": 125, "left": 123, "right": 124, "enter": 36, "esc": 53, "tab": 48,
             "space": 49, "backspace": 51}


@terminal_action(lambda *a, **k: False)
def mac_locked():
    try:
        out = subprocess.run(["ioreg", "-n", "Root", "-d1"], capture_output=True, text=True, timeout=3).stdout
    except Exception:
        return False
    return '"CGSSessionScreenIsLocked"=Yes' in out


@terminal_action(lambda *a, **k: {'ok': False, 'error': NOT_AVAILABLE})
def press_keys(sid, key):
    """A real key press in the session's tab (System Events): arrows, Enter, Esc, Tab, Shift+Tab, Space,
    Backspace, or one digit/letter. Focuses the tab, presses, then gives focus back to the app you were in.
    Needs Accessibility permission and an unlocked Mac (macOS drops synthetic keys on the lock screen)."""
    s = _session_of(sid)
    if not s or not TTY_RE.match(s.get("tty") or ""):
        return {"ok": False, "error": "that session is no longer running"}
    if key == "shift-tab":
        press = 'key code 48 using shift down'
    elif key in KEY_CODES:
        press = f"key code {KEY_CODES[key]}"
    elif re.match(r"^[A-Za-z0-9]$", key or ""):
        press = f'keystroke "{key}"'
    else:
        return {"ok": False, "error": "unknown key"}
    if mac_locked():
        return {"ok": False, "locked": True,
                "error": "The Mac is locked, so keys can't be pressed. Unlock it, or use the app's own panels (model, permissions)."}
    script = f'''on run argv
      tell application "System Events" to set prevApp to name of first application process whose frontmost is true
      tell application "Terminal"
        repeat with w in windows
          try
            repeat with t in tabs of w
              if tty of t is (item 1 of argv) then
                set selected of t to true
                set index of w to 1
                activate
              end if
            end repeat
          end try
        end repeat
      end tell
      -- only once Terminal really is in front (not from another full-screen app): the key goes to whatever is
      set nowApp to ""
      repeat 24 times
        delay 0.05
        tell application "System Events" to set nowApp to name of first application process whose frontmost is true
        if nowApp is "Terminal" then exit repeat
      end repeat
      if nowApp is "Terminal" then  -- and this tab, not another Terminal window
        tell application "Terminal" to if tty of selected tab of front window is not (item 1 of argv) then set nowApp to ""
      end if
      if nowApp is not "Terminal" then
        tell application prevApp to activate
        return "not in front"
      end if
      delay 0.15
      tell application "System Events" to {press}
      delay 0.1
      if prevApp is not "Terminal" then tell application prevApp to activate
      return "ok"
    end run'''
    try:
        r = subprocess.run(["osascript", "-e", script, s["tty"]], capture_output=True, text=True, timeout=10)
    except subprocess.TimeoutExpired:
        return {"ok": False, "error": "the Mac didn't respond"}
    if r.stdout.strip() == "not in front":
        return {"ok": False, "error": "Terminal didn't come to the front, so no key was pressed. Answer it in its tab"}
    if r.stdout.strip() != "ok":
        err = r.stderr.strip()
        if "assistive" in err or "-1719" in err or "not allowed" in err:
            return {"ok": False, "error": "macOS needs Accessibility permission for the dashboard to press keys"}
        return {"ok": False, "error": f"couldn't press the key ({err[:80]})"}
    return {"ok": True}


@terminal_action(lambda *a, **k: {'ok': False, 'error': NOT_AVAILABLE})
def screen_choose(sid, index, still=None):
    """Pick option `index` of the menu on the tab's screen: arrow to it, then Enter (System Events).
    When the option is already the selected one, a plain Enter (do script) does it, which works locked too.
    `still(text)`: is this screen the one the answer is for? Asked when picking, and again right before Enter."""
    s = _session_of(sid)
    if not s or not TTY_RE.match(s.get("tty") or ""):
        return {"ok": False, "error": "that session is no longer running"}
    sid = s["session_id"]  # a stand-in id from startup: use the real one from here on
    text = providers.screen_text(s["tty"], lines=60, max_age=0)
    if still and not still(text):
        return {"ok": False, "error": "changed"}
    menu = providers.screen_menu(text)
    if not menu:
        return {"ok": False, "error": "the menu isn't on screen any more"}
    if not (0 <= index < len(menu["options"])):
        return {"ok": False, "error": "no such option"}
    delta = index - menu["selected"]
    if delta == 0:
        r = subprocess.run(["osascript", "-e", '''on run argv
          tell application "Terminal"
            repeat with w in windows
              try
                repeat with t in tabs of w
                  if tty of t is (item 1 of argv) then
                    do script "" in t
                    return "ok"
                  end if
                end repeat
              end try
            end repeat
          end tell
          return "tab not found"
        end run''', s["tty"]], capture_output=True, text=True, timeout=8)
        ok = r.stdout.strip() == "ok"
        return {"ok": ok, "error": None if ok else (r.stdout.strip() or r.stderr.strip()[:120])}
    if mac_locked():
        return {"ok": False, "locked": True, "error": "The Mac is locked, so the menu can't be moved. Unlock it and try again."}
    for _ in range(abs(delta)):
        r = press_keys(sid, "down" if delta > 0 else "up")
        if not r["ok"]:
            return r
    check = None
    for _ in range(8):  # Terminal redraws a moment after the key: wait for the highlight to arrive
        time.sleep(0.15)
        text = providers.screen_text(s["tty"], lines=60, max_age=0)
        check = providers.screen_menu(text)
        if check and check["selected"] == index:
            break
    if not check or check["selected"] != index:  # never confirm something other than what was tapped
        return {"ok": False, "error": "the menu didn't move as expected, so nothing was confirmed. Try again or use Screen + keys"}
    if still and not still(text):
        return {"ok": False, "error": "changed"}
    return press_keys(sid, "enter")


@terminal_action(lambda *a, **k: False)
def _type_in_tab(tty, text):
    """do script: types text plus Enter. Works while the Mac is locked (no System Events)."""
    r = subprocess.run(["osascript", "-e", '''on run argv
      tell application "Terminal"
        repeat with w in windows
          try
            repeat with t in tabs of w
              if tty of t is (item 1 of argv) then
                do script (item 2 of argv) in t
                return "ok"
              end if
            end repeat
          end try
        end repeat
      end tell
      return "tab not found"
    end run''', tty, text], capture_output=True, text=True, timeout=8)
    return r.stdout.strip() == "ok"


def answer_questions(sid, answers):
    """Answer a question with several parts (or several answers) from the app.
    Claude Code draws it as a wizard that only arrow keys can drive, which is fragile and impossible while the
    Mac is locked. So: close the question (Esc when the Mac is unlocked; else its "Chat about this" option,
    which plain typing can pick), then send the answers as a normal message through the queue, so they
    arrive as soon as Claude is ready. answers: [{"question", "picks": [labels], "other": text}]"""
    s = _session_of(sid)
    if not s or not TTY_RE.match(s.get("tty") or ""):
        return {"ok": False, "error": "that session is no longer running"}
    sid = s["session_id"]  # a stand-in id from startup: use the real one from here on
    if s["state"] != "approval":
        return {"ok": False, "error": "that question isn't open any more"}
    parts = []
    for i, a in enumerate(answers or [], 1):
        picks = [str(p).strip() for p in (a.get("picks") or []) if str(p).strip()]
        other = str(a.get("other") or "").strip()
        ans = ", ".join(picks + ([other] if other else [])) or "no preference"
        q = re.sub(r"\s+", " ", str(a.get("question") or f"Question {i}")).strip()
        parts.append(f"{i}) {q} {ans}.")
    if not parts:
        return {"ok": False, "error": "no answers"}
    msg = ("My answers to your questions: " if len(parts) > 1 else "My answer to your question: ") + " ".join(parts)
    msg = msg[:3900]
    screen = providers.screen_text(s["tty"], lines=60, max_age=0)
    how = ""
    if not mac_locked():
        r = press_keys(sid, "esc")
        how = "esc" if r.get("ok") else ""
    if not how:
        m = re.search(r"^[\s❯]*(\d+)\.\s+Chat about this", screen, re.M)
        if not m:
            return {"ok": False, "error": "couldn't find a way to close the question in the tab. Use Screen + keys"}
        if not _type_in_tab(s["tty"], m.group(1)):
            return {"ok": False, "error": "couldn't reach the tab"}
        how = "chat"
    for _ in range(20):  # the question must really be gone before anything else is typed
        time.sleep(0.25)
        invalidate_sessions()
        cur = _session_of(sid)
        if not cur or cur["state"] != "approval":
            break
    else:
        return {"ok": False, "error": "the question is still open in the tab, so the answers weren't sent"}
    res = queue_action(sid, "add", msg)
    _log(f"answered questions for {sid[:8]} via {how}")
    return {"ok": res.get("ok", False), "error": res.get("error"), "via": how}


@terminal_action(lambda *a, **k: NOT_AVAILABLE)
def press_key(sid, key):
    """Answer an open menu (permission prompt / question) by its option number."""
    if not re.match(r"^[1-9]$", key or ""):
        return "bad option"
    s = _session_of(sid)
    if not s:
        return "that session is no longer running"
    if s.get("agent") == "claude-code" and s["state"] != "approval":
        return "that session isn't showing a menu any more"
    if not TTY_RE.match(s["tty"] or ""):
        return "tab not found"
    script = '''on run argv
      tell application "Terminal"
        repeat with w in windows
          try
            repeat with t in tabs of w
              if tty of t is (item 1 of argv) then
                do script (item 2 of argv) in t
                return "ok"
              end if
            end repeat
          end try
        end repeat
      end tell
      return "tab not found"
    end run'''
    r = subprocess.run(["osascript", "-e", script, s["tty"], key], capture_output=True, text=True, timeout=10)
    return r.stdout.strip() or r.stderr.strip()[:200]


# ---------- phone pushes (ntfy), same rules as escalate.sh ----------
AWAY_UNKNOWN = 10 ** 6  # no idle time on this system (a headless server): treat it as away, so alerts reach the phone


def _idle_seconds():
    """Seconds since the last keyboard or mouse input on this computer."""
    try:
        if sys.platform == "darwin":
            out = subprocess.run(["ioreg", "-c", "IOHIDSystem"], capture_output=True, text=True, timeout=5).stdout
            m = re.search(r"HIDIdleTime\"?\s*=\s*(\d+)", out)
            return int(m.group(1)) // 1_000_000_000 if m else 0
        if os.name == "nt":
            import ctypes

            class LASTINPUTINFO(ctypes.Structure):
                _fields_ = [("cbSize", ctypes.c_uint), ("dwTime", ctypes.c_uint)]
            li = LASTINPUTINFO(ctypes.sizeof(LASTINPUTINFO), 0)
            if ctypes.windll.user32.GetLastInputInfo(ctypes.byref(li)):
                return max(0, (ctypes.windll.kernel32.GetTickCount() - li.dwTime) & 0xFFFFFFFF) // 1000
            return AWAY_UNKNOWN
        r = subprocess.run(["xprintidle"], capture_output=True, text=True, timeout=5)  # Linux desktop (X11)
        return int(r.stdout.strip()) // 1000 if r.returncode == 0 and r.stdout.strip().isdigit() else AWAY_UNKNOWN
    except (OSError, subprocess.SubprocessError, ValueError):
        return AWAY_UNKNOWN


def _local_hour():
    return time.localtime().tm_hour


# Phone pushes stay quiet outside these local hours (P0 always goes through). Config: "push_hours": [8, 23].
PUSH_HOURS = tuple(CONFIG.get("push_hours", (8, 23)))


def _push_hours_ok(hour, st=None):
    """Inside the hours phone pushes may go out. Settings → Notifications overrides the config."""
    ph = (st or {}).get("push_hours", PUSH_HOURS)
    if ph == "always":
        return True
    start, end = ph
    return start <= hour < end if start <= end else (hour >= start or hour < end)


# What pushes you (Settings → Notifications → Notify me when…). "finished" is off unless you turn it on.
NOTIFY_DEFAULTS = {"approval": True, "needs_you": True, "finished": False}


def notify_prefs(st):
    return {**NOTIFY_DEFAULTS, **{k: bool(v) for k, v in (st.get("notify") or {}).items() if k in NOTIFY_DEFAULTS}}


def away_after(st, p0=False):
    """Seconds without keyboard or mouse before you count as away (a locked screen counts at once)."""
    sec = int(st.get("away_after", 300))
    return min(sec, 60) if p0 else sec


# How long a chat must wait, while you're away, before it reaches your phone (Settings → Notify me when).
# A plain question can wait; a blocked tool, a "needs your Mac" step or a P1 can't for long; a P0 hardly at all.
PHONE_WAIT = {"p0": 60, "urgent": 300, "question": 900}
PHONE_WAIT_CHOICES = (60, 300, 900, 1800, 3600, 0)  # 0 = never
PHONE_CAP = 3  # phone pushes an hour at most (P0 not counted); the rest wait for the next hour


def phone_wait(st):
    w = st.get("phone_wait") or {}
    return {k: int(w[k]) if w.get(k) in PHONE_WAIT_CHOICES else v for k, v in PHONE_WAIT.items()}


def wait_kind(x):
    """p0 | urgent | question, or None (never the phone): how much a waiting chat may interrupt you."""
    if x.get("priority") == "P0":
        return "p0"
    if x.get("pending_escalation") and x.get("priority") in ("P2", "P3"):
        return None  # the agent said it can wait for you
    mf = x.get("needs_mac") or {}
    if x["state"] == "approval" or (mf and not mf.get("auto")) or x.get("priority") == "P1":
        return "urgent"
    return "question"  # its last reply asked something


def _log(line):
    stamp = time.strftime("%Y-%m-%d %H:%M %Z")
    with open(f"{HOME}/.claude/escalations.log", "a") as f:
        f.write(f"{stamp} | dashboard | {line}\n")


try:
    import webpush
    VAPID_KEY, VAPID_PUB = webpush.load_vapid(f"{HOME}/.claude/dashboard-vapid.pem")
except Exception:  # macOS /usr/bin/python3 has no `cryptography`: app push disabled, ntfy still works
    webpush, VAPID_KEY, VAPID_PUB = None, None, ""


def channels(st):
    if not st.get("push", True):
        return set()
    ch = st.get("channel", "auto")
    if ch == "auto":
        return {"app"} if (webpush and push_subscriptions(st)) else {"ntfy"}
    return {"ntfy", "app"} if ch == "both" else {ch}


def _device_of(sub):
    """phone | desktop for a push subscription (older entries: guess from the browser's user agent)."""
    if sub.get("device") in ("phone", "desktop"):
        return sub["device"]
    return "phone" if re.search(r"iPhone|iPad|Android|Mobile", sub.get("ua", "")) else "desktop"


def has_device(st, kind):
    return any(_device_of(x) == kind for x in push_subscriptions(st))


MAC_APP_SEEN = [0.0]  # when the native Mac app last polled; it shows its own notifications


def mac_app_running():
    return time.time() - MAC_APP_SEEN[0] < 15


def push_subscriptions(st):
    """Subscriptions to push to: while the Mac app runs, not this Mac's browsers (the app notifies itself, so a
    Safari or Chrome subscription would only duplicate it)."""
    subs = active_subscriptions(st)
    return [x for x in subs if _device_of(x) != "desktop"] if mac_app_running() else subs


def active_subscriptions(st):
    now = time.time()
    devices = st.get("paired_devices", {})
    return [sub for sub in st.get("webpush", []) if sub.get("local")
            or devices.get(sub.get("pairing"), {}).get("expires", 0) > now]


def ntfy_topic():
    """ntfy topic for phone pushes: config "ntfy_topic", else the escalation scripts' topic file, if any."""
    t = str(CONFIG.get("ntfy_topic") or "").strip()
    if not t and os.path.exists(f"{ESC_DIR}/ntfy-topic"):
        t = open(f"{ESC_DIR}/ntfy-topic").read().strip()
    return t if re.match(r"^[A-Za-z0-9_-]{1,64}$", t) else ""


APP_OPEN = {}  # device kind (phone | desktop) -> when the app last polled while on screen


def app_open(device):
    """The app is on screen on that kind of device right now (it polls every 2 s only while visible)."""
    return time.time() - APP_OPEN.get(device, 0) < 12


def deliver(title, body, sid, urgent=False, only=None, device=None, endpoint=None):
    """Send one notification on the configured channels. Returns {channel: result}.
    device: only app subscriptions of that kind (phone | desktop), falling back to all if none.
    endpoint: only that one subscription (the device that pressed "Send a test")."""
    if device and not endpoint and app_open(device):
        return {"skipped": f"the app is open on the {device}; it plays its own sound"}  # like WhatsApp
    st = load_state()
    chans = only or channels(st)
    base = st.get("public_url", "")
    url = f"{base}/#s={sid}" if sid else (base or "/")
    res = {}
    topic = ntfy_topic()
    if "ntfy" in chans and not topic:
        res["ntfy"] = "no ntfy topic set"
    elif "ntfy" in chans:
        import urllib.request
        req = urllib.request.Request(
            f"{CONFIG.get('ntfy_server', 'https://ntfy.sh').rstrip('/')}/{topic}", data=body.encode(), method="POST",
            headers={"Title": title, "Priority": "urgent" if urgent else "high", "Tags": "bell",
                     **({"Click": url} if base else {})})
        try:
            res["ntfy"] = urllib.request.urlopen(req, timeout=10).status
        except Exception as e:
            res["ntfy"] = str(e)[:60]
    if "app" in chans and webpush:
        subject = st.get("public_url") or "https://localhost"
        badge = sum(1 for x in sessions() if attention(x))
        gone, subs = [], push_subscriptions(st)
        if endpoint:  # "Send a test" from one device: that one, even a browser while the Mac app runs
            subs = [x for x in active_subscriptions(st) if x["endpoint"] == endpoint]
        elif device:
            subs = [x for x in subs if _device_of(x) == device] or subs
        for sub in subs:
            code = webpush.send(sub, {"title": title, "body": body, "tag": sid or "claude", "url": f"/#s={sid}" if sid else "/",
                                      "badge": badge},
                                VAPID_KEY, VAPID_PUB, subject, urgency="high")
            res.setdefault("app", []).append(f"{_device_of(sub)}:{code}")
            if code in (404, 410):
                gone.append(sub["endpoint"])
        if gone:
            with _state_lock:
                st2 = load_state()
                st2["webpush"] = [x for x in st2["webpush"] if x["endpoint"] not in gone]
                save_state(st2)
    return res


def _host_info():
    """The computer's own name and kind, so the app can say "Can't reach Sam's MacBook Air" instead of "the Mac"."""
    import platform, socket
    kind = {"Darwin": "Mac", "Linux": "Linux computer", "Windows": "PC"}.get(platform.system(), "computer")
    name = ""
    if kind == "Mac":
        try:
            name = subprocess.run(["scutil", "--get", "ComputerName"], capture_output=True, text=True, timeout=5).stdout.strip()
        except Exception:
            pass
    return {"name": name or socket.gethostname().split(".")[0], "kind": kind}


HOST_INFO = _host_info()


# ---------- in-app notification inbox ----------
EVENTS_FILE = f"{HOME}/.claude/dashboard-events.json"
_ev_lock = __import__("threading").Lock()


def load_events():
    try:
        return json.loads(read_shared(EVENTS_FILE))
    except Exception:
        return []


def add_event(x, kind):
    """kind: approval | needs_you | finished | ended. Keeps the newest 200."""
    pt = x.get("pending_tool") or {}
    q = (pt.get("questions") or [{}])[0].get("question") if pt.get("questions") else ""
    text = (q or (pt.get("about", pt.get("brief")) if kind == "approval" else "") or x.get("last_reply") or "")[:200]
    ev = {"id": secrets.token_hex(6), "ts": time.time(), "sid": x["session_id"], "kind": kind,
          "title": x.get("tab_title") or x.get("name") or "", "project": os.path.basename(x.get("cwd", "").rstrip("/")) or "home",
          "text": text, "priority": x.get("priority", ""), "read": False}
    with _ev_lock:
        evs = [ev] + load_events()
        write_private_json(EVENTS_FILE, evs[:200])


def push_watcher():
    pushed, first = {}, True  # sid -> {"desktop", "phone"}: where we've already told you about this wait
    mac_seen = {}  # sid -> since of the "needs your Mac" flag we last acted on
    wait_start = {}  # sid -> when this wait began
    phone_sent = []  # times of non-P0 phone pushes, for the hourly cap
    prev = {}  # sid -> (state, session snapshot) for the inbox
    while True:
        try:
            cur = sessions()
            now_by = {x["session_id"]: x for x in cur}
            finished_now = []
            if prev:
                for sid, x in now_by.items():
                    old = prev.get(sid, (None, None))[0]
                    if old == x["state"]:
                        continue
                    if x["state"] in ("approval", "needs_you"):
                        add_event(x, x["state"])
                    elif x["state"] == "done" and old in ("working", "approval"):
                        add_event(x, "finished")
                        finished_now.append(x)
                for sid, (old, snap) in prev.items():
                    if sid not in now_by:
                        add_event(snap, "ended")
            prev = {sid: (x["state"], x) for sid, x in now_by.items()}
            # unread baseline: a chat counts as read up to the moment the dashboard first sees it
            fresh = [sid for sid, x in now_by.items() if not x.get("seen")]
            if fresh:
                with _state_lock:
                    st0 = load_state()
                    for sid in fresh:
                        st0["sessions"].setdefault(sid, {}).setdefault("seen", time.time())
                    save_state(st0)
            st = load_state()
            prefs = notify_prefs(st)
            if finished_now and prefs["finished"]:
                notify_finished(st, finished_now)
            needing = {x["session_id"]: x for x in cur if x["state"] in ("approval", "needs_you")
                       and (prefs[x["state"]] or x.get("needs_mac"))}
            pushed = {sid: v for sid, v in pushed.items() if sid in needing}  # moved on: the next wait pushes again
            wait_start = {sid: t for sid, t in wait_start.items() if sid in needing}
            for sid, x in needing.items():  # a new "needs your Mac" flag is a new wait, even on a chat already waiting
                wait_start.setdefault(sid, time.time())
                since = (x.get("needs_mac") or {}).get("since")
                if since and mac_seen.get(sid) != since:
                    if sid in mac_seen or not first:
                        pushed[sid] = set()
                        wait_start[sid] = time.time()
                    mac_seen[sid] = since
            if first:
                for sid in needing:  # don't push for what was already waiting when the server started
                    pushed[sid] = {"desktop", "phone"}
                first = False
            chans = channels(st)
            todo = [x for sid, x in needing.items() if pushed.get(sid) != {"desktop", "phone"}]
            if todo and chans:
                idle, hour, locked = _idle_seconds(), _local_hour(), mac_locked()
                waits, now, due = phone_wait(st), time.time(), []
                for x in todo:
                    sid, p0 = x["session_id"], x["priority"] == "P0"
                    done = pushed.setdefault(sid, set())
                    if x.get("muted"):
                        done |= {"desktop", "phone"}
                        continue
                    mf = x.get("needs_mac")
                    proj = os.path.basename(x["cwd"].rstrip("/")) or "home"
                    # At the computer (unlocked, recent keyboard or mouse): only the computer is told, never the phone.
                    if not locked and idle < away_after(st, p0):
                        if "desktop" in done:
                            continue
                        if mf:
                            done.add("desktop")
                            _log(f"push needs-mac desktop {mac_reminder(st, chans, x, proj, mf)} | {proj}")
                        elif "app" in chans and has_device(st, "desktop"):  # a browser on this computer (not the Mac app)
                            what = "approval" if x["state"] == "approval" else "your answer"
                            res = deliver(f"{x.get('agent_label') or 'Claude'} needs {what}", f"{proj} · tap to open the session",
                                          sid, urgent=p0, only={"app"}, device="desktop")
                            done.add("desktop")
                            _log(f"push desktop {res} | {x['state']} | {proj}")
                        continue
                    # Away: the phone, once the chat has waited long enough while you've been gone.
                    if "phone" in done:
                        continue
                    kind = wait_kind(x)
                    if kind is None or not waits[kind] or (mf and mf.get("remind")):
                        done.add("phone")  # never for this one; a "remind me at the Mac" waits for you there
                        continue
                    if min(now - wait_start.get(sid, now), idle) < waits[kind]:
                        continue  # not yet; checked again every few seconds, and dropped if you come back
                    if not p0 and not _push_hours_ok(hour, st):
                        continue  # quiet hours; retried until they end
                    due.append(x)
                phone_sent = [t for t in phone_sent if now - t < 3600]
                if len(phone_sent) >= PHONE_CAP:
                    due = [x for x in due if x["priority"] == "P0"]  # hourly cap reached: the rest wait
                if due:
                    res = phone_push(due)
                    for x in due:
                        pushed.setdefault(x["session_id"], set()).update({"phone", "desktop"})
                    if any(x["priority"] != "P0" for x in due):
                        phone_sent.append(now)
                    projs = ", ".join(os.path.basename(x["cwd"].rstrip("/")) or "home" for x in due)
                    _log(f"push phone {res} | {len(due)} waiting (idle {idle}s{', locked' if locked else ''}) | {projs}")
        except Exception as e:
            _log(f"push watcher error: {e!s:.120}")
        time.sleep(5)


def phone_push(due):
    """One push for everything due now: a single chat says what it needs; several become "3 chats need you"."""
    p0 = any(x["priority"] == "P0" for x in due)
    if len(due) == 1:
        x = due[0]
        proj, mf = os.path.basename(x["cwd"].rstrip("/")) or "home", x.get("needs_mac")
        if mf:
            return deliver(f"Needs your {HOST_INFO['kind']}" + (f" ({x['priority']})" if x["priority"] else ""),
                           f"{proj} · {mf['reason'] or 'a step only you can do at the ' + HOST_INFO['kind']} · you can skip it from the app",
                           x["session_id"], urgent=p0, device="phone")
        what = "approval" if x["state"] == "approval" else "your answer"
        title = f"{x.get('agent_label') or 'Claude'} needs {what}" + (f" ({x['priority']})" if x["priority"] else "")
        return deliver(title, f"{proj} · tap to open the session", x["session_id"], urgent=p0, device="phone")
    projs = [os.path.basename(x["cwd"].rstrip("/")) or "home" for x in due]
    body = " · ".join(projs[:4]) + (f" +{len(projs) - 4}" if len(projs) > 4 else "") + " · tap to open"
    return deliver(f"{len(due)} chats need you" + (" (P0)" if p0 else ""), body, None, urgent=p0, device="phone")


def notify_finished(st, done_list):
    """A chat finished its work (opt-in): the Mac's browser while you're here, else your phone."""
    chans = channels(st)
    if not chans:
        return
    at_mac = not mac_locked() and _idle_seconds() < away_after(st)
    if not at_mac and not _push_hours_ok(_local_hour(), st):
        return
    for x in done_list:
        if x.get("muted"):
            continue
        if at_mac and ("app" not in chans or not has_device(st, "desktop")):
            continue
        proj = os.path.basename(x["cwd"].rstrip("/")) or "home"
        who = x.get("agent_label") or "Claude"
        res = deliver(f"{who} finished", f"{x.get('tab_title') or proj} · tap to read", x["session_id"],
                      only={"app"} if at_mac else None, device="desktop" if at_mac else "phone")
        _log(f"push finished {'desktop' if at_mac else 'phone'} {res} | {proj}")


def mac_reminder(st, chans, x, proj, mf):
    """You're at the Mac and a chat needs something done here: browser notification, else a macOS one."""
    title, body = f"Needs you at the {HOST_INFO['kind']} · {proj}", mf["reason"] or "A step only you can do here."
    if mac_app_running():
        return {"skipped": "the Mac app shows its own alert"}  # one alert per event, not two
    if "app" in chans and has_device(st, "desktop"):
        return deliver(title, body, x["session_id"], only={"app"}, device="desktop")
    if sys.platform != "darwin":
        return {"skipped": "no browser notifications set up on this computer"}
    script = 'on run argv\n display notification (item 2 of argv) with title (item 1 of argv) sound name "Glass"\nend run'
    r = subprocess.run(["osascript", "-e", script, title, body], capture_output=True, text=True, timeout=10)
    return {"macos": r.returncode}


# ---------- session info (the "contact info" page) ----------
_info_cache = {}
def session_info(sid):
    s = _session_of(sid)
    if not s:
        return None
    sid = s["session_id"]  # a stand-in id from startup: use the real one from here on
    paths = glob.glob(f"{PROJ_DIR}/*/{sid}.jsonl") if s.get("agent") == "claude-code" else []
    info = {"agent": s.get("agent_label", "Claude Code"), "agent_id": s.get("agent", "claude-code"), "level": s.get("level", 2),
            "title": s.get("tab_title") or s.get("name"), "cwd": s["cwd"], "state": s["state"], "pid": s["pid"],
            "started": s.get("started"), "version": s.get("version"), "model": "", "context_tokens": 0, "context_window": None,
            "your_messages": 0, "claude_messages": 0, "tool_steps": 0, "compactions": 0, "transcript_bytes": 0,
            "git_branch": "", "last_activity": s.get("last_activity")}
    if paths:
        path = max(paths, key=os.path.getmtime)
        info["transcript_bytes"] = os.path.getsize(path)
        st_ = os.stat(path)
        ck = (path, st_.st_mtime, st_.st_size)
        if _info_cache.get("k") == ck:
            info.update(_info_cache["v"])
            paths = []  # transcript part is cached; skip the rescan
    if paths:
        last_usage = None
        with open(path, encoding="utf-8", errors="ignore") as f:
            for line in f:
                if '"type":"user"' in line:
                    if '"tool_result"' in line:
                        continue
                    if '"isCompactSummary":true' in line or '"content":"This session is being continued from a previous conversation' in line:
                        info["compactions"] += 1
                    elif ('"isMeta":true' not in line and "<command-" not in line and "<local-command" not in line
                          and "<task-notification" not in line):
                        info["your_messages"] += 1
                elif '"type":"assistant"' in line:
                    try:
                        e = json.loads(line)
                    except Exception:
                        continue
                    m = e.get("message") or {}
                    for b in m.get("content") or []:
                        if isinstance(b, dict):
                            if b.get("type") == "tool_use":
                                info["tool_steps"] += 1
                            elif b.get("type") == "text" and b.get("text", "").strip():
                                info["claude_messages"] += 1
                    if m.get("usage"):
                        last_usage, info["model"] = m["usage"], m.get("model") or info["model"]
                    info["git_branch"] = e.get("gitBranch") or info["git_branch"]
        if last_usage:
            u = last_usage
            info["context_tokens"] = (u.get("input_tokens") or 0) + (u.get("cache_creation_input_tokens") or 0) + (u.get("cache_read_input_tokens") or 0)
            if info["context_tokens"] > 200_000 or "[1m]" in info["model"]:
                info["context_window"] = 1_000_000
    if paths:
        _info_cache.update(k=ck, v={k: info[k] for k in ("model", "context_tokens", "context_window", "your_messages",
                                                         "claude_messages", "tool_steps", "compactions", "git_branch")})
    if s.get("agent") != "claude-code":
        info.update({k: v for k, v in providers.info(s).items() if v is not None})
    # memory / CPU of the agent plus its helper processes (MCP servers etc.)
    try:
        out = subprocess.run(["ps", "-A", "-o", "pid=,ppid=,rss=,%cpu="], capture_output=True, text=True, timeout=5).stdout
    except (OSError, subprocess.SubprocessError):  # Windows has no ps: memory/CPU are left out
        out = ""
    rows = [l.split() for l in out.splitlines() if len(l.split()) == 4]
    kids = {}
    for pid, ppid, rss, cpu in rows:
        kids.setdefault(int(ppid), []).append((int(pid), int(rss), float(cpu)))
    stack, rss_total, cpu_total, nproc = [s["pid"]], 0, 0.0, 0
    me = {int(r[0]): (int(r[2]), float(r[3])) for r in rows}
    seen = set()
    while stack:
        p = stack.pop()
        if p in seen:
            continue
        seen.add(p)
        if p in me:
            rss_total += me[p][0]; cpu_total += me[p][1]; nproc += 1
        stack += [k[0] for k in kids.get(p, [])]
    info.update(memory_mb=round(rss_total / 1024), cpu=round(cpu_total, 1), processes=nproc)
    return info


# ---------- start a new session ----------
def trusted_folders():
    """Folders Claude Code already trusts (no trust prompt), most recently used first."""
    try:
        projects = json.load(open(f"{HOME}/.claude.json")).get("projects", {})
    except Exception:
        return []
    trusted_roots = [p for p, v in projects.items() if v.get("hasTrustDialogAccepted")]
    is_trusted = lambda p: any(p == r or p.startswith(r.rstrip("/") + "/") for r in trusted_roots)  # trust carries down
    out = []
    for path, v in projects.items():
        if not is_trusted(path) or not os.path.isdir(path):
            continue
        if path.startswith(("/private/", "/tmp", "/var/")):
            continue
        tdir = f"{PROJ_DIR}/{re.sub(r'[^A-Za-z0-9]', '-', path)}"
        last = 0
        if os.path.isdir(tdir):
            with os.scandir(tdir) as it:
                last = max((e.stat().st_mtime for e in it if e.name.endswith(".jsonl")), default=0)
        out.append({"path": path.replace(HOME, "~", 1), "name": os.path.basename(path) or "home", "last": last})
    return sorted(out, key=lambda x: -x["last"])


BROWSE_SKIP = {"node_modules", "__pycache__", "venv", ".venv", "Library", "AppData", "site-packages", "dist", "build", "target"}


def _folder_entry(path):
    return {"name": os.path.basename(path.rstrip("/\\")) or path, "path": _tilde(path)}


def _tilde(path):
    return "~" + path[len(HOME):] if path == HOME or path.startswith(HOME + os.sep) else path


def browse_folders(path="", q=""):
    """Real folders for New chat → Choose a folder: the subfolders of `path` (home by default), filtered by `q`,
    plus matches a few levels down when searching. A typed path (~/x, /x, C:\\x) opens that folder.
    Hidden folders only when the search starts with ".". Lists names only; never reads files."""
    q = (q or "").strip()
    if q and (q.startswith(("~", "/", "\\")) or re.match(r"^[A-Za-z]:[\\/]", q)):
        typed = os.path.expanduser(q)
        if os.path.isdir(typed):
            path, q = typed, ""
        else:  # a partial path: list its parent, filtered by the last part
            path, q = os.path.dirname(typed) or typed, os.path.basename(typed)
    base = os.path.realpath(os.path.expanduser(path or "~"))
    if not os.path.isdir(base):
        base = HOME
    show_hidden = q.startswith(".")
    ql = q.lower()

    def subdirs(d):
        try:
            with os.scandir(d) as it:
                return sorted((e.path for e in it if e.is_dir(follow_symlinks=True)
                               and (show_hidden or not e.name.startswith("."))), key=lambda p: os.path.basename(p).lower())
        except OSError:
            return []
    here = subdirs(base)
    dirs = [_folder_entry(p) for p in here if not ql or ql in os.path.basename(p).lower()][:400]
    deeper = []
    if ql:  # a few levels down, bounded, skipping dependency and system folders
        todo, scanned = [(p, 1) for p in here], 0
        while todo and scanned < 4000 and len(deeper) < 60:
            d, depth = todo.pop(0)
            scanned += 1
            for p in subdirs(d):
                n = os.path.basename(p)
                if n in BROWSE_SKIP:
                    continue
                if ql in n.lower():
                    deeper.append(_folder_entry(p))
                if depth < 3:
                    todo.append((p, depth + 1))
    parent = os.path.dirname(base)
    roots = []
    if os.name == "nt":  # drives
        import string
        roots = [f"{c}:\\" for c in string.ascii_uppercase if os.path.isdir(f"{c}:\\")]
    return {"path": _tilde(base), "abs": base, "parent": _tilde(parent) if parent and parent != base else "",
            "dirs": dirs, "deeper": deeper, "roots": roots}


def pick_folder_native():
    """The computer's own folder dialog (only for the app open on this computer): macOS choose folder, Windows
    FolderBrowserDialog, Linux zenity/kdialog. Returns {"path"} or {"cancelled": True} or {"error"}."""
    try:
        if sys.platform == "darwin":
            script = ('tell application "System Events" to activate\n'
                      'set f to choose folder with prompt "Start a new chat in…" default location (path to home folder)\n'
                      'return POSIX path of f')
            r = subprocess.run(["osascript", "-e", script], capture_output=True, text=True, timeout=600)
            if r.returncode != 0:
                return {"cancelled": True} if "-128" in r.stderr else {"error": r.stderr.strip()[:160] or "the dialog didn't open"}
            out = r.stdout.strip()
        elif os.name == "nt":
            ps = ("Add-Type -AssemblyName System.Windows.Forms; $d = New-Object System.Windows.Forms.FolderBrowserDialog; "
                  "$d.Description = 'Start a new chat in...'; $d.ShowNewFolderButton = $true; "
                  "if ($d.ShowDialog() -eq 'OK') { [Console]::OutputEncoding = [Text.Encoding]::UTF8; $d.SelectedPath }")
            r = subprocess.run(["powershell", "-NoProfile", "-STA", "-Command", ps], capture_output=True, timeout=600)
            out = r.stdout.decode("utf-8", "replace").strip()
            if not out:
                return {"cancelled": True}
        else:
            import shutil
            tool = shutil.which("zenity") or shutil.which("kdialog")
            if not tool:
                return {"error": "no folder dialog here (install zenity)"}
            args = [tool, "--file-selection", "--directory", "--title=Start a new chat in…"] if "zenity" in tool else \
                [tool, "--getexistingdirectory", HOME]
            r = subprocess.run(args, capture_output=True, text=True, timeout=600)
            out = r.stdout.strip()
            if r.returncode != 0 or not out:
                return {"cancelled": True}
    except subprocess.TimeoutExpired:
        return {"cancelled": True}
    except OSError as e:
        return {"error": str(e)[:160]}
    path = os.path.realpath(out)
    return {"path": _tilde(path), "name": os.path.basename(path.rstrip("/\\")) or path} if os.path.isdir(path) else {"error": "not a folder"}


def agents():
    """Agents offered by New chat: the ones installed on this computer (config "agents" sets launch commands or
    adds your own), recently used first, at most 5 with the terminal last."""
    try:
        recent = [x.get("agent") for x in sorted(sessions(), key=lambda x: -(x.get("last_activity") or 0)) if x.get("agent")]
    except Exception:
        recent = []
    return providers.new_chat_agents(CONFIG.get("agents"), [a for a in recent if a != "shell"])


@terminal_action(lambda *a, **k: ('', NOT_AVAILABLE))
def system_new_tab(command):
    """Open a tab the way the terminal itself does (Terminal: Shell > New Tab, i.e. Cmd-T), so its own
    settings decide the profile and the starting folder ("New tabs open with"). With no window open,
    Terminal opens a new window instead. The app you were using is brought back to the front afterwards.
    Needs Accessibility permission for System Events (the same as Stop). Returns the new tab's tty."""
    script = '''on run argv
      tell application "System Events" to set prevApp to name of first application process whose frontmost is true
      tell application "Terminal"
        set hadWin to (count of windows) > 0
        activate
      end tell
      if hadWin then
        tell application "Terminal" to set beforeTty to tty of selected tab of front window
        delay 0.2
        tell application "System Events" to tell process "Terminal" to keystroke "t" using command down
        delay 0.7
        tell application "Terminal"
          set t to selected tab of front window
          -- the keystroke can be dropped (locked screen, focus stolen): never type into the tab that was there
          if (tty of t) is beforeTty then error "no new tab appeared"
        end tell
      else
        tell application "Terminal" to set t to do script ""
        delay 0.5
      end if
      tell application "Terminal"
        try
          set title displays custom title of t to false -- Cmd-T copies the front tab's custom title; start clean
        end try
        if (item 1 of argv) is not "" then do script (item 1 of argv) in t
        set theTty to tty of t
      end tell
      if prevApp is not "Terminal" then
        try
          tell application prevApp to activate
        end try
      end if
      return theTty
    end run'''
    r = subprocess.run(["osascript", "-e", script, command], capture_output=True, text=True, timeout=20)
    return r.stdout.strip(), r.stderr.strip()[:160]


@terminal_action(lambda *a, **k: windows_new_session(*a, **k) if os.name == "nt" else {'ok': False, 'error': NOT_AVAILABLE})
def new_session(path, prompt, agent_id="claude-code"):
    agent = next((a for a in providers.new_chat_agents(CONFIG.get("agents"), limit=0) if a["id"] == agent_id), None)  # any offered or configured agent
    if not agent:
        return {"ok": False, "error": "unknown agent"}
    command = agent.get("command") or ""
    if path:  # a chosen folder (any real folder; Claude Code asks to trust a new one, shown in the chat as buttons)
        abspath = os.path.realpath(os.path.expanduser(path))
        if not os.path.isdir(abspath):
            return {"ok": False, "error": "folder not found"}
        import shlex
        command = f"cd {shlex.quote(abspath)}" + (f" && {command}" if command else "")
    # Like Terminal's own ⌘T: a new tab in the front window (Settings → New chats open in: Tab / Window).
    # A window only when asked, or when keys can't reach Terminal (locked Mac, no Accessibility permission).
    want = new_chat_in()
    tty, why = "", ""
    if want == "tab":
        if mac_locked():
            why = "the Mac is locked, so a tab can't be opened"
        else:
            tty, err = system_new_tab(command)
            if not TTY_RE.match(tty):
                tty, why = "", "Terminal didn't open a tab" + (" (allow Accessibility for the server's Python)" if "assistive" in err or "not allowed" in err else "")
                _log(f"new tab failed ({err[:80]}); opening a window instead")
    opened = "tab" if tty else "window"
    if not tty:
        r = subprocess.run(["osascript", "-e", 'on run argv\n tell application "Terminal" to return tty of (do script (item 1 of argv))\nend run',
                            command], capture_output=True, text=True, timeout=15)
        tty = r.stdout.strip()
    if not TTY_RE.match(tty):
        return {"ok": False, "error": "Terminal didn't open a new tab or window"}
    res = _after_open(tty, prompt, agent_id, agent.get("command") or "")
    return {**res, "opened_in": opened, **({"why": why} if why and want == "tab" else {})}


# ---------- Windows console backend (winconsole.py; see docs/TERMINAL.md) ----------
_win_titles = {"t": 0, "v": {}}


def _win(cmd, tty, *args, stdin=None, timeout=15):
    """Run the winconsole helper against the console of tab `tty` ("win:<pid>"). Returns (ok, stdout, error)."""
    if not TTY_RE.match(tty or ""):
        return False, "", "tab not found"
    helper = os.path.join(os.path.dirname(os.path.abspath(__file__)), "winconsole.py")
    try:
        r = subprocess.run([sys.executable, helper, cmd, tty[4:], *map(str, args)], input=stdin, capture_output=True,
                           timeout=timeout, creationflags=0x8)  # DETACHED_PROCESS: the helper has no console of its own
    except (OSError, subprocess.SubprocessError) as e:
        return False, "", str(e)[:200]
    return r.returncode == 0, r.stdout.decode("utf-8", "replace"), r.stderr.decode("utf-8", "replace").strip()[:200]


def _win_keys(tty, *keys):
    ok, _, err = _win("keys", tty, *keys)
    return ok, err


def _win_type(tty, text):
    ok, _, err = _win("type", tty, "-", stdin=text.encode("utf-8"))
    return ok, err


@windows_action("terminal_tabs")
def _win_terminal_tabs():
    if time.time() - _win_titles["t"] < 3:
        return _win_titles["v"]
    claude = list(pid_ttys().values())
    try:  # every other console tab (Codex, Gemini, shells...): only those the helper can attach to are kept
        others = [t for t in providers.windows_consoles() if t not in claude]
    except Exception as e:  # noqa: BLE001
        print(f"windows consoles error: {e!r:.200}", flush=True)
        others = []
    ttys = claude + others
    v = {t: "" for t in claude}
    if ttys:
        ok, out, _ = _win("title", ttys[0], *[t[4:] for t in ttys[1:]])
        for line in out.splitlines():
            pid, _, title = line.partition("\t")
            if pid.isdigit():
                v[f"win:{pid}"] = title
    _win_titles.update(t=time.time(), v=v)
    return v


@windows_action("focus_tab")
def _win_focus_tab(tty):
    return False  # Windows Terminal has no way to select a tab from outside; "Open tab" is Mac-only in the app


@windows_action("send_text")
def _win_send_text(tty, text):
    if not TTY_RE.match(tty or ""):
        return "bad tty"
    tab = next((x for x in sessions() if x["tty"] == tty), None)
    if not tab:
        return "that tab isn't listed in the dashboard"
    enter_twice = tab.get("agent") != "shell"
    text = re.sub(r"[\x00-\x08\x0b-\x1f\x7f]", "", text)
    if text.lstrip().startswith("/"):
        enter_twice = False  # a second Enter would confirm a slash command's menu
    lines = repl_lines(tab, text)
    if lines is not None:  # interactive prompt: each line with its own Enter
        for line in lines:
            ok, err = _win_type(tty, line) if line else (True, None)
            ok = ok and _win_keys(tty, "enter")[0]
            if not ok:
                return err or "couldn't type into the tab"
            time.sleep(0.15)
        return "ok"
    text = re.sub(r"\s*\n\s*", " ", text).strip()
    if not text:
        return "empty message"
    if len(text) > 4000:
        return "message too long (4,000 characters max)"
    if _menu_open(tab):
        return "a menu is open in that tab: answer it first (its options are shown in the chat)"
    ok, err = _win_type(tty, text)
    if not ok:
        return err or "couldn't type into the tab"
    time.sleep(min(0.3 + len(text) / 300, 1.5))  # an Enter right behind a long burst can count as part of it
    ok, err = _win_keys(tty, "enter")
    if ok and enter_twice:
        time.sleep(0.5)
        ok, err = _win_keys(tty, "enter")
    if ok and tab.get("agent") != "shell":
        return _submit_check(tty, text, lambda: _win_keys(tty, "enter"))
    return "ok" if ok else (err or "couldn't press Enter")


@windows_action("_type_in_tab")
def _win_type_in_tab(tty, text):
    ok, _ = _win_type(tty, text)
    return ok and _win_keys(tty, "enter")[0]


@windows_action("press_key")
def _win_press_key(sid, key):
    if not re.match(r"^[1-9]$", key or ""):
        return "bad option"
    s = _session_of(sid)
    if not s:
        return "that session is no longer running"
    if s.get("agent") == "claude-code" and s["state"] != "approval":
        return "that session isn't showing a menu any more"
    ok, err = _win_keys(s["tty"], key)
    return "ok" if ok else (err or "couldn't press the key")


@windows_action("press_keys")
def _win_press_keys(sid, key):
    s = _session_of(sid)
    if not s:
        return {"ok": False, "error": "that session is no longer running"}
    if key in ("up", "down", "left", "right", "enter", "esc", "tab", "shift-tab", "space", "backspace") or re.match(r"^[0-9]$", key or ""):
        ok, err = _win_keys(s["tty"], key)
    elif re.match(r"^[A-Za-z]$", key or ""):
        ok, err = _win_type(s["tty"], key)
    else:
        return {"ok": False, "error": "unknown key"}
    return {"ok": ok, "error": None if ok else err}


@windows_action("screen_choose")
def _win_screen_choose(sid, index, still=None):
    s = _session_of(sid)
    if not s:
        return {"ok": False, "error": "that session is no longer running"}
    text = providers.screen_text(s["tty"], lines=60, max_age=0)
    if still and not still(text):
        return {"ok": False, "error": "changed"}
    menu = providers.screen_menu(text)
    if not menu:
        return {"ok": False, "error": "the menu isn't on screen any more"}
    if not (0 <= index < len(menu["options"])):
        return {"ok": False, "error": "no such option"}
    cur = menu.get("selected", 0) if menu.get("selected", -1) >= 0 else 0
    steps = index - cur
    keys = (["down"] * steps if steps > 0 else ["up"] * -steps) + ["enter"]
    ok, err = _win_keys(s["tty"], *keys)
    return {"ok": ok, "error": None if ok else err}


@windows_action("mac_locked")
def _win_locked():
    return False  # console input doesn't need an unlocked screen


@windows_action("stop")
def _win_stop(sid):
    s = _session_of(sid)
    if not s or not TTY_RE.match(s.get("tty") or ""):
        return {"ok": False, "error": "that tab is no longer listed"}
    sid = s["session_id"]  # a stand-in id from startup: use the real one from here on
    if s.get("agent") == "claude-code":
        ok, err = _win_keys(s["tty"], "esc")  # like pressing Esc: stops the current step
        return {"ok": ok, "error": None if ok else err}
    return _win_interrupt(sid)


@windows_action("interrupt")
def _win_interrupt(sid):
    s = _session_of(sid)
    if not s or not TTY_RE.match(s.get("tty") or ""):
        return {"ok": False, "error": "that tab is no longer listed"}
    ok, _, err = _win("ctrlc", s["tty"])
    return {"ok": ok, "error": None if ok else err}


@windows_action("end_session")
def _win_end_session(sid):
    s = _session_of(sid)
    if not s:
        return {"ok": False, "error": "That session is no longer running."}
    pid = int(s["tty"][4:]) if TTY_RE.match(s.get("tty") or "") else s.get("pid")
    r = subprocess.run(["taskkill", "/PID", str(pid), "/T", "/F"], capture_output=True, text=True, timeout=15)
    if r.returncode != 0 and alive(pid):
        return {"ok": False, "error": "couldn't end it: " + (r.stderr or r.stdout).strip()[:120]}
    return {"ok": True, "closed": False, "detail": "Ended. Windows Terminal closes the tab if its profile is set to close when the program exits."}


# ---------- tmux backend (tmuxctl.py): any session whose terminal is a tmux pane, on macOS or Linux ----------
# Real key presses through tmux: works while the screen is locked and needs no Accessibility permission.
def _tab_of(tty):
    return next((x for x in sessions() if x["tty"] == tty), None)



@tmux_action("terminal_tabs")
def _tmux_terminal_tabs():
    return {}  # (tmux titles are merged in by terminal_action for every backend)


@tmux_action("focus_tab")
def _tmux_focus_tab(tty):
    return tmuxctl.select(tty)


@tmux_action("send_text")
def _tmux_send_text(tty, text):
    tab = _tab_of(tty)
    if not tab:
        return "that tab isn't listed in the dashboard"
    text = re.sub(r"[\x00-\x08\x0b-\x1f\x7f]", "", text)
    lines = repl_lines(tab, text)
    if lines is not None:  # python, psql…: line by line
        for line in lines:
            if (line and not tmuxctl.type_text(tty, line)) or not tmuxctl.keys(tty, "enter"):
                return "couldn't type into the tab"
            time.sleep(0.15)
        return "ok"
    slash = text.lstrip().startswith("/")
    text = re.sub(r"\s*\n\s*", " ", text).strip()
    if not text:
        return "empty message"
    if len(text) > 4000:
        return "message too long (4000 characters max)"
    if _menu_open(tab):
        return "a menu is open in that tab: answer it first (its options are shown in the chat)"
    if _picker_command(tab, text):  # Codex reads a fast burst as a paste: type its picker commands key by key
        for ch in text:
            tmuxctl.type_text(tty, ch)
            time.sleep(0.04)
        time.sleep(0.5)
        return "ok" if tmuxctl.keys(tty, "enter") else "couldn't press Enter"
    if not tmuxctl.type_text(tty, text):
        return "couldn't type into the tab"
    time.sleep(min(0.3 + len(text) / 300, 1.5))  # an Enter right behind a long burst can count as part of it
    if not tmuxctl.keys(tty, "enter"):
        return "couldn't press Enter"
    if tab.get("agent") != "shell" and not slash:
        return _submit_check(tty, text, lambda: tmuxctl.keys(tty, "enter"))
    return "ok"


@tmux_action("_type_in_tab")
def _tmux_type_in_tab(tty, text):
    return (not text or tmuxctl.type_text(tty, text)) and tmuxctl.keys(tty, "enter")


@tmux_action("press_key")
def _tmux_press_key(sid, key):
    if not re.match(r"^[1-9]$", key or ""):
        return "bad option"
    s = _session_of(sid)
    if not s:
        return "that session is no longer running"
    if s.get("agent") == "claude-code" and s["state"] != "approval":
        return "that session isn't showing a menu any more"
    return "ok" if tmuxctl.keys(s["tty"], key) else "couldn't press the key"


@tmux_action("press_keys")
def _tmux_press_keys(sid, key):
    s = _session_of(sid)
    if not s:
        return {"ok": False, "error": "that session is no longer running"}
    if key not in tmuxctl.KEYS and not re.match(r"^[A-Za-z0-9]$", key or ""):
        return {"ok": False, "error": "unknown key"}
    ok = tmuxctl.keys(s["tty"], key)
    return {"ok": ok, "error": None if ok else "couldn't press the key"}


@tmux_action("screen_choose")
def _tmux_screen_choose(sid, index, still=None):
    s = _session_of(sid)
    if not s:
        return {"ok": False, "error": "that session is no longer running"}
    text = providers.screen_text(s["tty"], lines=60, max_age=0)
    if still and not still(text):
        return {"ok": False, "error": "changed"}
    menu = providers.screen_menu(text)
    if not menu:
        return {"ok": False, "error": "the menu isn't on screen any more"}
    if not (0 <= index < len(menu["options"])):
        return {"ok": False, "error": "no such option"}
    delta = index - max(menu.get("selected", 0), 0)
    if delta and not tmuxctl.keys(s["tty"], *(["down"] * delta if delta > 0 else ["up"] * -delta)):
        return {"ok": False, "error": "couldn't press the keys"}
    check = menu if not delta else None
    for _ in range(10):  # never confirm something other than what was tapped
        if check and check.get("selected") == index:
            break
        time.sleep(0.12)
        text = providers.screen_text(s["tty"], lines=60, max_age=0)
        check = providers.screen_menu(text)
    if not check or check.get("selected") != index:
        return {"ok": False, "error": "the menu didn't move as expected, so nothing was confirmed"}
    if still and not still(text):
        return {"ok": False, "error": "changed"}
    ok = tmuxctl.keys(s["tty"], "enter")
    return {"ok": ok, "error": None if ok else "couldn't press Enter"}


@tmux_action("stop")
def _tmux_stop(sid):
    s = _session_of(sid)
    if not s:
        return {"ok": False, "error": "that tab is no longer listed"}
    ok = tmuxctl.keys(s["tty"], "esc" if s.get("agent") == "claude-code" else "ctrl-c")  # Esc stops Claude Code's step
    return {"ok": ok, "error": None if ok else "couldn't press the key"}


@tmux_action("interrupt")
def _tmux_interrupt(sid):
    s = _session_of(sid)
    if not s:
        return {"ok": False, "error": "that tab is no longer listed"}
    ok = tmuxctl.keys(s["tty"], "ctrl-c")
    return {"ok": ok, "error": None if ok else "couldn't press Ctrl-C"}


def _claudes_on(tty):
    """Claude processes on a tab or pane, plus a launcher wrapper above each (its parent, unless that's a shell)."""
    out = subprocess.run(["ps", "-o", "pid=,ppid=,comm=", "-t", tty.replace("/dev/", "")], capture_output=True, text=True).stdout
    procs = {int(r.split()[0]): (int(r.split()[1]), os.path.basename(r.split(None, 2)[2].strip())) for r in out.splitlines() if len(r.split()) >= 3}
    found = []
    for p_, (pp, comm) in procs.items():
        if comm == "claude":
            found.append(p_)
            if pp in procs and procs[pp][1] not in SHELLS and procs[pp][1] not in ("claude", "tmux"):
                found.append(pp)
    return list(dict.fromkeys(found))


def _stop(targets, rescan_tty=None):
    """SIGTERM the targets and wait until they're gone (False after 10 s). With rescan_tty, a Claude that comes back
    on that tab (a launch command with a fallback, `wrapper claude || claude`, starts it again when the wrapper
    stops) is stopped too: up to 3 rounds, watching 2 s after each."""
    targets = list(dict.fromkeys(targets))
    for _round in range(3):
        for t in targets:
            try:
                os.kill(t, signal.SIGTERM)
            except ProcessLookupError:
                pass
        for _ in range(50):
            if not any(alive(t) for t in targets):
                break
            time.sleep(0.2)
        else:
            return False
        if not rescan_tty:
            return True
        targets = []
        for _ in range(4):
            time.sleep(0.5)
            targets = [t for t in _claudes_on(rescan_tty) if alive(t)]
            if targets:
                break
        if not targets:
            return True
    return True


@tmux_action("end_session")
def _tmux_end_session(sid):
    s = _session_of(sid)
    if not s:
        return {"ok": False, "error": "That session is no longer running."}
    tty, who = s["tty"], s.get("repl") or s.get("agent_label") or "Claude"
    claude = s.get("agent") == "claude-code"
    targets = _claudes_on(tty) if claude else ([s["pid"]] if s.get("agent") != "shell" or s.get("repl") else [])
    if not _stop(targets, tty if claude else None):
        return {"ok": False, "error": f"{who} didn't stop within 10 seconds. The pane is unchanged."}
    for _ in range(30):
        rest = _foreground_non_shell(tty)
        if not rest:
            break
        time.sleep(0.2)
    if rest:
        return {"ok": True, "closed": False, "detail": f"{who} ended. The pane is still running {', '.join(sorted(set(rest)))}, so it was left open."}
    p = tmuxctl.pane(tty)
    with _term_lock:  # Hailback's own Terminal-view clients are not Terminal.app tabs: leave Terminal alone
        own = {e["viewer"].pid for e in TERM_VIEWERS.values() if e.get("viewer")}
    tabs = tmuxctl.client_ttys(tty, own) if p and p["session"].startswith("hb-") else []  # tabs New chat attached
    tmuxctl.kill(tty)
    if tabs and TERMINAL == "macos-terminal":
        time.sleep(0.5)  # let `tmux attach` exit, so the tab is finished and closes without asking
        close_terminal_tabs(tabs)
    return {"ok": True, "closed": True, "detail": "Session ended and its tmux pane closed."}


def close_terminal_tabs(ttys):
    """Close the Terminal.app tabs on these ttys (their program has exited): the window when it's the only
    tab, else that tab with Cmd-W (Terminal can't close a single tab by script). Other tabs are never touched."""
    script = '''on run argv
      tell application "Terminal"
        repeat with t in argv
          repeat with w in (every window)
            try
              set hit to (every tab of w whose tty is (t as text))
              if (count of hit) > 0 then
                if (count of tabs of w) is 1 then
                  close w
                else
                  set selected of (item 1 of hit) to true
                  set index of w to 1
                  delay 0.2
                  tell application "System Events" to tell process "Terminal" to keystroke "w" using command down
                end if
                exit repeat
              end if
            end try
          end repeat
        end repeat
      end tell
    end run'''
    try:
        subprocess.run(["osascript", "-e", script, *[t for t in ttys if TTY_RE.match(t)]], capture_output=True, text=True, timeout=15)
    except (OSError, subprocess.SubprocessError):
        pass


@tmux_action("new_session")
def _tmux_new_session(path, prompt, agent_id="claude-code", terminal_tab=True):
    """New chat in tmux: a detached session in the folder running the agent; on a Mac also a Terminal tab
    attached to it, so you see it there (not when terminal_tab is False: the Mac app shows the pane itself,
    so Terminal never comes to the front). Gives the exact live view and works while the screen is locked."""
    agent = next((a for a in providers.new_chat_agents(CONFIG.get("agents"), limit=0) if a["id"] == agent_id), None)
    if not agent:
        return {"ok": False, "error": "unknown agent"}
    folder = os.path.realpath(os.path.expanduser(path or "~"))
    if not os.path.isdir(folder):
        return {"ok": False, "error": "folder not found"}
    name = f"hb-{agent_id}-{int(time.time()) % 100000}-{secrets.token_hex(2)}"  # two New chats in one second differ
    tty = tmuxctl.new_session(name, folder, agent.get("command") or "")
    if not tty:
        return {"ok": False, "error": "tmux couldn't start the session"}
    shown = ""
    if TERMINAL == "macos-terminal" and terminal_tab:  # show it in a Terminal tab too (a window when the Mac is locked)
        attach = f"exec tmux attach -t {name}"  # exec: the tab finishes when the tmux session ends
        t2 = system_new_tab.__wrapped__(attach)[0] if not mac_locked() else ""
        if not TTY_RE.match(t2 or ""):
            subprocess.run(["osascript", "-e", 'on run argv\n tell application "Terminal" to do script (item 1 of argv)\nend run', attach],
                           capture_output=True, text=True, timeout=15)
        shown = " and shown in Terminal"
    res = _after_open(tty, prompt, agent_id, agent.get("command") or "")
    return {**res, "opened_in": "tmux", "detail": f"Started in tmux session {name}{shown}."}


# ---------- Terminal view: a tmux client streamed to the browser, typing through send-keys ----------
# Only for tmux sessions Hailback created (hb-*, one window, one pane). Each open view is a Viewer (a tmux client
# on its own pty) read and closed only by its own stream thread; other threads touch its registry entry, never
# the Viewer. The window is sized to the most recently active view and unpinned when the last one closes.
TERM_DIR = os.path.join(HOME, ".config", "hailback", "terminfo")
TERM_MAX = 8
TERM_VIEWERS = {}  # vid -> {"tty", "pane", "sid", "viewer", "cols", "rows", "active", "want"}
_term_lock = __import__("threading").Lock()       # the registry
_term_size_lock = __import__("threading").Lock()  # one window resize decision at a time, applied in order
_term_support = {"t": 0.0, "v": False}


def _term_supported():
    if time.time() - _term_support["t"] > 300:
        _term_support.update(t=time.time(), v=tmuxctl.viewer_supported())
    return _term_support["v"]


def _term_why(tty):
    """"" if the tmux pane on `tty` can have the Terminal view, else why not."""
    if not _term_supported():
        return "The Terminal view needs tmux 3.2 or newer."
    p = tmuxctl.pane(tty) if tty else None
    if not p:
        return "This chat isn't in a tmux pane."
    if not p["session"].startswith("hb-"):
        return "Only chats started in tmux from Hailback have the Terminal view."
    if tmuxctl.window_shape(tty) != (1, 1):
        return "This tmux session has more than one window or pane."
    return ""


def term_eligible(s):
    """"" if session `s` can have the Terminal view, else a short reason."""
    return _term_why(s.get("tty") or "") if s else "That session is no longer running."


def _term_size_clamp(cols, rows):
    try:
        return max(20, min(500, int(cols))), max(5, min(200, int(rows)))
    except (TypeError, ValueError):
        return None


def _term_pin(pane_id, pinned):
    """Record (or forget) a window Hailback left with a manual size, so a restart can unpin it."""
    if not pane_id:
        return
    with _state_lock:
        st = load_state()
        ids = st.get("term_pinned", [])
        if (pane_id in ids) == pinned:
            return
        st["term_pinned"] = ids + [pane_id] if pinned else [i for i in ids if i != pane_id]
        save_state(st)


def _term_owner(tty):
    """The open view of `tty` that was active most recently (it sets the window's size), or None."""
    vs = [e for e in TERM_VIEWERS.values() if e["tty"] == tty and e["viewer"]]
    return max(vs, key=lambda e: e["active"]) if vs else None


def _term_size(tty, pane_id=""):
    """Size the window to its most recently active view, or let tmux size it again when there is none."""
    with _term_size_lock:
        with _term_lock:
            o = _term_owner(tty)
            size, pane_id = ((o["cols"], o["rows"]), o["pane"]) if o else (None, pane_id)
        if size:
            _term_pin(pane_id, True)
            tmuxctl.resize(tty, *size)
        else:
            tmuxctl.unpin(tty)
            _term_pin(pane_id, False)


def _term_entry(sid, vid):
    with _term_lock:
        e = TERM_VIEWERS.get(str(vid or ""))
    if not e or not e["viewer"]:
        return None
    # opened while Claude Code was starting, typed into after it got its real id (or the other way round): same tab
    return e if e["sid"] == sid or (_session_of(sid) or {}).get("tty") == e["tty"] else None


def term_touch(vid):
    """`vid` is in use (input or a resize from it): it sets the window's size from now on."""
    with _term_lock:
        e = TERM_VIEWERS.get(vid)
        if not e:
            return
        owner = _term_owner(e["tty"]) is e
        e["active"] = time.time()
    if not owner:
        _term_size(e["tty"])


def term_close(vid):
    """Close a view: called once, by its stream thread, on every way out."""
    with _term_lock:
        e = TERM_VIEWERS.pop(vid, None)
    if not e:
        return
    if e["viewer"]:
        e["viewer"].close()
    _term_size(e["tty"], e["pane"])


def term_post(path, body):
    """POST /api/term/input {sid, vid, data: base64} and /api/term/resize {sid, vid, cols, rows}."""
    import base64, binascii
    vid = str(body.get("vid", ""))
    e = _term_entry(str(body.get("sid", "")), vid)
    if not e:
        return {"ok": False, "error": "This Terminal view is closed."}
    if path == "/api/term/resize":
        size = _term_size_clamp(body.get("cols"), body.get("rows"))
        if not size:
            return {"ok": False, "error": "bad size"}
        with _term_lock:  # a resize counts as activity: this view sets the window's size from now on
            e["cols"], e["rows"] = size
            e["want"] = size  # the stream thread resizes its viewer
            e["active"] = time.time()
        _term_size(e["tty"])
        return {"ok": True}
    try:
        data = base64.b64decode(str(body.get("data", "")), validate=True)
    except (binascii.Error, ValueError):
        return {"ok": False, "error": "bad data"}
    term_touch(vid)
    if data and not tmuxctl.send_bytes(e["tty"], data, pane_id=e["pane"]):  # the pane it opened on, not a reused tty
        return {"ok": False, "error": "tmux couldn't type that"}
    return {"ok": True}


def term_scroll_mode(m):
    """How the wheel scrolls a pane with modes `m` (tmuxctl.pane_modes): "mouse" (a full-screen program that
    tracks the mouse), "keys" (another full-screen program) or "local" (the normal screen: the page scrolls its
    own scrollback). Mouse tracking only counts on the alternate screen: a program that crashed can leave the
    flags on at a shell prompt (Claude Code always runs on the alternate screen)."""
    if not m or not m["alternate_on"]:
        return "local"
    return "mouse" if m["mouse_any_flag"] or m["mouse_button_flag"] or m["mouse_standard_flag"] else "keys"


def term_wheel(body):
    """POST /api/term/wheel {sid, vid, dir: up|down, lines, col, row}: the wheel (or a drag on a phone) over the
    Terminal view, passed on the way a real terminal would, decided by the pane's modes:
    - the program tracks the mouse on the alternate screen (Claude Code does): `lines` wheel events at the cell
      under the pointer;
    - else on the alternate screen (a pager, an editor): `lines` arrow key presses;
    - else nothing: the page scrolls its own scrollback ("local").
    `lines` 0 only reports the mode. Answers {ok, mode: mouse|keys|local}."""
    vid = str(body.get("vid", ""))
    e = _term_entry(str(body.get("sid", "")), vid)
    if not e:
        return {"ok": False, "error": "This Terminal view is closed."}
    up = {"up": True, "down": False}.get(body.get("dir"))
    try:
        lines, col, row = (int(body.get(k) or 0) for k in ("lines", "col", "row"))
    except (TypeError, ValueError, OverflowError):  # OverflowError: JSON Infinity
        return {"ok": False, "error": "bad wheel"}
    if up is None:
        return {"ok": False, "error": "bad wheel"}
    lines = max(0, min(20, lines))
    m = tmuxctl.pane_modes(e["tty"], e["pane"])
    if not m:
        return {"ok": False, "error": "tmux couldn't read the pane"}
    mode = term_scroll_mode(m)
    if mode == "mouse":
        col = max(1, min(col, m["pane_width"] or col or 1))
        row = max(1, min(row, m["pane_height"] or row or 1))
        if m["mouse_sgr_flag"]:
            ev = f"\x1b[<{64 if up else 65};{col};{row}M".encode()
        else:  # the legacy encoding: one byte per value, so at most 223
            ev = b"\x1b[M" + bytes([32 + (64 if up else 65), 32 + min(col, 223), 32 + min(row, 223)])
    elif mode == "keys":
        ev = (b"\x1bO" if m["keypad_cursor_flag"] else b"\x1b[") + (b"A" if up else b"B")
    else:
        return {"ok": True, "mode": "local"}
    if lines:
        term_touch(vid)  # like typing: this view is in use and sets the window's size (local scrolling doesn't)
        if not tmuxctl.send_bytes(e["tty"], ev * lines, pane_id=e["pane"]):
            return {"ok": False, "error": "tmux couldn't send that"}
    return {"ok": True, "mode": mode}


def term_unpin_all():
    """Let tmux size every window Hailback pinned again: the open views' windows and those recorded in state.
    On startup (a previous run stopped uncleanly) and when the server stops. Recorded ids are forgotten once
    unpinned or gone. Does nothing without tmux."""
    if not tmuxctl.tmux_bin():
        return
    with _term_lock:
        ttys = {e["tty"] for e in TERM_VIEWERS.values()}
    with _state_lock:
        ids = list(load_state().get("term_pinned", []))
    for tty in ttys:
        tmuxctl.unpin(tty)
    # tmux reuses pane ids after its server restarts, so a recorded id may now be a pane of a session you made:
    # unpin only Hailback's own hb- sessions that way (other ids are just forgotten)
    live = {p["id"]: (tty, p["session"]) for tty, p in tmuxctl.panes(max_age=0).items()} if ids else {}
    done = {i for i in ids if i not in live or not live[i][1].startswith("hb-") or tmuxctl.unpin(live[i][0])}
    if done:
        with _state_lock:
            st = load_state()
            keep = [i for i in st.get("term_pinned", []) if i not in done]
            if keep:
                st["term_pinned"] = keep
            else:
                st.pop("term_pinned", None)
            save_state(st)


term_startup_cleanup = term_unpin_all


def _win_track_new_tab(since):
    """Remember the console tab New chat just opened (the first one that starts after `since`), so it's listed
    even while it's an idle shell, like tabs started from the app on macOS."""
    def watch():
        for _ in range(30):
            time.sleep(0.5)
            new = [t for t, c in providers.windows_consoles(max_age=0).items() if c["started"] >= since]
            if new:
                with _state_lock:
                    st = load_state()
                    st["tracked_ttys"] = ([t for t in st.get("tracked_ttys", []) if t not in new] + new)[-30:]
                    save_state(st)
                _win_titles["t"] = 0
                invalidate_sessions()
                return
    __import__("threading").Thread(target=watch, daemon=True).start()


def windows_new_session(path, prompt, agent_id="claude-code"):
    """New chat on Windows: a new Windows Terminal tab (or a PowerShell window) in the folder, running the agent.
    The first message is passed on the command line (claude "message"), since typing into a Windows console
    isn't implemented yet (docs/TERMINAL.md). The PowerShell script is sent Base64-encoded (-EncodedCommand),
    so quotes, ; & % in the message can't break the command line."""
    import base64, shutil
    agent = next((a for a in providers.new_chat_agents(CONFIG.get("agents"), limit=0) if a["id"] == agent_id), None)  # any offered or configured agent
    if not agent:
        return {"ok": False, "error": "unknown agent"}
    if path:  # any real folder; Claude Code asks to trust a new one (shown in the chat as buttons)
        folder = os.path.realpath(os.path.expanduser(path))
        if not os.path.isdir(folder):
            return {"ok": False, "error": "folder not found"}
    else:
        folder = HOME
    command = (agent.get("command") or "").strip()
    prompt = (prompt or "").strip()
    q = lambda v: "'" + str(v).replace("'", "''") + "'"  # PowerShell single-quoted string
    script = f"Set-Location -LiteralPath {q(folder)}"
    if command:
        script += f"; {command}" + (f" {q(prompt)}" if prompt and agent_id != "shell" else "")
    encoded = base64.b64encode(script.encode("utf-16-le")).decode()
    shell = shutil.which("pwsh") or shutil.which("powershell") or "powershell"
    ps = [shell, "-NoLogo", "-NoExit", "-EncodedCommand", encoded]
    wt = shutil.which("wt") or shutil.which("wt.exe")
    try:
        if wt:  # Windows Terminal: a tab in the most recent window
            subprocess.Popen([wt, "-w", "0", "new-tab", "-d", folder] + ps, close_fds=True)
            how = "Windows Terminal tab"
        else:   # plain console window
            subprocess.Popen(ps, cwd=folder, creationflags=getattr(subprocess, "CREATE_NEW_CONSOLE", 0x10), close_fds=True)
            how = "PowerShell window"
    except OSError as e:
        return {"ok": False, "error": f"couldn't open a terminal ({e})"}
    _log(f"new {agent_id} chat in a {how}")
    _win_track_new_tab(time.time() - 1)
    return {"ok": True, "tty": "", "opened": how, "first_message_sent": bool(command and prompt and agent_id != "shell")}


def _after_open(tty, prompt, agent_id, command):
    """Track the new tab and type the first message once the agent (or shell) is ready."""
    prompt = (prompt or "").strip()
    with _state_lock:  # tabs started from the app are always listed, even as idle shells
        st = load_state()
        st["tracked_ttys"] = ([t for t in st.get("tracked_ttys", []) if t != tty] + [tty])[-30:]
        save_state(st)
    invalidate_sessions()
    if agent_id != "claude-code":
        def type_later():
            # wait until the shell (or the program) has started: the tab must exist and stay quiet for 1.5 s
            time.sleep(2)
            for _ in range(20):
                invalidate_sessions()
                if any(x["tty"] == tty for x in sessions()):
                    break
                time.sleep(0.5)
            time.sleep(2.5 if command else 1.5)
            if prompt:
                send_text(tty, prompt)
        __import__("threading").Thread(target=type_later, daemon=True).start()
        return {"ok": True, "tty": tty}

    def deliver_first_message():
        # Launchers like `headroom wrap` can start Claude twice, so wait until the same session has been
        # idle on this tab for 4 s before typing the first message.
        stable_sid, since = None, 0
        for _ in range(120):
            time.sleep(1)
            s = next((x for x in sessions() if x["tty"] == tty), None)
            # not while Claude is still starting or a menu (folder trust...) is up: its Enter would pick an option
            if not s or s["raw_status"] != "idle" or s.get("starting") or s["state"] == "approval":
                stable_sid = None
                continue
            if s["session_id"] != stable_sid:
                stable_sid, since = s["session_id"], time.time()
            elif time.time() - since >= 4:
                if prompt:
                    send_text(tty, prompt)
                return
    __import__("threading").Thread(target=deliver_first_message, daemon=True).start()
    return {"ok": True, "tty": tty}


@terminal_action(lambda *a, **k: {'ok': False, 'error': NOT_AVAILABLE})
def stop(sid):
    """Stop the current step. Claude Code: a real Esc key press (focus the tab, press Esc via
    System Events; needs Accessibility permission and an unlocked Mac). Anything else: Ctrl-C."""
    s = _session_of(sid)
    if not s:
        return {"ok": False, "error": "that tab is no longer listed"}
    sid = s["session_id"]  # a stand-in id from startup: use the real one from here on
    if s.get("agent") != "claude-code":
        return interrupt(sid)
    script = '''on run argv
      tell application "Terminal"
        repeat with w in windows
          try
            repeat with t in tabs of w
              if tty of t is (item 1 of argv) then
                set selected of t to true
                set index of w to 1
                activate
              end if
            end repeat
          end try
        end repeat
      end tell
      delay 0.4
      tell application "System Events" to key code 53
      return "ok"
    end run'''
    try:
        r = subprocess.run(["osascript", "-e", script, s["tty"]], capture_output=True, text=True, timeout=15)
    except subprocess.TimeoutExpired:
        return {"ok": False, "error": "the Mac didn't respond (is a permission prompt open?)"}
    if r.stdout.strip() != "ok":
        err = r.stderr.strip()
        if "assistive" in err or "-1719" in err or "not allowed" in err:
            return {"ok": False, "error": "macOS needs Accessibility permission for the dashboard to press Esc "
                                          "(System Settings > Privacy & Security > Accessibility)"}
        return {"ok": False, "error": f"couldn't press Esc ({err[:80]})"}
    for _ in range(12):  # confirm Claude stopped
        time.sleep(0.25)
        invalidate_sessions()
        cur = _session_of(sid)
        if not cur or cur["raw_status"] != "busy":
            return {"ok": True}
    return {"ok": False, "error": "Esc was pressed but Claude is still working. Is the Mac locked?"}


@terminal_action(lambda *a, **k: {'ok': False, 'error': NOT_AVAILABLE})
def interrupt(sid):
    """Stop what's running in a tab, like pressing Ctrl-C (SIGINT to its foreground process group)."""
    s = _session_of(sid)
    if not s or not TTY_RE.match(s.get("tty") or ""):
        return {"ok": False, "error": "that tab is no longer listed"}
    out = subprocess.run(["ps", "-o", "pgid=,stat=", "-t", s["tty"].replace("/dev/", "")], capture_output=True, text=True).stdout
    groups = {int(l.split()[0]) for l in out.splitlines() if len(l.split()) == 2 and "+" in l.split()[1]}
    sent = 0
    for g in groups:
        try:
            os.killpg(g, signal.SIGINT); sent += 1
        except Exception:
            pass
    return {"ok": bool(sent), "error": None if sent else "nothing to stop"}


SHELLS = {"zsh", "-zsh", "bash", "-bash", "login", "fish", "-fish"}


def _foreground_non_shell(tty):
    """Commands in the tab's foreground process group that aren't the shell itself."""
    out = subprocess.run(["ps", "-o", "stat=,comm=", "-t", tty.replace("/dev/", "")],
                         capture_output=True, text=True).stdout
    procs = []
    for line in out.splitlines():
        parts = line.split(None, 1)
        if len(parts) == 2 and "+" in parts[0]:
            name = os.path.basename(parts[1].strip())
            if name not in SHELLS:
                procs.append(name)
    return procs


@terminal_action(lambda *a, **k: {'ok': False, 'error': NOT_AVAILABLE})
def end_session(sid):
    """Stop one Claude session (SIGTERM, like closing it normally) and close its tab
    when only the shell is left. Never force-kills anything."""
    s = _session_of(sid)
    if not s:
        return {"ok": False, "error": "That session is no longer running."}
    pid, tty = s["pid"], s["tty"]
    if s.get("agent") == "shell" and not s.get("repl"):
        pid = None  # a shell's running command (a dev server...) is never stopped by ending the chat
    who = s.get("repl") or s.get("agent_label") or "Claude"  # python, psql... end with the chat
    # A launcher wrapper (e.g. `headroom wrap claude`) restarts Claude when it exits, so stop the
    # wrapper first, then Claude. Wrapper = Claude's parent, if it isn't the shell itself.
    # Resolve by tab, not by the recorded pid: a session can change ID/pid early on, and launchers
    # (e.g. `headroom wrap`) may restart Claude, so stop every Claude in the tab plus any non-shell parent.
    claude_tab = bool(TTY_RE.match(tty or "")) and s.get("agent") == "claude-code"
    targets = ([pid] if pid else []) + (_claudes_on(tty) if claude_tab else [])
    if s.get("agent") not in ("claude-code", "shell"):
        targets = targets or [s["pid"]]
    if not _stop(targets, tty if claude_tab else None):
        return {"ok": False, "error": f"{who} didn't stop within 10 seconds. The tab is unchanged."}
    if not TTY_RE.match(tty or ""):
        return {"ok": True, "closed": False, "detail": f"{who} ended. Its tab couldn't be found."}
    for _ in range(60):  # helpers (MCP servers, shell hooks) finish shortly after claude
        rest = _foreground_non_shell(tty)
        if not rest:
            break
        time.sleep(0.2)
    if rest:
        return {"ok": True, "closed": False,
                "detail": f"{who} ended. The tab is still running {', '.join(sorted(set(rest)))}, so it was left open."}
    script = '''on run argv
      tell application "Terminal"
        repeat with w in windows
          try
            repeat with t in tabs of w
              if tty of t is (item 1 of argv) then
                do script "exit" in t
                return "ok"
              end if
            end repeat
          end try
        end repeat
      end tell
      return "missing"
    end run'''
    subprocess.run(["osascript", "-e", script, tty], capture_output=True, text=True, timeout=8)
    time.sleep(1.5)
    # Profiles set to "don't close when the shell exits" leave a finished tab behind.
    # Close its window only if that tab is alone there and nothing runs in it (no prompt can appear).
    tidy = '''on run argv
      tell application "Terminal"
        repeat with w in windows
          try
            repeat with t in tabs of w
              if tty of t is (item 1 of argv) then
                if (count of tabs of w) is 1 and (busy of t) is false then
                  close w
                  return "closed"
                end if
                return "kept"
              end if
            end repeat
          end try
        end repeat
      end tell
      return "gone"
    end run'''
    subprocess.run(["osascript", "-e", tidy, tty], capture_output=True, text=True, timeout=8)
    time.sleep(0.5)
    _tabs_cache["t"] = 0
    still = tty in terminal_tabs()
    if still:
        return {"ok": True, "closed": False,
                "detail": "Claude ended and the shell exited. The tab shares a window with other tabs, "
                          "so it was left open. Close it with Cmd+W."}
    return {"ok": True, "closed": True, "detail": "Session ended and its tab closed."}


def attention(x):
    """Something new since you last opened this chat: new Claude messages, or it started needing you."""
    seen = x.get("seen") or 0
    return any(t > seen for t in x.get("claude_ts") or []) or \
        (x["state"] in ("approval", "needs_you") and (x.get("since") or 0) > seen)


def _push_info():
    st = load_state()
    return {"host": HOST_INFO, "unread": sum(1 for e in load_events() if not e.get("read")),"push": st["push"], "channel": st["channel"], "app_devices": len(active_subscriptions(st)),
            "app_push_available": bool(webpush), "active_channels": sorted(channels(st)), "terminal": TERMINAL,
            "notify": notify_prefs(st), "push_hours": st.get("push_hours", list(PUSH_HOURS)), "away_after": away_after(st), "phone_wait": phone_wait(st), "new_chat_in": new_chat_in(st), "tmux": bool(tmuxctl.tmux_bin()),
            "phone_open": app_open("phone")}  # the phone app is on screen: the Mac app stays quiet, like WhatsApp


class H(BaseHTTPRequestHandler):
    def log_message(self, *a):
        pass

    def _logreq(self, code, t0):
        if self.command == "POST":  # paths + outcome only, never message text
            who = "mac" if self._local() else ("phone" if self.headers.get("Cf-Connecting-Ip") else "remote")
            print(f"{time.strftime('%H:%M:%S')} {who} POST {self.path} -> {code} in {time.time() - t0:.1f}s", flush=True)

    PROXY_HEADERS = ("X-Forwarded-For", "X-Forwarded-Host", "X-Forwarded-Proto", "Cf-Connecting-Ip", "Cf-Ray",
                     "Tailscale-User-Login", "Forwarded")

    def _local(self):
        """A browser on this Mac. Tunnels (cloudflared, tailscale serve) also connect from
        127.0.0.1, so anything carrying proxy headers counts as remote."""
        if self.client_address[0] not in ("127.0.0.1", "::1"):
            return False
        return not any(self.headers.get(h) for h in self.PROXY_HEADERS)

    def _channel(self):
        """How this request reached the computer, for the app's connection chip."""
        if self._local():
            return {"kind": "local", "label": "This computer"}
        if self.headers.get("Cf-Ray") or self.headers.get("Cf-Connecting-Ip"):
            return {"kind": "cloudflare", "label": "Cloudflare"}
        if self.headers.get("Tailscale-User-Login"):
            return {"kind": "tailscale", "label": "Tailscale"}
        if self.client_address[0] not in ("127.0.0.1", "::1"):
            return {"kind": "lan", "label": "Local network"}
        return {"kind": "proxy", "label": "Proxy"}

    def _cors_origin(self):
        """The Origin, if it's another address of this dashboard (cross-origin call to a direct address)."""
        origin = self.headers.get("Origin") or ""
        host = self.headers.get("Host", "")
        if not origin or origin in (f"http://{host}", f"https://{host}"):
            return ""
        return origin if origin in page_origins() else ""

    def end_headers(self):
        o = self._cors_origin()
        if o:
            self.send_header("Access-Control-Allow-Origin", o)
            self.send_header("Access-Control-Allow-Credentials", "true")
            self.send_header("Access-Control-Expose-Headers", "ETag")
            self.send_header("Vary", "Origin")
        super().end_headers()

    def do_OPTIONS(self):
        """CORS preflight, approved only for this dashboard's own page addresses."""
        if not self._cors_origin():
            self.send_response(403)
            self.send_header("Content-Length", "0")
            self.end_headers()
            return
        self.send_response(204)
        self.send_header("Access-Control-Allow-Methods", "GET, POST")
        self.send_header("Access-Control-Allow-Headers", "Content-Type, X-Dash, X-Filename, If-None-Match, Authorization, X-Hb-Device, X-Hb-Visible, X-Hb-Req")
        if self.headers.get("Access-Control-Request-Private-Network") == "true":
            self.send_header("Access-Control-Allow-Private-Network", "true")
        self.send_header("Access-Control-Max-Age", "600")
        self.send_header("Content-Length", "0")
        self.end_headers()

    def _tailscale_ok(self):
        """`tailscale serve` proxies from 127.0.0.1 and sets Tailscale-User-Login to the tailnet user it
        verified (Funnel traffic from the internet gets no such header). Cloudflare also connects from
        127.0.0.1 and passes headers through, so anything Cloudflare touched (it always adds Cf-Ray)
        can't use this path."""
        login = (self.headers.get("Tailscale-User-Login") or "").strip().lower()
        if not login or not TAILSCALE_USERS or self.client_address[0] not in ("127.0.0.1", "::1"):
            return False
        if self.headers.get("Cf-Ray") or self.headers.get("Cf-Connecting-Ip"):
            return False
        return login in TAILSCALE_USERS

    def _local_browser(self):
        host = self.headers.get("Host", "").rsplit(":", 1)[0]
        return self._local() and host in ("127.0.0.1", "localhost") and not isinstance(self.connection, SSLSocket)

    def _https(self):
        if isinstance(self.connection, SSLSocket):
            return True
        return (self.client_address[0] in ("127.0.0.1", "::1")
                and self.headers.get("X-Forwarded-Proto") == "https"
                and (self._tailscale_ok() or access_ok(self.headers.get("Cf-Access-Jwt-Assertion"))))

    def _authed(self):
        """Loopback is local. Remote requests require HTTPS and a paired device."""
        if self._local_browser():
            return True
        if not self._https():
            return False
        device = load_state().get("paired_devices", {}).get(self._device_key())
        return bool(device and device["expires"] > time.time())

    def _device_key(self):
        cookie = SimpleCookie(self.headers.get("Cookie") or "").get("hb_device")
        return sha256(cookie.value.encode()).hexdigest() if cookie else None

    _host_ok = _authed

    def _manage_pairing(self, body):
        now = time.time()
        if self.path == "/api/devices/revoke":
            with _state_lock:
                state = load_state()
                devices = state.get("paired_devices", {})
                for key, device in list(devices.items()):
                    if device["id"] == body.get("id"):
                        del devices[key]
                        state["webpush"] = [sub for sub in state["webpush"] if sub.get("pairing") != key]
                save_state(state)
            return self._send(200, '{"ok":true}')
        try:
            target = urlsplit(str(body.get("origin", "")))
            if (target.scheme != "https" or not target.hostname or target.username is not None
                    or target.path not in ("", "/") or target.query or target.fragment):
                raise ValueError
            origin = f"https://{target.netloc}"
        except ValueError:
            return self._send(400, '{"error":"Enter the HTTPS dashboard address."}')
        code = secrets.token_urlsafe(24)
        with _state_lock:
            _pairing_codes.clear()
            _pairing_codes[code] = (origin, now + PAIRING_SECONDS)
        url = f"{origin}/pair#{code}"
        image = ""
        qrencode = shutil.which("qrencode", path=os.defpath + os.pathsep + os.environ.get("PATH", "")
                               + os.pathsep + "/opt/homebrew/bin" + os.pathsep + "/usr/local/bin")
        if qrencode:
            import base64
            try:
                png = subprocess.run([qrencode, "-o", "-", "-s", "5"], input=url.encode(),
                                     capture_output=True, check=True, timeout=5).stdout
                image = "data:image/png;base64," + base64.b64encode(png).decode()
            except (OSError, subprocess.SubprocessError):
                pass
        return self._send(200, json.dumps({"url": url, "image": image}))

    def _redeem_pairing(self, body, origin):
        code = str(body.get("code", ""))
        now = time.time()
        token = secrets.token_urlsafe(32)
        with _state_lock:
            expected_origin, expires = _pairing_codes.get(code, ("", 0))
            if expected_origin != origin or expires <= now:
                return self._send(403, '{"error":"This pairing link expired or was already used."}')
            state = load_state()
            devices = {key: device for key, device in state.get("paired_devices", {}).items()
                       if device["expires"] > now}
            devices[sha256(token.encode()).hexdigest()] = {
                "id": secrets.token_hex(16), "name": str(body.get("name", "")).strip()[:80] or "Phone",
                "expires": now + DEVICE_SECONDS,
            }
            state["paired_devices"] = devices
            save_state(state)
            del _pairing_codes[code]
        self.send_response(200)
        self.send_header("Set-Cookie", self._device_cookie(token, DEVICE_SECONDS))
        self.send_header("Cache-Control", "no-store")
        self.send_header("Content-Length", "0")
        self.end_headers()

    def _device_cookie(self, token, max_age):
        """The device cookie. Host-only, unless a configured direct address (endpoints) is a subdomain of the
        address this request came to (e.g. lan.<host> under <host>): then it's set for <host> and its subdomains,
        so the same paired device is recognised on the direct Wi-Fi address too. Never wider than that."""
        host = (self.headers.get("Host") or "").rsplit(":", 1)[0].strip().lower()
        sub = host and not host.replace(".", "").isdigit() and any(
            (urlsplit(e["url"]).hostname or "").lower().endswith("." + host) for e in ENDPOINTS)
        return (f"hb_device={token}; Path=/; Max-Age={int(max_age)}" + (f"; Domain={host}" if sub else "")
                + "; Secure; HttpOnly; SameSite=Strict")

    def _send(self, code, body, ctype="application/json", cache="no-store", etag_body=None, cookie=None):
        """etag_body: bytes the ETag is computed from (defaults to the body). A matching
        If-None-Match gets a bodyless 304. Text bodies over 1 KB are gzipped when accepted."""
        import gzip, hashlib
        self._logreq(code, getattr(self, "_t0", time.time()))
        entry = getattr(self, "_req_entry", None)
        if entry is not None:  # remember the answer for a repeat of this request (see _req_claim)
            self._req_entry = None
            if self._req_kept:
                SENT.finish(self._req_kept, code, body, ctype)
            else:
                entry["resp"] = (code, body, ctype)
                entry["done"].set()
        data = body if isinstance(body, bytes) else body.encode()
        etag = None
        if code == 200 and self.command == "GET":
            etag = '"' + hashlib.sha1(etag_body if etag_body is not None else data).hexdigest()[:20] + '"'
            if self.headers.get("If-None-Match") == etag:
                self.send_response(304)
                self.send_header("ETag", etag)
                self.send_header("Cache-Control", cache)
                self.end_headers()
                return
        gz = (len(data) > 1024 and "gzip" in (self.headers.get("Accept-Encoding") or "")
              and ctype.split(";")[0] in ("application/json", "text/html", "application/javascript", "application/manifest+json", "text/plain"))
        if gz:
            data = gzip.compress(data, 5)
        self.send_response(code)
        self.send_header("Content-Type", ctype)
        self.send_header("Cache-Control", cache)
        if cookie:
            self.send_header("Set-Cookie", cookie)
        if etag:
            self.send_header("ETag", etag)
        if gz:
            self.send_header("Content-Encoding", "gzip")
        self.send_header("Vary", "Accept-Encoding")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def _peer_gone(self):
        """The browser closed the stream (or vanished): its socket reads as closed. It sends nothing after the GET."""
        import select, ssl
        try:
            if not select.select([self.connection], [], [], 0)[0]:
                return False
            return self.connection.recv(1) == b""
        except ssl.SSLWantReadError:
            return False
        except (OSError, ValueError):
            return True

    def _term_stream(self, q):
        """GET /api/term/stream: Server-Sent Events from a tmux client on the chat's pane (Terminal view)."""
        import base64
        t0 = time.time()
        sid = q.get("sid", [""])[0]
        cur = _session_of(sid)
        why = term_eligible(cur)
        if why:
            return self._send(404, json.dumps({"error": why}))
        sid = cur["session_id"]  # a stand-in id from startup: use the real one from here on
        cols, rows = _term_size_clamp(q.get("cols", ["80"])[0], q.get("rows", ["24"])[0]) or (80, 24)
        tty, vid = cur["tty"], secrets.token_hex(8)
        with _term_lock:
            full = len(TERM_VIEWERS) >= TERM_MAX
            if not full:  # reserved now, so the cap holds while the client starts
                TERM_VIEWERS[vid] = {"tty": tty, "pane": (tmuxctl.pane(tty) or {}).get("id", ""), "sid": sid,
                                     "viewer": None, "cols": cols, "rows": rows, "active": time.time(), "want": None}
        if full:
            return self._send(429, json.dumps({"error": "Too many Terminal views are open."}))
        self.close_connection = True
        reason = "closed"
        try:
            colors = {k: q[k][0].lower() for k in ("fg", "bg") if re.fullmatch(r"[0-9A-Fa-f]{6}", q.get(k, [""])[0])}
            terminfo = tmuxctl.ensure_terminfo(TERM_DIR)
            viewer = tmuxctl.Viewer.open(tty, cols, rows, terminfo, colors or None)
            if not viewer:
                return self._send(503, json.dumps({"error": "tmux couldn't attach to the session."}))
            with _term_lock:
                e = TERM_VIEWERS[vid]
                e.update(viewer=viewer, active=time.time())
            _term_size(tty)
            self._logreq(200, t0)
            self.send_response(200)
            self.send_header("Content-Type", "text/event-stream")
            self.send_header("Cache-Control", "no-store")
            self.send_header("X-Accel-Buffering", "no")
            self.end_headers()

            def event(name, data):
                self.wfile.write(f"event: {name}\ndata: {data}\n\n".encode())
                self.wfile.flush()

            # the pane's scroll mode, so the page knows from the start whether xterm keeps its own scrollback
            pm = tmuxctl.pane_modes(tty, e["pane"] or None)
            mode = term_scroll_mode(pm) if pm else ""
            event("hello", json.dumps({"vid": vid, "cols": cols, "rows": rows, "mode": mode}))
            # \r\n between lines: the page's terminal (convertEol off, as the live bytes need) would start each
            # line of a bare \n where the previous one ended
            feed = tmuxctl.HistoryFeed(tty, e["pane"] or None)
            hist = feed.start().replace("\r\n", "\n").replace("\n", "\r\n")
            event("history", base64.b64encode(hist.encode()).decode())
            last_write = last_check = mode_check = time.time()
            mode_dirty = False
            # lines that left the screen go into the view's scrollback from tmux's history, not from what the client
            # drew (see HistoryFeed). Without the private terminal type the view has no scrollback to fill.
            hist_dirty, hist_check, tail, held = bool(terminfo), 0.0, b"", b""
            while True:
                if e["want"]:  # a resize from POST /api/term/resize, applied here: only this thread uses the viewer
                    want, e["want"] = e["want"], None
                    viewer.set_size(*want)
                d = viewer.read(0.25)
                gone = d is None
                if d:  # coalesce: gather for ~16 ms or up to 64 KB, then one event
                    end = time.time() + 0.016
                    while len(d) < 65536 and time.time() < end:
                        more = viewer.read(max(0.0, end - time.time()))
                        if more is None:
                            gone = True
                        if not more:
                            break
                        d += more
                    tail, mode_dirty, hist_dirty = (tail + d)[-8192:], True, bool(terminfo)
                if d or held:  # held: new scrollback, sent together with the repaint that follows it
                    d, held = held + (d or b""), b""
                    for i in range(0, len(d), 65536):
                        event("data", base64.b64encode(d[i:i + 65536]).decode())
                    last_write = time.time()
                if gone:
                    reason = "The tmux client exited." if tmuxctl.panes(max_age=0).get(tty) else "The chat ended."
                    break
                now = time.time()
                if now - last_write >= 15:
                    self.wfile.write(b": k\n\n")
                    self.wfile.flush()
                    last_write = now
                if self._peer_gone():
                    return
                if hist_dirty and mode == "local" and now - hist_check >= 0.25 and tmuxctl.ends_clean(tail):
                    hist_dirty, hist_check = False, now
                    held = feed.next()
                    if held:
                        viewer.repaint()
                # a program taking or leaving the screen always draws: after output, at most twice a second, tell
                # the page when the scroll mode changes (the private terminal type shows no screen switch)
                if mode_dirty and now - mode_check >= 0.5:
                    mode_dirty, mode_check = False, now
                    pm = tmuxctl.pane_modes(tty, e["pane"] or None)
                    if pm and term_scroll_mode(pm) != mode:
                        mode = term_scroll_mode(pm)
                        event("mode", json.dumps({"mode": mode}))
                if now - last_check >= 2:
                    last_check = now
                    why = _term_why(tty)
                    if why:
                        reason = why
                        break
            event("end", json.dumps({"reason": reason}))
        except (BrokenPipeError, ConnectionResetError, OSError):
            pass
        finally:
            term_close(vid)

    def do_GET(self):
        self._t0 = time.time()
        try:
            return self._do_get()
        except (BrokenPipeError, ConnectionResetError):
            pass  # the client went away mid-answer
        except Exception as e:  # always answer, so a bad parameter is an error, not a dropped connection
            print(f"{time.strftime('%H:%M:%S')} GET {urlsplit(self.path).path} crashed: {e!r:.150}", flush=True)
            try:
                self._send(500, json.dumps({"ok": False, "error": f"the {HOST_INFO['kind']} hit an error ({type(e).__name__})"}))
            except Exception:
                pass

    def _do_get(self):
        url = urlsplit(self.path)
        if url.path == "/pair" and self._https():
            return self._send(200, open(os.path.join(HERE, "pair.html"), "rb").read(), "text/html; charset=utf-8")
        static = {"/manifest.webmanifest": ("manifest.webmanifest", "application/manifest+json"),
                  "/sw.js": ("sw.js", "application/javascript"),
                  "/vendor/xterm/xterm.js": ("vendor/xterm/xterm.js", "application/javascript"),
                  "/vendor/xterm/xterm.css": ("vendor/xterm/xterm.css", "text/css")}
        if url.path in static or re.match(r"^/icons/[a-z0-9-]+\.png$", url.path):
            name, ctype = static.get(url.path, (url.path.lstrip("/"), "image/png"))
            path = os.path.join(HERE, name)
            if os.path.isfile(path):
                return self._send(200, open(path, "rb").read(), ctype,
                                  cache="no-cache" if name == "sw.js" else "public, max-age=86400")
            return self._send(404, "not found", "text/plain")
        if url.path == "/api/ping":  # connection probe: answers either way, so the page can tell "up" from "who are you"
            ok = self._authed()
            return self._send(200 if ok else 401, json.dumps({"ok": ok, "id": INSTANCE_ID if ok else ""}))
        if url.path == "/app/access-done":
            # The iPhone app's Cloudflare sign-in: it opens this address in Apple's sign-in sheet, which shares Safari's
            # cookies (so an existing Access login just goes through). Access lets the request in only once you're signed
            # in; we hand the verified Access token back to the app through its own URL scheme. The token only gets past
            # Cloudflare: Hailback itself still needs the paired-device cookie.
            state = parse_qs(url.query).get("state", [""])[0]
            jwt = self.headers.get("Cf-Access-Jwt-Assertion") or ""
            if not re.fullmatch(r"[A-Za-z0-9_-]{16,64}", state) or not access_ok(jwt):
                return self._send(403, "Sign in through the public address.", "text/plain; charset=utf-8")
            self.send_response(302)
            self.send_header("Location", f"hailback://access?state={state}&token={jwt}")
            self.send_header("Cache-Control", "no-store")
            self.send_header("Content-Length", "0")
            self.end_headers()
            return
        if not self._authed():
            if self._https() and not url.path.startswith("/api/"):
                # an unpaired device over HTTPS (e.g. the installed phone app after an upgrade): the pairing page,
                # where a link or code can be pasted, instead of a dead end
                return self._send(403, open(os.path.join(HERE, "pair.html"), "rb").read(), "text/html; charset=utf-8")
            return self._send(403, "Open Hailback on its host computer and pair this device from Settings.",
                              "text/plain; charset=utf-8")
        self.path = url.path
        if self.path == "/api/devices" and self._local_browser():
            devices = load_state().get("paired_devices", {})
            return self._send(200, json.dumps([d for d in devices.values() if d["expires"] > time.time()]))
        if self.path == "/api/term/stream":
            return self._term_stream(parse_qs(url.query))
        if self.path == "/api/conversation":
            q = parse_qs(url.query)
            sid = q.get("sid", [""])[0]
            cur = _session_of(sid)
            if not cur:
                return self._send(404, json.dumps({"error": "That session is no longer running."}))
            sid = cur["session_id"]  # a stand-in id from startup: use the real one from here on
            # the agent's own status line (model · mode · folder), read from the tab for the open chat only
            status = providers.status_line(providers.screen_text(cur["tty"], 60, max_age=1.5)) \
                if cur.get("agent") != "shell" and TTY_RE.match(cur.get("tty") or "") else ""
            if cur.get("agent") != "claude-code" or cur.get("starting"):
                return self._send(200, json.dumps({"turns": providers.conversation(cur), "status_line": status}), cache="no-cache")
            try:
                limit = max(10, min(int((q.get("limit") or ["80"])[0] or 80), 400))
            except ValueError:
                return self._send(400, json.dumps({"error": "limit must be a number"}))
            return self._send(200, json.dumps({"turns": conversation(sid, limit), "status_line": status}))
        if self.path == "/api/sessions" and not self._local():
            # The phone app polls every 2 s while it's open: note it, so the Mac's alert sounds
            # (~/.claude/scripts/sound.sh) stay quiet while you're using the phone.
            try:
                with open(PHONE_MARK, "a"):
                    os.utime(PHONE_MARK, None)
            except Exception:
                pass
        if self.path == "/api/sessions":
            dev = self.headers.get("X-Hb-Device", "")
            if dev in ("phone", "desktop") and self.headers.get("X-Hb-Visible") == "1":
                APP_OPEN[dev] = time.time()
            if self.headers.get("X-Hb-Client") == "mac-app" and self._local():
                MAC_APP_SEEN[0] = time.time()
            payload = {"sessions": sessions(), "client": "mac" if self._local() else "remote", "via": self._channel(), **_push_info()}
            stable = json.dumps(payload, sort_keys=True).encode()
            return self._send(200, json.dumps({"now": time.time(), **payload}), etag_body=stable, cache="no-cache")
        if self.path == "/api/desk":
            if not self._local():
                return self._send(403, json.dumps({"ok": False, "error": "only on this computer"}))
            return self._send(200, json.dumps(desk_cards()), cache="no-store")
        if self.path == "/api/desk/answer":
            if not self._local():
                return self._send(403, json.dumps({"ok": False, "error": "only on this computer"}))
            q = parse_qs(url.query)
            return self._send(200, json.dumps(desk_answer(q.get("sid", [""])[0], q.get("reply", [""])[0])), cache="no-store")
        if self.path == "/api/delivered":  # what became of a POST that got no answer
            if not self._local():
                return self._send(403, json.dumps({"ok": False, "error": "only on this computer"}))
            q = parse_qs(url.query)
            try:
                at = float(q.get("at", ["0"])[0])
            except ValueError:
                at = 0.0
            return self._send(200, json.dumps(SENT.look(q.get("key", [""])[0], at)), cache="no-store")
        if self.path == "/api/avatar":
            return self._send(200, json.dumps({"chats": avatar_chats()}), cache="no-store")
        if self.path == "/api/tts/voices":
            return self._send(200, json.dumps({"voices": tts_voices()}), cache="no-store")
        if self.path == "/api/search":
            q = parse_qs(url.query).get("q", [""])[0][:200]
            return self._send(200, json.dumps({"results": search_chats(q)}), cache="no-store")
        if self.path == "/api/resolve":  # the id the page should open for an id it doesn't list (an old stand-in id)
            cur = _session_of(parse_qs(url.query).get("sid", [""])[0])
            if not cur:
                return self._send(404, json.dumps({"error": "That session is no longer running."}))
            return self._send(200, json.dumps({"sid": cur["session_id"]}))
        if self.path == "/api/info":
            sid = parse_qs(url.query).get("sid", [""])[0]
            inf = session_info(sid) if SID_RE.match(sid) else None
            return self._send(200 if inf else 404, json.dumps(inf or {"error": "That session is no longer running."}))
        if self.path in ("/api/complete", "/api/suggest"):
            q = parse_qs(url.query)
            sid, line = q.get("sid", [""])[0], q.get("line", [""])[0][:2000]
            cur = _session_of(sid)
            if not cur or cur.get("agent") != "shell":
                return self._send(404, json.dumps({"error": "completion is for shell chats"}))
            if cur.get("repl"):  # python, psql...: shell file/command completion and history don't apply
                return self._send(200, json.dumps({"rest": ""} if self.path == "/api/suggest" else {"head": line, "word": "", "items": [], "common": ""}),
                                  cache="no-store")
            if self.path == "/api/suggest":
                return self._send(200, json.dumps({"rest": complete.suggest(line)}), cache="no-store")
            return self._send(200, json.dumps(complete.complete(line, cur.get("cwd", ""))), cache="no-store")
        if self.path == "/api/status-line":  # the open chat's agent status line, refreshed every few seconds
            sid = parse_qs(url.query).get("sid", [""])[0]
            cur = _session_of(sid)
            ok = cur and cur.get("agent") != "shell" and TTY_RE.match(cur.get("tty") or "")
            line = providers.status_line(providers.screen_text(cur["tty"], 60, max_age=1.5)) if ok else ""
            return self._send(200, json.dumps({"status_line": line}), cache="no-store")
        if self.path in ("/api/commands", "/api/permissions", "/api/screen"):
            sid = parse_qs(url.query).get("sid", [""])[0]
            cur = _session_of(sid)
            if not cur:
                return self._send(404, json.dumps({"error": "That session is no longer running."}))
            if self.path == "/api/commands":
                return self._send(200, json.dumps(commands.list_commands(cur.get("agent", ""), cur.get("cwd", ""))))
            if self.path == "/api/permissions":
                return self._send(200, json.dumps(commands.read_permissions(cur.get("cwd", ""))))
            text = providers.screen_text(cur.get("tty", ""), 80, "contents", max_age=0.3) if TTY_RE.match(cur.get("tty") or "") else ""
            cols = providers.screen_cols(cur["tty"]) if text else None  # the tab's width: shown at the terminal's own width
            ansi = tmuxctl.capture(cur["tty"], ansi=True) if tmuxctl.pane(cur.get("tty", "")) else ""  # exact colours (tmux)
            locked = mac_locked() and not ansi  # keys reach a tmux pane while locked
            return self._send(200, json.dumps({"text": text, "locked": locked, "state": cur["state"], "cols": cols, "ansi": ansi}))
        if self.path == "/api/endpoints":
            # a device paired before its cookie covered the direct address: re-issue it (same token, same expiry)
            refresh = None
            raw = SimpleCookie(self.headers.get("Cookie") or "").get("hb_device")
            if raw and ENDPOINTS and not self._local_browser():
                dev = load_state().get("paired_devices", {}).get(self._device_key())
                cookie = self._device_cookie(raw.value, (dev or {}).get("expires", 0) - time.time())
                if dev and "Domain=" in cookie:
                    refresh = cookie
            # the public address (Cloudflare tunnel) too, so the phone app can fall back to it off Wi-Fi
            pub = _origin_of(CONFIG.get("public_url", "") or load_state().get("public_url", ""))
            public = {"name": "Cloudflare" if ACCESS_TEAM else "Public address", "url": pub} if pub else None
            return self._send(200, json.dumps({"id": INSTANCE_ID, "endpoints": ENDPOINTS, "public": public}), cookie=refresh)
        if self.path == "/api/agents":
            return self._send(200, json.dumps({"agents": [{"id": a["id"], "name": a["name"]} for a in agents()]}))
        if self.path == "/api/folders":
            return self._send(200, json.dumps({"folders": trusted_folders()[:60]}))
        if self.path == "/api/browse":
            q = parse_qs(url.query)
            return self._send(200, json.dumps(browse_folders(q.get("path", [""])[0][:1000], q.get("q", [""])[0][:200])),
                              cache="no-store")
        if self.path == "/api/events":
            evs = load_events()
            live = {x["session_id"] for x in sessions()}
            for e in evs:
                e["live"] = e["sid"] in live
            return self._send(200, json.dumps({"events": evs[:100]}))
        if self.path == "/api/push/key":
            return self._send(200, json.dumps({"key": VAPID_PUB, "available": bool(webpush)}))
        if self.path == "/favicon.ico":
            return self._send(204, b"", "image/x-icon")
        if self.path in ("/", "/index.html"):
            return self._send(200, open(f"{HERE}/index.html", "rb").read(), "text/html; charset=utf-8", cache="no-cache")
        self._send(404, "not found", "text/plain")

    def do_POST(self):
        self._t0 = time.time()
        try:
            return self._do_post()
        except Exception as e:  # always answer, so the app never waits forever
            print(f"{time.strftime('%H:%M:%S')} POST {self.path} crashed: {e!r:.150}", flush=True)
            try:
                self._send(500, json.dumps({"ok": False, "error": f"the {HOST_INFO['kind']} hit an error ({type(e).__name__})"}))
            except Exception:
                pass
        finally:
            entry = getattr(self, "_req_entry", None)
            if entry is not None:  # answered without _send (shouldn't happen): don't keep a repeat waiting
                self._req_entry = None
                if self._req_kept:
                    SENT.finish(self._req_kept)
                else:
                    entry["done"].set()

    UPLOAD_MAX = 25 * 1024 * 1024

    def _upload(self):
        """Save a file from the phone so a prompt can reference it by path."""
        from urllib.parse import unquote
        n = int(self.headers.get("Content-Length") or 0)
        if n <= 0:
            return self._send(400, json.dumps({"ok": False, "error": "empty file"}))
        if n > self.UPLOAD_MAX:
            return self._send(413, json.dumps({"ok": False, "error": "file is over 25 MB"}))
        raw = unquote(self.headers.get("X-Filename") or "file")
        base, ext = os.path.splitext(os.path.basename(raw))
        base = re.sub(r"[^A-Za-z0-9._-]+", "-", base).strip("-.")[:60] or "file"
        ext = re.sub(r"[^A-Za-z0-9.]", "", ext)[:10]
        day = time.strftime("%Y-%m-%d")
        folder = f"{HOME}/.claude/dashboard-uploads/{day}"
        os.makedirs(folder, exist_ok=True)
        path = f"{folder}/{time.strftime('%H%M%S')}-{base}{ext}"
        left = n
        with open(path, "wb") as f:
            while left:
                chunk = self.rfile.read(min(left, 1 << 20))
                if not chunk:
                    break
                f.write(chunk)
                left -= len(chunk)
        if left:
            os.remove(path)
            return self._send(400, json.dumps({"ok": False, "error": "upload was cut off"}))
        return self._send(200, json.dumps({"ok": True, "path": path, "size": n}))

    # words Whisper should spell right; add your own project/client names in the config file ("voice_vocabulary")
    VOCAB = ", ".join(["Hailback", "Desk", "Claude", "Claude Code", "Cloudflare", "Vercel", "Netlify", "Supabase", "Slack", "GitHub", "PWA"]
                      + CONFIG.get("voice_vocabulary", [])) + "."

    def _transcribe(self):
        """Voice note from the phone -> text, using the local Whisper server (free, stays on this Mac)."""
        import tempfile, uuid, urllib.request
        n = int(self.headers.get("Content-Length") or 0)
        if n <= 0 or n > 15 * 1024 * 1024:
            return self._send(400, json.dumps({"ok": False, "error": "recording is empty or over 15 MB"}))
        data = self.rfile.read(n)
        t0 = time.time()
        with tempfile.TemporaryDirectory() as d:
            src, wav = os.path.join(d, "in.audio"), os.path.join(d, "in.wav")
            open(src, "wb").write(data)
            r = subprocess.run([FFMPEG, "-loglevel", "error", "-y", "-i", src, "-ar", "16000", "-ac", "1", wav],
                               capture_output=True, timeout=60)
            if r.returncode or not os.path.exists(wav):
                return self._send(200, json.dumps({"ok": False, "error": "couldn't read that recording"}))
            # project names in the open tabs help Whisper spell them right
            titles = ", ".join(sorted({x.get("tab_title", "") for x in sessions() if x.get("tab_title")}))[:400]
            prompt = f"{self.VOCAB} {titles}"
            b = uuid.uuid4().hex
            parts = []
            for k, v in (("response_format", "json"), ("temperature", "0"), ("prompt", prompt)):
                parts.append(f'--{b}\r\nContent-Disposition: form-data; name="{k}"\r\n\r\n{v}\r\n'.encode())
            parts.append(f'--{b}\r\nContent-Disposition: form-data; name="file"; filename="a.wav"\r\nContent-Type: audio/wav\r\n\r\n'.encode()
                         + open(wav, "rb").read() + b"\r\n")
            parts.append(f"--{b}--\r\n".encode())
            req = urllib.request.Request(CONFIG.get("whisper_url", "http://127.0.0.1:8178/inference"), data=b"".join(parts), method="POST",
                                         headers={"Content-Type": f"multipart/form-data; boundary={b}"})
            try:
                text = json.load(urllib.request.urlopen(req, timeout=120)).get("text", "")
            except Exception:
                return self._send(200, json.dumps({"ok": False, "error": f"the voice service on the {HOST_INFO['kind']} isn't running"}))
        text = re.sub(r"\[(BLANK_AUDIO|MUSIC|NOISE|SILENCE)[^\]]*\]|\((?:music|silence|noise)\)", "", text, flags=re.I)
        text = re.sub(r"\s+", " ", text).strip()
        return self._send(200, json.dumps({"ok": True, "text": text, "seconds": round(time.time() - t0, 1)}))

    def _do_post(self):
        invalidate_sessions()
        # Host + custom header + Origin: other websites can't drive this endpoint
        # (the custom header forces a CORS preflight, which we never approve).
        origin = self.headers.get("Origin")
        local = self._local_browser()
        scheme = "http" if local else "https"
        pairing = self.path == "/api/pair/redeem"
        same_origin = origin == f"{scheme}://{self.headers.get('Host', '')}"
        if ((not pairing and not self._authed()) or self.headers.get("X-Dash") != "1"
                or (not local and (not self._https() or not origin or not origin.startswith("https://")))
                or (pairing and (local or not same_origin))
                or (origin and not same_origin and not self._cors_origin())):
            return self._send(403, "forbidden", "text/plain")
        key = self.headers.get("X-Hb-Req", "")
        if REQ_RE.match(key):  # the app's own retry of a request (another address after a timeout): do it once
            keeps = self.path in DELIVERS
            entry, new = SENT.claim(key) if keeps else _req_claim(key)
            if not new:
                entry["done"].wait(REQ_WAIT_S)
                code, body, ctype = entry.get("resp") or (200, json.dumps({"ok": False, "error": "still working on it"}),
                                                          "application/json")
                return self._send(code, body, ctype)
            self._req_entry, self._req_kept = entry, key if keeps else None
        if self.path == "/api/upload":
            return self._upload()
        if self.path == "/api/transcribe":
            return self._transcribe()
        n = min(int(self.headers.get("Content-Length") or 0), 64_000)
        try:
            body = json.loads(self.rfile.read(n) or b"{}")
        except Exception:
            return self._send(400, json.dumps({"ok": False, "error": "bad json"}))
        if not isinstance(body, dict):
            return self._send(400, '{"error":"Expected a JSON object."}')
        if self.path == "/api/pair/redeem":
            return self._redeem_pairing(body, origin)
        if self.path == "/api/tts":
            audio, why = tts(body.get("text"), body.get("voice"), body.get("speed"))
            return self._send(200, audio, "audio/wav") if audio else self._send(503, json.dumps({"ok": False, "error": why}))
        if self.path in ("/api/pair/create", "/api/devices/revoke"):
            if not local or not same_origin:
                return self._send(403, "forbidden", "text/plain")
            return self._manage_pairing(body)
        if self.path == "/api/focus":
            return self._send(200, json.dumps({"ok": focus_tab(body.get("tty", ""))}))
        if self.path == "/api/key":
            res = answer_key(str(body.get("sid", "")), str(body.get("key", "")), str(body.get("print") or ""))
            return self._send(200, json.dumps({"ok": res == "ok", "error": None if res == "ok" else res}))
        if self.path.startswith("/api/voice/"):
            if not self._local():  # the key is on this computer's keyboard
                return self._send(403, json.dumps({"ok": False, "error": "only on this computer"}))
            if self.path == "/api/voice/warm":
                __import__("threading").Thread(target=_warm_whisper, daemon=True).start()
                if body.get("only") != "speech":
                    VOICE.warm()
                return self._send(200, json.dumps({"ok": True}))
            keep = body.get("keep") is True
            if self.path == "/api/voice/clear-history":
                with _vh_lock:
                    if os.path.exists(VOICE_HISTORY):
                        os.remove(VOICE_HISTORY)
                return self._send(200, json.dumps({"ok": True}))
            if self.path == "/api/voice/outcome":  # how a command ended, when only the app knows
                said = VOICE_OUTCOMES.get(str(body.get("what", "")))
                if keep and said:
                    note_voice(do="result", answer=said)
                return self._send(200, json.dumps({"ok": bool(said)}))
            if self.path == "/api/voice/history":
                return self._send(200, json.dumps({"ok": True, "history": voice_history()[::-1][:300]}))
            if self.path == "/api/voice/decide":
                t0, heard, waiting = time.time(), str(body.get("heard", "")), keep and _approval_open()
                if isinstance(body.get("card"), dict):
                    d = desk_decide(body["card"], heard, body.get("asked"), open_mic=body.get("open_mic") is True, tasks=body.get("tasks"), earlier=body.get("earlier"), threads=body.get("threads"))
                else:
                    d = voice_decide(heard, str(body.get("open", "")), body.get("asked"), body.get("open_mic") is True, body.get("tasks"), body.get("earlier"), body.get("said"), body.get("threads"))
                if keep and not d.get("ignored"):  # other people's words are never kept
                    s = _session_of(d["sid"]) if d.get("sid") else None
                    note_voice(heard=heard, do=d["do"], chat=voicectl.title(s) if s else "", answer=_voice_said(d, waiting or _approval_open()), sec=round(time.time() - t0, 1))
                return self._send(200, json.dumps(d))
            if self.path == "/api/voice/end-many":
                r = voice_end_many(body.get("chats"))
                if keep:
                    note_voice(do="result", answer=r["said"])
                return self._send(200, json.dumps(r))
            if self.path == "/api/voice/brief":
                cur = _session_of(str(body.get("sid", "")))
                waiting = keep and _approval_open()
                d = voicectl.brief(cur, VOICE, _voice_recent, _permission) if cur else voicectl._say("ask", "That chat is gone.")
                if keep:
                    note_voice(do="read out", chat=voicectl.title(cur) if cur else "", answer=_voice_said(d, waiting or _approval_open()))
                return self._send(200, json.dumps(d))
            if self.path == "/api/voice/answer":
                return self._send(200, json.dumps(_voice_result(voice_answer(str(body.get("sid", "")), body.get("do"), str(body.get("print") or "")), keep)))
            if self.path == "/api/voice/end":
                return self._send(200, json.dumps(_voice_result(voice_end(str(body.get("sid", "")), str(body.get("view") or "")), keep)))
            if self.path == "/api/voice/main":
                return self._send(200, json.dumps(_voice_result(voice_main(str(body.get("text", ""))), keep)))
            if self.path == "/api/voice/send":
                return self._send(200, json.dumps(_voice_result(voice_send(str(body.get("sid", "")), str(body.get("text", "")), str(body.get("view", ""))), keep)))
        if self.path == "/api/mark":
            sid = str(body.get("sid", ""))
            if not SID_RE.match(sid):
                return self._send(400, json.dumps({"ok": False, "error": "bad session id"}))
            sid = (_session_of(sid) or {}).get("session_id", sid)  # renamed during startup: save it for the real id
            with _state_lock:
                st = load_state()
                mine = st["sessions"].setdefault(sid, {})
                if "priority" in body:
                    pr = body["priority"]
                    if pr in ("P0", "P1", "P2", "P3"):
                        mine["priority"] = pr
                    else:
                        mine.pop("priority", None)
                if "pin" in body:
                    mine["pinned"] = bool(body["pin"]) or None
                if "archive" in body:
                    mine["archived"] = bool(body["archive"]) or None
                if "mute" in body:
                    mine["muted"] = bool(body["mute"]) or None
                if "seen" in body:
                    mine["seen"] = time.time()
                if "title" in body:  # rename the chat; empty goes back to the Terminal tab title
                    mine["title"] = re.sub(r"\s+", " ", str(body["title"] or "")).strip()[:80] or None
                for k in [k for k, v in mine.items() if v is None]:
                    del mine[k]
                if "park" in body:
                    who = (body["park"] or "").strip()[:60]
                    if who:
                        mine["parked"] = {"who": who, "since": time.time()}
                    else:
                        mine.pop("parked", None)
                live = {x["session_id"] for x in sessions()}
                st["sessions"] = {k: v for k, v in st["sessions"].items() if v and k in live}
                save_state(st)
            invalidate_sessions()  # so a rename or pin shows on the next poll
            return self._send(200, json.dumps({"ok": True}))
        if self.path == "/api/events/read":
            ids, sid = body.get("ids"), body.get("sid")
            with _ev_lock:
                evs = load_events()
                for e in evs:
                    if ids == "all" or (isinstance(ids, list) and e["id"] in ids) or (sid and e["sid"] == sid):
                        e["read"] = True
                write_private_json(EVENTS_FILE, evs)
            return self._send(200, json.dumps({"ok": True}))
        if self.path == "/api/push/subscribe":
            sub = body.get("subscription") or {}
            ok = isinstance(sub.get("endpoint"), str) and sub["endpoint"].startswith("https://") \
                and isinstance(sub.get("keys"), dict) and sub["keys"].get("p256dh") and sub["keys"].get("auth")
            if not ok:
                return self._send(400, json.dumps({"ok": False, "error": "bad subscription"}))
            with _state_lock:
                st = load_state()
                owner = {"local": True} if local else {"pairing": self._device_key()}
                st["webpush"] = [x for x in st["webpush"] if x["endpoint"] != sub["endpoint"]] + [
                    {"endpoint": sub["endpoint"], "keys": {"p256dh": sub["keys"]["p256dh"], "auth": sub["keys"]["auth"]},
                     "added": time.time(), "ua": (self.headers.get("User-Agent") or "")[:120],
                     **owner,
                     **({"device": body["device"]} if body.get("device") in ("phone", "desktop") else {})}]
                save_state(st)
            return self._send(200, json.dumps({"ok": True}))
        if self.path == "/api/push/test":
            endpoint = body.get("endpoint") if isinstance(body.get("endpoint"), str) else None
            if body.get("app"):
                owned = [sub for sub in active_subscriptions(load_state())
                         if (sub.get("local") if local else sub.get("pairing") == self._device_key())]
                if not endpoint or not any(sub["endpoint"] == endpoint for sub in owned):
                    return self._send(400, '{"ok":false,"error":"Enable notifications on this device first."}')
            res = deliver("Test from Hailback", "Notifications work. Tap to open the dashboard.", "",
                          only={"app"} if body.get("app") else None,
                          endpoint=endpoint)
            accepted = res.get("ntfy")
            ok = (isinstance(accepted, int) and 200 <= accepted < 300) or any(
                re.search(r":2\d\d$", status) for status in res.get("app", []))
            return self._send(200, json.dumps({"ok": ok, "result": res,
                                               **({} if ok else {"error": "No push service accepted the notification."})}))
        if self.path == "/api/settings":
            with _state_lock:
                st = load_state()
                if "push" in body:
                    st["push"] = bool(body["push"])
                if body.get("channel") in ("auto", "ntfy", "app", "both"):
                    st["channel"] = body["channel"]
                if isinstance(body.get("notify"), dict):
                    st["notify"] = {**notify_prefs(st), **{k: bool(v) for k, v in body["notify"].items() if k in NOTIFY_DEFAULTS}}
                ph = body.get("push_hours")
                if ph == "always" or (isinstance(ph, list) and len(ph) == 2 and all(isinstance(h, int) and 0 <= h <= 23 for h in ph)):
                    st["push_hours"] = ph
                elif ph == "default":
                    st.pop("push_hours", None)
                if body.get("away_after") in (60, 120, 300, 600):
                    st["away_after"] = body["away_after"]
                if isinstance(body.get("phone_wait"), dict):
                    st["phone_wait"] = {**phone_wait(st), **{k: v for k, v in body["phone_wait"].items()
                                                             if k in PHONE_WAIT and v in PHONE_WAIT_CHOICES}}
                if body.get("new_chat_in") in ("tab", "window", "tmux"):
                    st["new_chat_in"] = body["new_chat_in"]
                save_state(st)
            return self._send(200, json.dumps({"ok": True, "push": st["push"]}))
        if self.path == "/api/pick-folder":  # the system's folder dialog opens on this computer's screen
            if not self._local():
                return self._send(403, json.dumps({"error": "the system folder dialog only works in the app on this computer"}))
            return self._send(200, json.dumps(pick_folder_native()))
        if self.path == "/api/new":
            args = (str(body.get("path", "")), str(body.get("prompt", ""))[:4000], str(body.get("agent", "claude-code")))
            if body.get("terminal_tab") is False and tmuxctl.tmux_bin():  # the Mac app: tmux only, no Terminal tab
                return self._send(200, json.dumps(_tmux_new_session(*args, terminal_tab=False)))
            return self._send(200, json.dumps(new_session(*args)))
        if self.path == "/api/stop":
            return self._send(200, json.dumps(stop(str(body.get("sid", "")))))
        if self.path == "/api/interrupt":
            return self._send(200, json.dumps(interrupt(str(body.get("sid", "")))))
        if self.path == "/api/end":
            sid = str(body.get("sid", ""))
            if not SID_RE.match(sid):
                return self._send(400, json.dumps({"ok": False, "error": "bad session id"}))
            return self._send(200, json.dumps(end_session(sid)))
        if self.path == "/api/needs-mac":
            sid, action = str(body.get("sid", "")), body.get("action")
            cur = _session_of(sid)
            if not cur or not SID_RE.match(sid):
                return self._send(404, json.dumps({"ok": False, "error": "That session is no longer running."}))
            sid = cur["session_id"]  # a stand-in id from startup: use the real one from here on
            if action == "remind":
                ok = set_mac_flag(sid, remind=True, reason=(cur.get("needs_mac") or {}).get("reason", ""))
                return self._send(200, json.dumps({"ok": ok, "error": None if ok else "nothing to remind about"}))
            if action in ("skip", "done"):
                res = send_text(cur.get("tty", ""), (MAC_SKIP_MSG if action == "skip" else MAC_DONE_MSG).format(kind=HOST_INFO["kind"]))
                if res == "ok":
                    set_mac_flag(sid, remove=True)
                return self._send(200, json.dumps({"ok": res == "ok", "error": None if res == "ok" else res}))
            if action == "clear":
                set_mac_flag(sid, remove=True)
                return self._send(200, json.dumps({"ok": True}))
            return self._send(400, json.dumps({"ok": False, "error": "unknown action"}))
        if self.path == "/api/answer":
            ans = body.get("answers") if isinstance(body.get("answers"), list) else []
            return self._send(200, json.dumps(answer_questions(str(body.get("sid", "")), ans[:10])))
        if self.path == "/api/screen-choose":
            try:
                idx = int(body.get("index", -1))
            except Exception:
                idx = -1
            res = answer_menu(str(body.get("sid", "")), idx, str(body.get("print") or ""))
            if res.get("ok"):
                invalidate_sessions()
            return self._send(200, json.dumps(res))
        if self.path == "/api/keys":
            return self._send(200, json.dumps(press_keys(str(body.get("sid", "")), str(body.get("key", "")))))
        if self.path == "/api/permissions":
            sid = str(body.get("sid", ""))
            cur = _session_of(sid)
            if not cur:
                return self._send(404, json.dumps({"ok": False, "error": "That session is no longer running."}))
            res = commands.edit_permission(cur.get("cwd", ""), str(body.get("scope", "")), str(body.get("list", "")),
                                           str(body.get("rule", "")), str(body.get("action", "")))
            if res.get("ok"):
                _log(f"permissions: {body.get('action')} {body.get('list')} {str(body.get('rule'))[:80]} ({body.get('scope')})")
            return self._send(200, json.dumps(res))
        if self.path == "/api/queue":
            sid = str(body.get("sid", ""))
            sid = (_session_of(sid) or {}).get("session_id", sid) if SID_RE.match(sid) else sid
            return self._send(200, json.dumps(queue_action(sid, str(body.get("action", "")),
                                                           str(body.get("text", "")), str(body.get("id", "")))))
        if self.path in ("/api/term/input", "/api/term/resize"):
            return self._send(200, json.dumps(term_post(self.path, body)))
        if self.path == "/api/term/wheel":
            return self._send(200, json.dumps(term_wheel(body)))
        if self.path == "/api/send":
            at = time.time()
            res = send_text(body.get("tty", ""), str(body.get("text", "")))
            return self._send(200, json.dumps({"ok": res == "ok", "error": None if res == "ok" else res, "at": at}))
        self._send(404, "not found", "text/plain")


if __name__ == "__main__":
    if "--test" in sys.argv:  # a second copy for trying changes: no pushes, no typing queued messages (the main one does both)
        print("test copy: push notifications and the message queue are off")
    else:
        __import__("threading").Thread(target=push_watcher, daemon=True).start()
        for p in (STATE_FILE, STATE_FILE + ".bak", EVENTS_FILE):  # written before these were kept private
            make_private(p)
        queue_restore_sending()  # before the worker starts: a message cut off by a stop is held, not retyped
        __import__("threading").Thread(target=queue_worker, daemon=True).start()
        term_startup_cleanup()
        __import__("threading").Thread(target=SEARCH.update, daemon=True).start()  # first build reads every transcript once
    print(f"Claude dashboard on http://127.0.0.1:{PORT}")
    # Optional HTTPS listener, e.g. so a phone on the same Wi-Fi can connect directly (docs/ACCESS.md):
    #   "https": {"port": 7789, "cert": "~/.config/hailback/tls/fullchain.pem", "key": "~/.config/hailback/tls/key.pem"}
    # Every request on it needs the key (cookie or Authorization header); nothing counts as "this computer".
    hs = CONFIG.get("https") or {}
    if hs.get("cert") and hs.get("key") and "--test" not in sys.argv:  # a test copy stays on its own port only
        import ssl
        try:
            ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
            ctx.minimum_version = ssl.TLSVersion.TLSv1_2
            ctx.load_cert_chain(os.path.expanduser(hs["cert"]), os.path.expanduser(hs["key"]))
            class HS(H):
                timeout = 30  # a connection that never finishes its handshake can't hold a thread forever
            hsrv = ThreadingHTTPServer((hs.get("bind", "0.0.0.0"), int(hs.get("port", 7789))), HS)
            # handshake in each request's own thread, not in accept(): one stalled client can't block the rest
            hsrv.socket = ctx.wrap_socket(hsrv.socket, server_side=True, do_handshake_on_connect=False)
            __import__("threading").Thread(target=hsrv.serve_forever, daemon=True).start()
            print(f"  and on https://<this computer>:{hs.get('port', 7789)} (key required)")
        except Exception as e:
            print(f"HTTPS listener not started: {e!r:.160}", flush=True)
    if "--test" not in sys.argv:  # stopping (Ctrl-C, SIGTERM from launchd/systemd) unpins viewed windows
        import atexit
        atexit.register(term_unpin_all)
        signal.signal(signal.SIGTERM, lambda *a: sys.exit(0))
    try:
        ThreadingHTTPServer(("127.0.0.1", PORT), H).serve_forever()
    finally:
        if "--test" not in sys.argv:
            term_unpin_all()
