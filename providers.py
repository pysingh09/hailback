"""Agent providers: recognise what runs in each terminal tab and describe it.

Level 0 (any tab): program, folder, busy/idle, last screen of text, type/keys.
Level 1 (agents with a transcript): conversation, replies, unread, context use.
Level 2 (live status + menus) is Claude Code, handled by the server's Claude path.

This module stays generic: no personal values, no Claude assumptions. Stdlib only.
"""
import glob
import json
import os
import re
import subprocess
import sys
import time
import uuid
from datetime import datetime

import tmuxctl

try:
    import winproc  # Windows: process list, command lines, folders (stdlib ctypes)
except ImportError:
    winproc = None

HOME = os.path.expanduser("~")
SHELLS = {"zsh", "-zsh", "bash", "-bash", "login", "fish", "-fish", "sh", "-sh",
          "pwsh", "powershell", "cmd"}  # Windows shells (process names without .exe)
CODEX_DIR = os.environ.get("CODEX_HOME", f"{HOME}/.codex") + "/sessions"

# program name -> (agent id, display name, level)
# Coding agents that run in a terminal, by the program name they show (same on macOS, Linux and Windows,
# where ".exe" is dropped). Level 1 = Hailback also reads its transcript; the rest are level 0 (status from CPU,
# screen, menus as buttons, typing and keys). Add yours with config "agent_programs": {"name": "Label"}.
KNOWN = {
    "codex": ("codex", "Codex", 1),
    "gemini": ("gemini", "Gemini", 0),
    "aider": ("aider", "Aider", 0),
    "cursor-agent": ("cursor", "Cursor", 0),     # Cursor CLI (also installed as `agent`, see AMBIGUOUS)
    "agy": ("antigravity", "Antigravity", 0),    # Google Antigravity CLI
    "copilot": ("copilot", "Copilot", 0),        # GitHub Copilot CLI
    "opencode": ("opencode", "OpenCode", 0),
    "qwen": ("qwen", "Qwen Code", 0),
    "amp": ("amp", "Amp", 0),
    "crush": ("crush", "Crush", 0),
    "goose": ("goose", "Goose", 0),
    "grok": ("grok", "Grok", 0),
    "kiro-cli": ("kiro", "Kiro", 0),
    "droid": ("droid", "Droid", 0),
    "auggie": ("auggie", "Augment", 0),
    "kimi": ("kimi", "Kimi", 0),
}
# generic program names several agents use: told apart by the program file they run from
AMBIGUOUS = {"agent": [("cursor", "cursor-agent"), ("grok", "grok")]}


def add_known(programs):
    """Extra agents from config: {"program": "Label"} (level 0)."""
    for prog, label in (programs or {}).items():
        prog = str(prog).lower().removesuffix(".exe")
        if prog and prog not in KNOWN and re.match(r"^[\w.@+-]{1,40}$", prog):
            KNOWN[prog] = (re.sub(r"[^a-z0-9-]", "-", prog), str(label)[:40] or prog, 0)


def _ts(s):
    try:
        return datetime.fromisoformat(str(s).replace("Z", "+00:00")).timestamp()
    except Exception:
        return 0.0


def tab_id(tty, pid):
    """Stable UUID-shaped id for a non-Claude tab (same program run = same id)."""
    return str(uuid.uuid5(uuid.NAMESPACE_URL, f"agentpager:{tty}:{pid}"))


def starting_ids(tty, pid):
    """The ids a tab may have been listed under while its agent was starting (see other_tabs: tab_id of the
    tab's login process, or of the agent itself where no login process is known, as on Windows). Both stay
    the same while the tab is open, so they can be recomputed at any time without remembering anything."""
    ids = {tab_id(tty, pid)}
    root = _TAB_ROOT.get(tty)
    if root is not None:
        ids.add(tab_id(tty, root))
    return ids


_TAB_ROOT = {}


def _foreground():
    """tty -> foreground processes [(pid, ppid, cpu, args)] for every terminal tty.
    Also records each tty's oldest process (its login), which identifies the tab itself."""
    if winproc:
        return {tty: c["procs"] for tty, c in windows_consoles().items()}
    out = subprocess.run(["ps", "-axo", "pid=,ppid=,stat=,%cpu=,tty=,args="], capture_output=True, text=True).stdout
    fg = {}
    _TAB_ROOT.clear()
    for line in out.splitlines():
        parts = line.split(None, 5)
        if len(parts) < 6 or not parts[4].startswith(("ttys", "pts/")):  # macOS ttysNNN, Linux pts/N
            continue
        tty, pid = "/dev/" + parts[4], int(parts[0])
        _TAB_ROOT[tty] = min(_TAB_ROOT.get(tty, pid), pid)
        if "+" in parts[2]:
            fg.setdefault(tty, []).append((pid, int(parts[1]), float(parts[3]), parts[5]))
    return fg


# ---------- Windows: console tabs from the process tree ----------
# A Windows "tab" is the program a terminal started (its root): a child of Windows Terminal (or VS Code's
# terminal), or a shell/agent whose launcher has exited or is Explorer (a console window). Its tab id is
# "win:<root pid>", the whole tree below it is what runs in the tab. The server keeps only roots it can
# actually attach to (winconsole.py title), so GUI programs never show up.
WIN_HOSTS = {"windowsterminal", "openconsole", "code", "cursor"}       # their children are terminal tabs
WIN_LAUNCHERS = {"explorer", "wt"}  # console windows started from these (or from a launcher that has exited)
WIN_CONSOLE_PROGS = {"node", "python", "python3", "py", "bun", "deno", "claude", "bash", "wsl", "agent"}  # + KNOWN
WIN_SKIP = {"conhost", "openconsole", "windowsterminal"}
_win_cache = {"t": 0.0, "v": {}}
_win_cpu = {}    # pid -> (wall time, cpu seconds) from the previous look
_WIN_START = {}  # pid -> start time


