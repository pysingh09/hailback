"""Shell-style completion for shell chats: what Tab and zsh-autosuggestions do in a terminal.

complete(line, cwd): Tab completion of the last word. Commands in first position (PATH programs and shell
    builtins), else files and folders relative to the tab's folder (folders only after cd). After cd it also
    offers frequent folders from zoxide, if installed.
suggest(line): the newest history entry that starts with what's typed (zsh-autosuggestions' default strategy),
    from $HISTFILE, ~/.zsh_history or ~/.bash_history.
Nothing here runs the typed text; it only lists names.
"""
import os, re, shutil, subprocess, time

HOME = os.path.expanduser("~")
BUILTINS = ["cd", "echo", "export", "source", "alias", "unalias", "history", "pushd", "popd", "dirs", "exit",
            "jobs", "fg", "bg", "kill", "type", "which", "unset", "set", "eval", "exec", "printf", "read", "test",
            "time", "ulimit", "umask", "wait", "z", "zi"]
DIR_ONLY = {"cd", "pushd", "z", "rmdir"}
SEPARATORS = ("|", "||", "&&", ";", "&", "(", "$(", "`")
MAX_ITEMS = 200

_path_cache = {"t": 0.0, "path": "", "names": []}
_hist_cache = {"path": "", "mtime": 0.0, "lines": []}


def _search_path():
    return os.environ.get("PATH", "") + ":/opt/homebrew/bin:/usr/local/bin:" + HOME + "/.local/bin"


def _programs():
    path = _search_path()
    if time.time() - _path_cache["t"] < 60 and _path_cache["path"] == path:
        return _path_cache["names"]
    names = set(BUILTINS)
    for d in path.split(":"):
        try:
            for n in os.listdir(d):
                p = os.path.join(d, n)
                if os.access(p, os.X_OK) and not os.path.isdir(p):
                    names.add(n)
        except OSError:
            pass
    _path_cache.update(t=time.time(), path=path, names=sorted(names))
    return _path_cache["names"]


def _split_last_word(line):
    """(head, word): the word being completed, honouring backslash-escaped spaces."""
    m = re.search(r"((?:\\.|[^\s\\])*)$", line)
    word = m.group(1) if m else ""
    return line[:len(line) - len(word)], word


def _unescape(w):
    return re.sub(r"\\(.)", r"\1", w)


def _escape(w):
    return re.sub(r"([\s'\"\\$`&|;()<>*?!#\[\]{}])", r"\\\1", w)


def _command_position(head):
    toks = head.split()
    return not toks or toks[-1] in SEPARATORS or head.rstrip().endswith(SEPARATORS)


def _paths(word, cwd, dirs_only):
    raw = _unescape(word)
    base, slash, part = raw.rpartition("/")
    if slash:
        shown_dir = base + "/"
        real_dir = "/" if raw.startswith("/") and not base else base
    else:
        shown_dir, real_dir = "", "."
    real_dir = os.path.expanduser(real_dir)
    if not os.path.isabs(real_dir):
        real_dir = os.path.join(cwd, real_dir)
    try:
        names = os.listdir(real_dir)
    except OSError:
        return []
    out = []
    for n in sorted(names, key=str.lower):
        if not n.startswith(part) or (n.startswith(".") and not part.startswith(".")):
            continue
        is_dir = os.path.isdir(os.path.join(real_dir, n))
        if dirs_only and not is_dir:
            continue
        out.append({"text": _escape(shown_dir + n) + ("/" if is_dir else ""), "label": n + ("/" if is_dir else ""),
                    "kind": "dir" if is_dir else "file"})
        if len(out) >= MAX_ITEMS:
            break
    return out


def _zoxide(word, cwd):
    zx = shutil.which("zoxide", path=_search_path())
    if not zx or not word or "/" in word:
        return []
    try:
        out = subprocess.run([zx, "query", "--list", "--", *_unescape(word).split()],
                             capture_output=True, text=True, timeout=1.5).stdout
    except Exception:
        return []
    items = []
    for p in out.splitlines()[:8]:
        if os.path.realpath(p) == os.path.realpath(cwd):
            continue
        shown = "~" + p[len(HOME):] if p.startswith(HOME + "/") else p
        items.append({"text": _escape(shown) + "/", "label": shown, "kind": "frequent"})
    return items


def _common(texts):
    if not texts:
        return ""
    a, b = min(texts), max(texts)
    i = 0
    while i < len(a) and i < len(b) and a[i] == b[i]:
        i += 1
    return a[:i]


def complete(line, cwd):
    cwd = os.path.expanduser(cwd or "~")
    if not os.path.isdir(cwd):
        cwd = HOME
    head, word = _split_last_word(line or "")
    toks = head.split()
    if _command_position(head) and "/" not in word and not word.startswith(("~", ".")):
        items = [{"text": n, "label": n, "kind": "command"} for n in _programs() if n.startswith(word)][:MAX_ITEMS]
    else:
        cmd = next((t for t in reversed(toks) if t not in SEPARATORS), "") if toks else ""
        cmd = toks[0] if toks and toks[0] not in SEPARATORS else cmd
        dirs_only = cmd in DIR_ONLY
        items = _paths(word, cwd, dirs_only)
        if dirs_only:  # frequent folders, like `z`; a folder already listed locally isn't repeated
            raw = _unescape(word)
            base = os.path.dirname(raw) if "/" in raw else ""
            local_dir = os.path.join(cwd, os.path.expanduser(base)) if base else cwd
            have = {os.path.realpath(os.path.join(local_dir, i["label"].rstrip("/"))) for i in items}
            items += [z for z in _zoxide(word, cwd) if os.path.realpath(os.path.expanduser(z["label"])) not in have]
    # Only names that start with the typed word may be filled in; frequent folders are offered as a list.
    texts = [i["text"] for i in items if i["kind"] != "frequent"]
    common = _common(texts) if texts else ""
    return {"head": head, "word": word, "items": items, "common": common if common.startswith(word) else word}


def _history_lines():
    path = os.environ.get("HISTFILE") or next((p for p in (f"{HOME}/.zsh_history", f"{HOME}/.bash_history") if os.path.exists(p)), "")
    if not path:
        return []
    try:
        mtime = os.path.getmtime(path)
    except OSError:
        return []
    if _hist_cache["path"] == path and _hist_cache["mtime"] == mtime:
        return _hist_cache["lines"]
    raw = open(path, "rb").read().decode("utf-8", "replace")
    lines, cur = [], ""
    for l in raw.split("\n"):
        l = re.sub(r"^: \d+:\d+;", "", l)  # zsh extended history
        if cur:
            l = cur + "\n" + l
            cur = ""
        if l.endswith("\\"):  # a multi-line command continues on the next line
            cur = l[:-1]
            continue
        if l.strip():
            lines.append(l)
    _hist_cache.update(path=path, mtime=mtime, lines=lines[-20000:])
    return _hist_cache["lines"]


def suggest(line, extra=()):
    """Rest of the newest history entry that starts with `line` (or "")."""
    if not line or not line.strip():
        return ""
    for h in list(extra)[::-1] + _history_lines()[::-1]:
        if h.startswith(line) and len(h) > len(line) and "\n" not in h:
            return h[len(line):]
    return ""