def _exe(name):
    n = name.lower()
    return n[:-4] if n.endswith(".exe") else n


def windows_consoles(max_age=1.0):
    """tty -> {"root": pid, "started": t, "procs": [(pid, ppid, cpu %, command line)]} for every candidate tab."""
    if time.time() - _win_cache["t"] < max_age:
        return _win_cache["v"]
    procs = winproc.processes()
    by = {pid: (ppid, _exe(name)) for pid, ppid, name in procs}
    kids = {}
    for pid, (ppid, _) in by.items():
        kids.setdefault(ppid, []).append(pid)
    start = lambda pid: _WIN_START.get(pid) or _WIN_START.setdefault(pid, winproc.times(pid)[0])
    roots = []
    for pid, (ppid, name) in by.items():
        if name in WIN_SKIP or pid == 0:
            continue
        parent = by.get(ppid)
        if parent and parent[1] in WIN_HOSTS:
            roots.append(pid)
        elif name in SHELLS or name in KNOWN or name in WIN_CONSOLE_PROGS:
            # parent gone (or its pid reused by a newer process), or a launcher that isn't itself in a tab
            gone = not parent or (start(ppid) and start(pid) and start(ppid) > start(pid))
            launched = parent and parent[1] in WIN_LAUNCHERS
            if gone or launched:
                roots.append(pid)
    now, out, alive = time.time(), {}, set()
    for root in roots:
        tree, todo = [], [root]
        while todo:
            p = todo.pop()
            if by[p][1] in WIN_SKIP and p != root:
                continue
            tree.append(p)
            todo += kids.get(p, [])
        rows = []
        for p in tree:
            alive.add(p)
            t0, cpu_s = winproc.times(p)
            _WIN_START.setdefault(p, t0)
            prev = _win_cpu.get(p)
            pct = 100 * (cpu_s - prev[1]) / max(now - prev[0], 0.1) if prev else 0.0
            _win_cpu[p] = (now, cpu_s)
            rows.append((p, by[p][0], round(max(pct, 0.0), 1), winproc.cmdline(p) or by[p][1]))
        out[f"win:{root}"] = {"root": root, "started": _WIN_START.get(root, 0.0), "procs": rows}
    for p in [p for p in _win_cpu if p not in alive]:
        _win_cpu.pop(p, None)
    for p in [p for p in _WIN_START if p not in by]:
        _WIN_START.pop(p, None)
    _TAB_ROOT.clear()
    _TAB_ROOT.update({tty: c["root"] for tty, c in out.items()})
    _win_cache.update(t=time.time(), v=out)
    return out


# ---------- interactive prompts (REPLs and database shells) ----------
# Waiting at its prompt they're idle, not "running a command": busy only while they compute (CPU).
REPL_PROGRAMS = {  # always interactive
    "ipython": "IPython", "bpython": "bpython", "ptpython": "ptpython", "irb": "Ruby (irb)", "pry": "Ruby (pry)",
    "psql": "PostgreSQL", "pgcli": "PostgreSQL", "mysql": "MySQL", "mariadb": "MariaDB", "mycli": "MySQL",
    "sqlite3": "SQLite", "litecli": "SQLite", "duckdb": "DuckDB", "sqlplus": "Oracle SQL*Plus", "sql": "Oracle SQLcl",
    "sqlcl": "Oracle SQLcl", "mongosh": "MongoDB", "mongo": "MongoDB", "redis-cli": "Redis", "valkey-cli": "Valkey",
    "clickhouse": "ClickHouse", "clickhouse-client": "ClickHouse", "cqlsh": "Cassandra", "sqlcmd": "SQL Server",
    "usql": "usql", "snowsql": "Snowflake", "bq": "BigQuery", "ghci": "Haskell", "utop": "OCaml", "iex": "Elixir",
    "erl": "Erlang", "R": "R", "julia": "Julia", "lua": "Lua", "luajit": "Lua", "scala": "Scala", "clj": "Clojure",
    "racket": "Racket", "guile": "Guile", "gdb": "gdb", "lldb": "lldb", "bc": "bc", "sftp": "sftp", "ftp": "ftp",
}
INTERPRETERS = {"python": "Python", "python3": "Python", "pythonw": "Python", "py": "Python", "node": "Node.js",
                "deno": "Deno", "bun": "Bun", "ruby": "Ruby", "php": "PHP", "perl": "Perl", "tclsh": "Tcl", "jshell": "Java"}
REPL_SUBCOMMANDS = re.compile(r"(manage\.py|django-admin)\s+(shell|dbshell|shell_plus)\b|\brails\s+(c|console|db|dbconsole)\b"
                              r"|\bflask\s+shell\b|\bphp\s+artisan\s+tinker\b|\b(bun|deno)\s+repl\b|\biex\s+-S\b")


def repl_kind(args):
    """Display name if this command line is an interactive prompt (REPL / database shell), else ""."""
    parts = winproc.argv(args) if winproc else args.split()
    if not parts:
        return ""
    name = re.split(r"[\\/]", parts[0])[-1]
    name = name[:-4] if name.lower().endswith(".exe") else name
    name = re.sub(r"(\d+(\.\d+)*)$", "", name) if re.match(r"^(python|pypy|lua|ruby|php|perl)\d", name) else name
    m = REPL_SUBCOMMANDS.search(args)
    if m:
        return "Django shell" if "manage" in m.group(0) or "django" in m.group(0) else \
            "Rails console" if "rails" in m.group(0) else m.group(0).split()[-1].capitalize()
    if name in REPL_PROGRAMS:
        return REPL_PROGRAMS[name]
    if name in INTERPRETERS or name.lower() in INTERPRETERS:
        rest = parts[1:]
        if "-i" in rest or name.lower() == "php" and "-a" in rest:
            return INTERPRETERS.get(name, INTERPRETERS.get(name.lower()))
        # no script and no -c/-e/-m: the interactive prompt
        if not [a for a in rest if not a.startswith("-")] and not {"-c", "-e", "-m", "-p", "--eval", "--print"} & set(rest):
            return INTERPRETERS.get(name, INTERPRETERS.get(name.lower()))
    return ""


# npm packages whose script is a generic file name (Windows npm shims run node <package>/dist/index.js)
NPM_PROGRAMS = {"@openai/codex": "codex", "@google/gemini-cli": "gemini", "@anthropic-ai/claude-code": "claude",
                "@github/copilot": "copilot", "opencode-ai": "opencode", "@qwen-code/qwen-code": "qwen",
                "@sourcegraph/amp": "amp", "@charmland/crush": "crush", "@augmentcode/auggie": "auggie"}
GENERIC_SCRIPTS = {"index", "main", "cli", "entry", "run", "bin", "app"}


def _prog(args):
    parts = winproc.argv(args) if winproc else args.split()
    if not parts:
        return ""
    base = lambda p: re.split(r"[\\/]", p)[-1]
    name = base(parts[0])
    if name.lower().endswith(".exe"):
        name = name[:-4].lower()  # Windows: pwsh.exe -> pwsh, PING.EXE -> ping
    # interpreters: look at the script (node .../bin/gemini, python .../aider)
    if name.lower() in ("node", "python", "python3", "pythonw", "py", "bun") and len(parts) > 1:
        script = next((a for a in parts[1:] if not a.startswith("-")), parts[1])
        m = re.search(r"node_modules[\\/]((?:@[^\\/]+[\\/])?[^\\/]+)", script)
        pkg = m.group(1).replace("\\", "/") if m else ""
        name = NPM_PROGRAMS.get(pkg) or re.sub(r"\.(js|mjs|cjs|py)$", "", base(script))
        if name.lower() in GENERIC_SCRIPTS:  # ...\cursor-agent\versions\1.2\index.js -> cursor-agent
            name = next((c for c in reversed(re.split(r"[\\/]", script.lower())) if c in KNOWN), name)
    return name


def _exe_path(pid):
    """Full path of the program file a process runs ("" if unknown): tells apart agents sharing a name."""
    try:
        if winproc:
            return winproc.exe_path(pid)
        if os.path.exists(f"/proc/{pid}/exe"):
            return os.readlink(f"/proc/{pid}/exe")
        import ctypes
        buf = ctypes.create_string_buffer(4096)
        n = ctypes.CDLL("/usr/lib/libproc.dylib").proc_pidpath(int(pid), buf, 4096)
        return buf.value[:n].decode("utf-8", "replace") if n > 0 else ""
    except Exception:
        return ""


def agent_prog(pid, args):
    """The program's name, with a generic one (`agent`) resolved to the agent it really is."""
    prog = _prog(args)
    low = prog.lower()
    if low in AMBIGUOUS:
        where = (_exe_path(pid) + " " + args).lower()
        prog = next((real for hint, real in AMBIGUOUS[low] if hint in where), prog)
    return prog


def _cwds(pids):
    if not pids:
        return {}
    if winproc:
        return {p: c for p in pids if (c := winproc.cwd(p))}
    if os.path.isdir("/proc/self"):  # Linux: no lsof needed
        res = {}
        for p in pids:
            try:
                res[p] = os.readlink(f"/proc/{p}/cwd")
            except OSError:
                pass
        return res
    out = subprocess.run(["lsof", "-a", "-d", "cwd", "-Fpn", "-p", ",".join(map(str, pids))],
                         capture_output=True, text=True).stdout
    res, cur = {}, None
    for line in out.splitlines():
        if line.startswith("p"):
            cur = int(line[1:])
        elif line.startswith("n") and cur:
            res[cur] = line[1:]
    return res


def _start_time(pid):
    if winproc:
        return _WIN_START.get(pid) or winproc.times(pid)[0]
    out = subprocess.run(["ps", "-o", "lstart=", "-p", str(pid)], capture_output=True, text=True).stdout.strip()
    try:
        return time.mktime(time.strptime(out, "%a %b %d %H:%M:%S %Y"))
    except Exception:
        return 0.0


# ---------- Codex (level 1) ----------
_codex_cache = {}


def codex_rollout(cwd, started):
    """Newest Codex rollout for this folder written since the process started."""
    best, best_m = None, 0
    for day in sorted(glob.glob(f"{CODEX_DIR}/*/*/*"))[-3:]:  # last three days are enough for live tabs
        for f in glob.glob(f"{day}/rollout-*.jsonl"):
            m = os.path.getmtime(f)
            if m < started - 5 or m <= best_m:
                continue
            try:
                with open(f) as fh:
                    meta = json.loads(fh.readline())
            except Exception:
                continue
            if (meta.get("payload") or {}).get("cwd") == cwd:
                best, best_m = f, m
    return best


# what Codex records as "user" messages but writes itself
CODEX_INJECTED = ("<environment_context", "<recommended_plugins", "# AGENTS.md instructions", "<user_instructions",
                  "<permissions", "<turn_aborted")


def codex_parse(path):
    st = os.stat(path)
    key = (path, st.st_mtime, st.st_size)
    if _codex_cache.get(path, (None,))[0] == key:
        return _codex_cache[path][1]
    info = {"turns": [], "last_prompt": "", "last_reply": "", "last_tool": "", "reply_ts": [], "working": False,
            "context_tokens": 0, "context_window": None, "model": "", "last_prompt_ts": 0, "last_activity": st.st_mtime}
    last_message_source = None
    with open(path, encoding="utf-8", errors="ignore") as fh:
        for line in fh:
            try:
                e = json.loads(line)
            except Exception:
                continue
            t, p, ts = e.get("type"), e.get("payload") or {}, e.get("timestamp")
            pt = p.get("type")
            role, message = None, ""
            if t == "event_msg" and pt in ("user_message", "agent_message"):
                role = "you" if pt == "user_message" else "agent"
                message = p.get("message") or ""
            elif t == "response_item" and pt == "message" and p.get("role") in ("user", "assistant"):
                role = "you" if p["role"] == "user" else "agent"
                message = "\n".join(block["text"] for block in p.get("content", [])
                                    if block.get("type") in ("input_text", "output_text") and block.get("text"))
            if role == "you" and message.lstrip().startswith(CODEX_INJECTED):
                continue  # context Codex adds itself (folder, AGENTS.md, plugins), not something you typed
            if message:
                text = message[:20000 if role == "you" else 40000]
                previous = info["turns"][-1] if info["turns"] else {}
                # Older rollouts can record the same message in both formats.
                if last_message_source != t and previous.get("role") == role and previous.get("text") == text:
                    continue
                info["turns"].append({"role": role, "text": text, "ts": ts})
                last_message_source = t
                if role == "you":
                    info["last_prompt"], info["last_prompt_ts"] = message[:300], _ts(ts)
                else:
                    info["last_reply"] = message.strip().split("\n\n")[-1][-300:]
                    info["reply_ts"].append(_ts(ts))
            elif t == "response_item" and pt in ("function_call", "custom_tool_call", "local_shell_call"):
                name = p.get("name") or pt
                arg = p.get("arguments") or p.get("input") or ""
                brief = f"{name}: {str(arg)[:90]}"
                info["turns"].append({"role": "tool", "text": brief, "ts": ts})
                info["last_tool"] = brief
            elif t == "event_msg" and pt == "task_started":
                info["working"] = True
            elif t == "event_msg" and pt in ("task_complete", "turn_aborted"):
                info["working"] = False
            elif t == "event_msg" and pt == "token_count" and p.get("info"):
                u = p["info"].get("last_token_usage") or {}
                info["context_tokens"] = u.get("input_tokens") or info["context_tokens"]
                info["context_window"] = p["info"].get("model_context_window") or info["context_window"]
            elif t == "turn_context" and p.get("model"):
                info["model"] = p["model"]
    info["reply_ts"] = sorted(info["reply_ts"], reverse=True)[:40]
    _codex_cache[path] = (key, info)
    return info


# ---------- level 0: screen text ----------
_screen_cache = {}


def screen_text(tty, lines=120, which="contents", max_age=1.0):
    """Text of a tab. which="contents": what it shows right now (clear really clears it);
    which="history": the scrollback, used to rebuild the command history. Cached briefly."""
    key = (tty, which)
    hit = _screen_cache.get(key)
    if hit and time.time() - hit[0] < max_age:
        return hit[1]
    if tmuxctl.pane(tty):  # a tmux pane: its exact screen (and real scrollback for "history")
        text = tmuxctl.plain(tmuxctl.capture(tty, ansi=False, history=lines if which == "history" else 0))
        text = "\n".join(text.split("\n")[-lines:])
        _screen_cache[key] = (time.time(), text)
        return text
    if tty.startswith("win:"):  # Windows: read the agent's console through the helper (no scrollback: visible window)
        import sys
        helper = os.path.join(os.path.dirname(os.path.abspath(__file__)), "winconsole.py")
        try:
            r = subprocess.run([sys.executable, helper, "read", tty[4:], str(lines)], capture_output=True, timeout=10, creationflags=0x8)
            text = r.stdout.decode("utf-8", "replace") if r.returncode == 0 else ""
        except (OSError, subprocess.SubprocessError):
            text = ""
        _screen_cache[key] = (time.time(), text)
        return text
    text = _screen_text(tty, lines, which)
    _screen_cache[key] = (time.time(), text)
    return text


_cols_cache = {}


def screen_cols(tty):
    """How many columns wide the tab is (so the app can show the screen at the terminal's own width), or None."""
    hit = _cols_cache.get(tty)
    if hit and time.time() - hit[0] < 10:
        return hit[1]
    cols = (tmuxctl.pane(tty) or {}).get("cols")
    if not cols and sys.platform == "darwin" and tty.startswith("/dev/"):
        script = '''on run argv
          tell application "Terminal"
            repeat with w in windows
              try
                repeat with t in tabs of w
                  if tty of t is (item 1 of argv) then return number of columns of t
                end repeat
              end try
            end repeat
          end tell
          return ""
        end run'''
        try:
            out = subprocess.run(["osascript", "-e", script, tty], capture_output=True, text=True, timeout=5).stdout.strip()
            cols = int(out) if out.isdigit() else None
        except (OSError, subprocess.SubprocessError):
            pass
    _cols_cache[tty] = (time.time(), cols)
    return cols


def _screen_text(tty, lines, which):
    prop = "history" if which == "history" else "contents"
    script = f'''on run argv
      tell application "Terminal"
        repeat with j from 1 to count windows
          try
            repeat with i from 1 to count tabs of window j
              -- explicit index: on a loop variable, "contents of" means the item itself, not the tab's text
              if tty of tab i of window j is (item 1 of argv) then return {prop} of tab i of window j
            end repeat
          end try
        end repeat
      end tell
      return ""
    end run'''
    try:
        out = subprocess.run(["osascript", "-e", script, tty], capture_output=True, text=True, timeout=8).stdout
    except Exception:
        return ""
    rows = [r.rstrip() for r in out.splitlines()]
    while rows and not rows[-1]:
        rows.pop()
    return "\n".join(rows[-lines:])


PROMPT_CHARS = "❯$%#>➜λ»"


def parse_shell(text, max_blocks=40):
    """Split a shell's scrollback into [{cmd, ctx, out}] using the prompt the tab shows now as the pattern.
    Works for one-line prompts ("user@mac dir % ") and two-line ones (starship: a context line, then "❯ ").
    Returns [] when no prompt can be recognised; the caller then shows the raw screen."""
    lines = text.split("\n")
    while lines and not lines[-1].strip():
        lines.pop()
    if not lines:
        return []
    last = lines[-1].rstrip()
    m = re.search(rf"[{re.escape(PROMPT_CHARS)}]\s*$", last)
    if not m:
        return []
    char = last[m.start()]
    # Two-line prompt (starship): the prompt line is just the symbol and the same context line sits above every
    # command. A bare "$ " / "❯ " prompt has no such line, so check that the line above repeats.
    two_line = False
    if len(last.strip()) <= 2 and len(lines) >= 2 and lines[-2].strip():
        sym_idx = [i for i, ln in enumerate(lines) if ln.startswith(char + " ") or ln.strip() == char]
        head2 = lines[-2][:5]
        two_line = len(sym_idx) == 1 or all(i > 0 and lines[i - 1][:5] == head2 for i in sym_idx[-4:])
    if two_line:
        is_cmd = lambda ln: ln.startswith(char + " ") or ln.strip() == char
        cmd_of = lambda ln: ln.strip()[1:].strip()
    elif len(last.strip()) <= 2:  # bare symbol prompt: "$ cmd"
        is_cmd = lambda ln: ln.startswith(char + " ") or ln.strip() == char
        cmd_of = lambda ln: ln.strip()[1:].strip()
    else:
        head = last[:min(6, m.start())]  # user@host… stays put while the folder part changes
        is_cmd = lambda ln: ln.startswith(head) and (char + " ") in ln + " "
        cmd_of = lambda ln: ln[ln.index(char) + 1:].strip() if char in ln else ""
    idx = [i for i, ln in enumerate(lines) if is_cmd(ln)]
    if not idx or idx[-1] != len(lines) - 1:
        return []
    blocks = []
    for n, i in enumerate(idx[:-1]):  # the last prompt is the one waiting for input now
        end = idx[n + 1] - (1 if two_line else 0)
        cmd = cmd_of(lines[i])
        out = "\n".join(lines[i + 1:end]).rstrip()
        if not cmd and not out:
            continue  # an empty Enter
        ctx = lines[i - 1].strip() if two_line and i > 0 else ""
        blocks.append({"cmd": cmd, "ctx": ctx, "out": out[-8000:]})
    # Terminal keeps cleared lines in its scrollback; the screen doesn't. Show only what came after the last clear.
    cut = max((n for n, b in enumerate(blocks) if CLEAR_RE.match(b["cmd"])), default=-1)
    if cut >= 0:
        blocks = blocks[cut + 1:] or [{"cmd": "", "ctx": "", "out": "", "cleared": True}]
    return blocks[-max_blocks:]


CLEAR_RE = re.compile(r"^(?:clear|reset|cls|tput (?:clear|reset)|printf\s+['\"]\\(?:033|e)c['\"])\s*$")


def _title(raw, label, prog, cwd):
    """Tab title, unless it's just the terminal's default (then: the folder name)."""
    title = re.sub(r"^[\u2800-\u28ff✳◐◑◒◓·✻✽✶✢*]\s*", "", raw or "").strip()  # spinners agents put in the title (any braille dot pattern)
    generic = {"", "terminal", "zsh", "-zsh", "bash", "login", prog.lower(), label.lower()}
    if title.lower() in generic or title.lower().startswith(("terminal", "zsh")):
        return os.path.basename(cwd.rstrip("/")) or "home"
    return title


# ---------- discovery ----------
# ---------- menus drawn in a tab (folder trust, /model, Codex approvals, ...) ----------
# Terminal UIs built on Ink draw a select menu as a block of option lines, the chosen one marked "❯",
# with a footer like "Enter to confirm · Esc to cancel". Requiring the footer keeps prompts like
# starship's "❯" from looking like a menu.
MENU_FOOTER = re.compile(r"Enter (to )?(confirm|select|continue)|↑/?↓ (to )?(navigate|select|move)|Esc to (cancel|go back|exit)"
                         r"|select ↑/?↓|continue enter", re.I)  # Claude/Codex, Antigravity, Grok/Cursor styles
MENU_MARKS = "❯>▶›"  # how the chosen option is marked
BOX = " │┃╭╮╰╯─━"


def screen_menu(text):
    """{question, options, selected} for a menu on screen, else None.
    Two layouts: one option per line (descriptions indented further), or options in groups separated by blank
    lines, each an option line plus description lines at the same indent (Grok, Cursor)."""
    lines = (text or "").split("\n")
    foot = max((i for i, l in enumerate(lines) if MENU_FOOTER.search(l)), default=-1)
    if foot < 0:
        return None
    sel = None
    for i in range(foot - 1, max(-1, foot - 40), -1):
        m = re.match(rf"^([ │┃]*)[{MENU_MARKS}]\s+(\S.*)$", lines[i])
        if m:
            sel = (i, len(m.group(1)))
            break
    if not sel:
        return None
    i0, ind = sel
    col = ind + 2

    def kind(l):
        if len(l) <= col or not l[col:].strip():
            return None
        pre = l[:col].strip(" │┃")
        if pre not in ("",) and not (len(pre) == 1 and pre in MENU_MARKS):
            return None
        return "desc" if (pre == "" and l[col] == " ") else "opt"

    def clean(l):
        t = re.sub(r"^\d+[.)]\s+", "", l[col:].strip().strip(BOX).strip())
        return re.sub(r"\s{2,}", " · ", t)

    def block(at):  # the run of menu lines around line `at`
        a, b = at, at
        while a - 1 >= 0 and kind(lines[a - 1]):
            a -= 1
        while b + 1 < foot and kind(lines[b + 1]):
            b += 1
        return a, b

    start, end = block(i0)
    groups = [(start, end)]
    while groups[0][0] >= 2 and not lines[groups[0][0] - 1].strip() and kind(lines[groups[0][0] - 2]):
        groups.insert(0, block(groups[0][0] - 2))
    while groups[-1][1] + 2 < foot and not lines[groups[-1][1] + 1].strip() and kind(lines[groups[-1][1] + 2]):
        groups.append(block(groups[-1][1] + 2))
    groups = [g for g in groups if kind(lines[g[0]]) == "opt" or g[0] <= i0 <= g[1]]  # a title above isn't one
    options, selected = [], 0
    if len(groups) > 1:  # grouped layout: the first line of each group is the option
        for a, b in groups:
            if a <= i0 <= b:
                selected = len(options)
            options.append(clean(lines[a]))
        start = groups[0][0]
    else:
        for j in range(start, end + 1):
            if kind(lines[j]) != "opt":
                continue
            if lines[j][ind:ind + 1] in MENU_MARKS:
                selected = len(options)
            options.append(clean(lines[j]))
    if len(options) < 2:
        return None
    above = [l.strip(BOX) for l in lines[max(0, start - 14):start] if l.strip(BOX)]
    asks = [l for l in above if "?" in l]
    block, k = [], start - 1  # else the title: the lines right above the options, up to a blank line
    while k >= 0 and not lines[k].strip(BOX):
        k -= 1
    while k >= 0 and lines[k].strip(BOX) and len(block) < 2:
        block.insert(0, lines[k].strip(BOX))
        k -= 1
    q = asks[-1:] if asks else block
    return {"question": " ".join(q)[:300], "options": options[:15], "selected": selected}


# ---------- the agent's status line (under its input box) ----------
INPUT_ROW = re.compile(r"^[\s│┃]*[›❯>](\s|$)")
RULE_ROW = re.compile(r"^[\s─━┄┈═╌╍╰╯╭╮│┃]+$")
HINT = re.compile(r"\?\s*for shortcuts|for agents|f\d+ to view|esc to (interrupt|cancel)|ctrl\+\w|"
                  r"shift\+tab|tab to (cycle|switch)|for (help|commands)|^\(.*\)$", re.I)


def status_line(text):
    """The status line an agent TUI draws under its input box (Codex: "model effort · folder"; Claude Code:
    "⏵⏵ auto mode on" or your statusline), without key hints. "" if there's none."""
    rows = (text or "").split("\n")
    while rows and not rows[-1].strip():
        rows.pop()
    start = max(0, len(rows) - 14)
    at = max((i for i in range(start, len(rows)) if INPUT_ROW.match(rows[i])), default=-1)
    if at < 0:
        return ""
    i = at + 1
    while i < len(rows) and rows[i].strip() and not RULE_ROW.match(rows[i]):
        i += 1  # the rest of a long input
    parts = []
    for r in rows[i:]:
        if not r.strip() or RULE_ROW.match(r):
            continue
        for n, seg in enumerate(re.split(r"\s{3,}|\s+[·|]\s+", r.strip(" │┃"))):
            seg = re.sub(r"\s*\((shift\+tab|tab|ctrl)[^)]*\)", "", seg).strip()
            if n == 0 and parts and parts[-1].endswith(("/", "\\", "-", "_")):
                parts[-1] += seg  # a long folder wrapped onto the next row
            elif seg and not HINT.search(seg):
                parts.append(seg)
    return " · ".join(parts)[:200]


def screen_questions(text):
    """Claude Code's question wizard read from the screen, for when the transcript doesn't have it yet.
    The tab strip ("←  ☐ Color  ☐ Fruit  ✔ Submit  →") names every part; only the part on screen shows its
    options. Returns AskUserQuestion-shaped data, or None when no wizard is on screen."""
    strip = next((l for l in (text or "").split("\n") if re.search(r"←.*[☐☒✔].*→", l)), "")
    m = screen_menu(text)
    if not m:
        return None
    labels = [o for o in m["options"] if not re.match(r"^(\[.\]\s*)?Type something\.?$", o) and o != "Chat about this"]
    multi = any(re.match(r"^\[.\]\s", o) for o in labels)
    cur = {"question": m["question"], "multi": multi,
           "options": [{"label": re.sub(r"^\[.\]\s*", "", o), "description": ""} for o in labels]}
    if not strip:
        return [cur] if "Chat about this" in (text or "") else None
    heads = re.findall(r"([☐☒])\s+(.+?)(?=\s{2,}[☐☒✔]|\s+→|$)", strip.split("←", 1)[1])
    if len(heads) <= 1:
        return [cur]
    at = next((i for i, (mark, _) in enumerate(heads) if mark == "☐"), 0)  # parts are answered in order
    return [cur if i == at else {"question": h.strip(), "multi": False, "options": []} for i, (_, h) in enumerate(heads)]


def other_tabs(claimed_ttys, tab_titles, show_idle=lambda tty: False):
    """Tabs not owned by a Claude Code session, as session-like dicts."""
    fg = _foreground()
    claimed_pids = {int(t[4:]) for t in claimed_ttys if str(t).startswith("win:") and t[4:].isdigit()}
    found = []
    for tty, procs in fg.items():
        if tty in claimed_ttys or tty not in tab_titles or any(p[0] in claimed_pids for p in procs):
            continue
        if any(_prog(a) == "tmux" for _, _, _, a in procs):
            continue  # a terminal tab showing tmux: its panes are listed themselves
        claude = next(((pid, ppid, cpu, a) for pid, ppid, cpu, a in procs if _prog(a) == "claude"), None)
        if claude:
            # Claude Code before its session file exists: starting up, or waiting on a question that comes
            # first (folder trust, login). Listed so that question can be answered from the app.
            found.append((tty, claude, 0.0))
            continue
        progs = [(pid, ppid, cpu, args) for pid, ppid, cpu, args in procs if _prog(args) not in SHELLS]
        if not progs:
            if not show_idle(tty):
                continue
            progs = procs
        pids = {p[0] for p in progs}
        main = next((p for p in progs if p[1] not in pids), progs[0])  # top of the foreground job
        # an agent started through a wrapper or alias (`headroom wrap codex`, `npx`, a script) is the agent's chat
        main = next((p for p in progs if agent_prog(p[0], p[3]) in KNOWN), main)
        found.append((tty, main, sum(p[2] for p in progs)))
    cwds = _cwds([m[0] for _, m, _ in found])
    out = []
    for tty, (pid, ppid, cpu, args), cpu_sum in found:
        prog = agent_prog(pid, args)
        # a plain command running in a shell tab is still a "Shell" chat; known agents get their own identity
        agent, label, level = KNOWN.get(prog, ("shell", terminal_label(), 0))  # "Terminal" / "PowerShell"
        starting = prog == "claude"
        if starting:
            agent, label, level = "claude-code", "Claude Code", 0
        cwd = cwds.get(pid, HOME)
        started = _start_time(pid)
        running = prog not in SHELLS
        repl = repl_kind(args) if agent == "shell" and running else ""
        # agent TUIs and interactive prompts sit idle waiting for you: busy = using CPU
        busy = (cpu_sum > 3) if agent != "shell" or repl else running
        d = {"pid": pid, "session_id": tab_id(tty, _TAB_ROOT.get(tty, pid)), "name": label, "cwd": cwd.replace(HOME, "~", 1),
             "raw_status": "busy" if busy else "idle", "since": started, "started": started, "tty": tty,
             "tab_title": _title(tab_titles.get(tty, ""), label, prog, cwd),
             "agent": agent, "agent_label": label, "level": level, "program": prog, "command": args[:200],
             "last_prompt": "", "last_reply": "", "last_tool": f"running {prog}" if running and agent == "shell" else "", "claude_ts": [], "last_prompt_ts": 0,
             "last_activity": started, "pending_tool": None, "choices": [], "background_job": False}
        if repl:  # an interactive prompt: idle while it waits for you
            d.update(repl=repl, last_tool=f"{repl} running" if busy else f"{repl} prompt")
        if starting:
            d.update(starting=True, raw_status="idle", last_tool="starting", tab_title=_title(tab_titles.get(tty, ""), "Claude Code", "claude", cwd))
        if agent != "shell":  # any agent's menu on screen becomes buttons in the chat
            menu = screen_menu(screen_text(tty, lines=60, max_age=1.0))
            if menu:
                d["pending_tool"] = {"name": "menu", "brief": menu["question"], "screen_menu": menu}
                d["raw_status"] = "idle"
        if agent == "shell":
            if running:
                d["last_cmd"] = (_last_typed(screen_text(tty, lines=200, which="history", max_age=5.0)) or args)[:200]
            else:
                lc = last_command(tty)
                if lc:
                    d["last_cmd"] = lc["cmd"]
                    d["last_out"] = next((l for l in reversed(lc["out"].splitlines()) if l.strip()), "")[:200]
        if agent == "codex":
            path = codex_rollout(cwd, started)
            if path:
                c = codex_parse(path)
                d.update(last_prompt=c["last_prompt"], last_reply=c["last_reply"], last_tool=c["last_tool"],
                         claude_ts=c["reply_ts"], last_prompt_ts=c["last_prompt_ts"], last_activity=c["last_activity"],
                         raw_status="busy" if c["working"] else "idle", transcript=path)
                d["since"] = c["last_activity"]
        out.append(d)
    return out


def conversation(d, limit=120):
    """Turns for a non-Claude tab: the agent's transcript (level 1), or for a shell its commands rebuilt
    from the scrollback (each command as a message, its output as the reply), plus a live screen while a
    program runs. Falls back to the plain screen when the prompt can't be recognised."""
    if d.get("transcript"):
        return codex_parse(d["transcript"])["turns"][-limit:]
    running = d.get("program") not in SHELLS
    blocks = parse_shell(screen_text(d["tty"], lines=600, which="history")) if not running else []
    if running:
        # the command that started the program, then what it shows now (works for top, vim, dev servers)
        prev = parse_shell(screen_text(d["tty"], lines=600, which="history") + "\n" + "❯")[-6:]
        turns = []
        for b in prev[:-1]:
            turns += [{"role": "cmd", "text": b["cmd"], "ctx": b["ctx"], "ts": ""}, {"role": "out", "text": b["out"], "ts": ""}]
        hist = screen_text(d["tty"], lines=600, which="history")
        turns.append({"role": "cmd", "text": _last_typed(hist) or d.get("command", ""), "ctx": "", "ts": ""})
        turns.append({"role": "live", "text": screen_text(d["tty"]) or "", "program": d.get("program"), "ts": ""})
        return turns
    if not blocks:
        text = screen_text(d["tty"])
        return [{"role": "screen", "text": text or "(nothing on screen yet)", "ts": ""}]
    turns = []
    for b in blocks:
        if b.get("cleared"):
            turns.append({"role": "event", "text": "Screen cleared", "ts": ""})
            continue
        turns.append({"role": "cmd", "text": b["cmd"], "ctx": b["ctx"], "ts": ""})
        if b["out"]:
            turns.append({"role": "out", "text": b["out"], "ts": ""})
    turns = turns[-limit:]
    # the prompt waiting for input now: its context line (two-line prompts) goes above the app's command box
    lines = [l for l in screen_text(d["tty"], lines=600, which="history").split("\n")]
    while lines and not lines[-1].strip():
        lines.pop()
    ctx = lines[-2].strip() if len(lines) >= 2 and len(lines[-1].strip()) <= 2 else ""
    turns.append({"role": "prompt", "text": lines[-1].strip() if lines else "", "ctx": ctx, "ts": ""})
    return turns


def _last_typed(text):
    """The most recent command line typed at a prompt (for a tab whose program is still running)."""
    pat = re.compile(rf"(?:^|\s)[{re.escape(PROMPT_CHARS)}] (\S.*)$")
    for ln in reversed(text.split("\n")):
        m = pat.search(ln)
        if m:
            return m.group(1).strip()
    return ""


def last_command(tty):
    """The last command run in a shell tab, for the chat list preview (scrollback cached 5 s)."""
    blocks = parse_shell(screen_text(tty, lines=200, which="history", max_age=5.0))
    return blocks[-1] if blocks and not blocks[-1].get("cleared") else None


def info(d):
    res = {"agent": d.get("agent_label"), "level": d.get("level"), "program": d.get("program"), "command": d.get("command")}
    if d.get("transcript"):
        c = codex_parse(d["transcript"])
        res.update(context_tokens=c["context_tokens"], context_window=c["context_window"], model=c["model"],
                   your_messages=sum(1 for t in c["turns"] if t["role"] == "you"),
                   claude_messages=sum(1 for t in c["turns"] if t["role"] == "agent"),
                   tool_steps=sum(1 for t in c["turns"] if t["role"] == "tool"),
                   transcript_bytes=os.path.getsize(d["transcript"]))
    return res


DEFAULT_AGENTS = [  # what New chat offers when nothing is detected (and the order agents are offered in)
    {"id": "claude-code", "name": "Claude Code", "command": "claude"},
    {"id": "codex", "name": "Codex", "command": "codex"},
    {"id": "gemini", "name": "Gemini", "command": "gemini"},
    {"id": "shell", "name": "Terminal", "command": ""},
]
# Agent CLIs New chat can offer, in default order: (id, name, command). Only those installed are shown.
AGENT_CANDIDATES = [("claude-code", "Claude Code", "claude"), ("codex", "Codex", "codex"), ("gemini", "Gemini", "gemini"),
                    ("cursor", "Cursor", "cursor-agent"), ("antigravity", "Antigravity", "agy"), ("copilot", "Copilot", "copilot"),
                    ("opencode", "OpenCode", "opencode"), ("qwen", "Qwen Code", "qwen"), ("amp", "Amp", "amp"),
                    ("crush", "Crush", "crush"), ("goose", "Goose", "goose"), ("grok", "Grok", "grok"), ("kiro", "Kiro", "kiro-cli"),
                    ("droid", "Droid", "droid"), ("auggie", "Augment", "auggie"), ("kimi", "Kimi", "kimi"), ("aider", "Aider", "aider")]
NEW_CHAT_MAX = 5  # choices in New chat, the terminal included (it's always last)


def terminal_label():
    """What people call the plain terminal on this platform."""
    return "PowerShell" if os.name == "nt" else "Terminal"


def _search_path():
    """PATH plus the usual places agent CLIs install to (a background service starts with a minimal PATH)."""
    extra = [f"{HOME}/.local/bin", "/opt/homebrew/bin", "/usr/local/bin", f"{HOME}/.npm-global/bin", f"{HOME}/.bun/bin",
             f"{HOME}/.cargo/bin", f"{HOME}/.volta/bin", f"{HOME}/bin", f"{HOME}/.grok/bin"]
    if os.name == "nt":
        extra = [os.path.join(os.environ.get("APPDATA", ""), "npm"), os.path.join(os.environ.get("LOCALAPPDATA", ""), "Programs"),
                 os.path.join(os.environ.get("LOCALAPPDATA", ""), "Microsoft", "WinGet", "Links"),
                 os.path.join(os.environ.get("USERPROFILE", HOME), ".local", "bin"), os.path.join(os.environ.get("USERPROFILE", HOME), ".bun", "bin")]
    nvm = sorted(glob.glob(f"{HOME}/.nvm/versions/node/*/bin"))[-1:]  # the newest nvm node
    return os.pathsep.join([os.environ.get("PATH", "")] + extra + nvm)


_installed_cache = {"t": 0.0, "v": {}}


def installed(commands):
    """{command: True/False}: is each program on this computer (cached for a minute)?"""
    import shutil
    if time.time() - _installed_cache["t"] > 60:
        _installed_cache.update(t=time.time(), v={})
    path, out = _search_path(), {}
    for c in commands:
        if c not in _installed_cache["v"]:
            _installed_cache["v"][c] = bool(shutil.which(c, path=path))
        out[c] = _installed_cache["v"][c]
    return out


def new_chat_agents(configured=None, recent=(), limit=NEW_CHAT_MAX):
    """The choices New chat offers: agents installed here (config "agents" can set their launch commands or add
    your own), the ones you used recently first, at most NEW_CHAT_MAX with the terminal last."""
    by_id = {i: {"id": i, "name": n, "command": c} for i, n, c in AGENT_CANDIDATES}
    order = [i for i, _, _ in AGENT_CANDIDATES]
    for a in configured or []:  # your launch command (e.g. a wrapper) or an agent of your own
        a = {**a, "id": a.get("id") or re.sub(r"[^a-z0-9]+", "-", str(a.get("name", "")).lower()).strip("-")}
        if a["id"] in ("shell", "terminal", "powershell", "") or not a.get("command"):
            continue  # the terminal is always added last, with this platform's name
        by_id[a["id"]] = {**by_id.get(a["id"], {}), **{k: a[k] for k in ("id", "name", "command") if a.get(k)}}
        if a["id"] not in order:
            order.insert(0, a["id"])  # an agent of your own comes first
    prog = lambda a: (a.get("command") or "").split()[0] if (a.get("command") or "").split() else ""
    have = installed({prog(a) for a in by_id.values() if prog(a)})
    mine = {a.get("id") for a in configured or [] if a.get("id")} | \
        {re.sub(r"[^a-z0-9]+", "-", str(a.get("name", "")).lower()).strip("-") for a in configured or [] if not a.get("id")}
    # agents in your config are your choice: always offered (their command may be a shell function or cmdlet)
    found = [i for i in order if i in mine or have.get(prog(by_id[i]))]
    rank = {aid: n for n, aid in enumerate(dict.fromkeys(recent))}
    found.sort(key=lambda i: (rank.get(i, len(rank)), order.index(i)))
    picked = [by_id[i] for i in (found[:limit - 1] if limit else found)]
    return picked + [{"id": "shell", "name": terminal_label(), "command": ""}]
