"""Slash commands and permission rules for the dashboard.

- list_commands(agent, cwd): what the "/" menu offers for a session. Built-in commands per agent, plus
  Claude Code custom commands (.claude/commands/**/*.md) and skills (.claude/skills/*/SKILL.md), from
  the user's folder and the session's project.
- Permission rules (Claude Code settings files): read, add and remove allow/ask/deny rules in the user,
  project and local-project settings. Claude Code notices settings files changing and applies them
  while it runs, so this works even when the computer is locked and keys can't be pressed.

kind of a command: "send" (type it in; any output appears in the chat), "menu" (opens an interactive
menu in the tab: use the screen view to drive it), "panel" (the app has its own screen for it).
"""
import glob, json, os, re, shutil, time

HOME = os.path.expanduser("~")

BUILTIN = {
    "claude-code": [
        {"name": "model", "desc": "Switch the model", "args": "[model]", "kind": "panel"},
        {"name": "permissions", "desc": "Allow, ask or deny tools", "kind": "panel"},
        {"name": "compact", "desc": "Summarise the conversation to free up context", "args": "[instructions]", "kind": "send"},
        {"name": "clear", "desc": "Start a fresh conversation", "kind": "send"},
        {"name": "context", "desc": "Show what is using the context window", "kind": "send"},
        {"name": "cost", "desc": "Show token usage for this session", "kind": "send"},
        {"name": "usage", "desc": "Show plan usage limits", "kind": "menu"},
        {"name": "status", "desc": "Version, model, account and connectivity", "kind": "menu"},
        {"name": "memory", "desc": "Edit CLAUDE.md memory files", "kind": "menu"},
        {"name": "config", "desc": "Open settings", "kind": "menu"},
        {"name": "mcp", "desc": "Manage MCP servers", "kind": "menu"},
        {"name": "agents", "desc": "Manage subagents", "kind": "menu"},
        {"name": "hooks", "desc": "Manage hooks", "kind": "menu"},
        {"name": "plugin", "desc": "Manage plugins", "kind": "menu"},
        {"name": "resume", "desc": "Resume an earlier conversation", "kind": "menu"},
        {"name": "rewind", "desc": "Go back to an earlier point in the conversation", "kind": "menu"},
        {"name": "add-dir", "desc": "Add another working folder", "args": "<path>", "kind": "send"},
        {"name": "init", "desc": "Create a CLAUDE.md for this project", "kind": "send"},
        {"name": "review", "desc": "Review a pull request", "args": "[pr]", "kind": "send"},
        {"name": "security-review", "desc": "Security review of pending changes", "kind": "send"},
        {"name": "export", "desc": "Export the conversation", "kind": "menu"},
        {"name": "todos", "desc": "Show the current to-do list", "kind": "send"},
        {"name": "doctor", "desc": "Check the installation", "kind": "menu"},
        {"name": "help", "desc": "List commands", "kind": "menu"},
        {"name": "release-notes", "desc": "What's new", "kind": "menu"},
        {"name": "login", "desc": "Sign in", "kind": "menu"},
        {"name": "logout", "desc": "Sign out", "kind": "menu"},
    ],
    "codex": [  # Codex CLI 0.174 (codex-rs/tui/src/slash_command.rs); pickers are "menu": they show as buttons
        {"name": "model", "desc": "Choose the model and reasoning effort", "kind": "menu"},
        {"name": "permissions", "desc": "Choose what Codex is allowed to do", "kind": "menu"},
        {"name": "status", "desc": "Session configuration and token usage", "kind": "send"},
        {"name": "usage", "desc": "Account usage, or use a usage limit reset", "kind": "menu"},
        {"name": "review", "desc": "Review your current changes and find issues", "kind": "menu"},
        {"name": "plan", "desc": "Switch to Plan mode", "kind": "send"},
        {"name": "goal", "desc": "Set or view the goal for a long-running task", "args": "[goal]", "kind": "send"},
        {"name": "compact", "desc": "Summarise the conversation to free up context", "kind": "send"},
        {"name": "recap", "desc": "Summarise the conversation now", "kind": "send"},
        {"name": "new", "desc": "Start a new chat", "kind": "send"},
        {"name": "clear", "desc": "Clear the terminal and start a new chat", "kind": "send"},
        {"name": "resume", "desc": "Resume a saved chat", "kind": "menu"},
        {"name": "fork", "desc": "Fork the current chat", "kind": "send"},
        {"name": "side", "desc": "Start a side conversation", "args": "[message]", "kind": "send"},
        {"name": "rename", "desc": "Rename the current thread", "args": "<name>", "kind": "send"},
        {"name": "diff", "desc": "Show the git diff (including untracked files)", "kind": "send"},
        {"name": "mention", "desc": "Mention a file", "kind": "menu"},
        {"name": "init", "desc": "Create an AGENTS.md with instructions for Codex", "kind": "send"},
        {"name": "skills", "desc": "Use skills for specific tasks", "kind": "menu"},
        {"name": "agents", "desc": "Open the agent command center", "kind": "menu"},
        {"name": "mcp", "desc": "List MCP tools", "kind": "send"},
        {"name": "apps", "desc": "Manage apps", "kind": "menu"},
        {"name": "plugins", "desc": "Browse plugins", "kind": "menu"},
        {"name": "hooks", "desc": "View and manage lifecycle hooks", "kind": "menu"},
        {"name": "memories", "desc": "Configure memory use and generation", "kind": "menu"},
        {"name": "experimental", "desc": "Toggle experimental features", "kind": "menu"},
        {"name": "config", "desc": "Configure Codex preferences", "kind": "menu"},
        {"name": "statusline", "desc": "Choose what the status line shows", "kind": "menu"},
        {"name": "title", "desc": "Choose what the terminal title shows", "kind": "menu"},
        {"name": "theme", "desc": "Choose a syntax highlighting theme", "kind": "menu"},
        {"name": "cd", "desc": "Change the working folder", "args": "<folder>", "kind": "send"},
        {"name": "pwd", "desc": "Show the working folder", "kind": "send"},
        {"name": "ps", "desc": "List background terminals", "kind": "send"},
        {"name": "stop", "desc": "Stop all background terminals", "kind": "send"},
        {"name": "copy", "desc": "Copy the last response", "kind": "send"},
        {"name": "export", "desc": "Export the conversation as markdown", "kind": "send"},
        {"name": "warnings", "desc": "View warnings and diagnostic details", "kind": "send"},
        {"name": "feedback", "desc": "Send logs to the maintainers", "kind": "menu"},
        {"name": "logout", "desc": "Log out of Codex", "kind": "send"},
        {"name": "quit", "desc": "Exit Codex", "kind": "send"},
    ],
}

MODELS = {  # shown by the /model panel; "custom" lets you type any model name
    "claude-code": [
        {"id": "default", "desc": "The recommended model for your plan"},
        {"id": "opus", "desc": "Best for everyday, complex tasks"},
        {"id": "fable", "desc": "Most capable, for the hardest and longest tasks"},
        {"id": "sonnet", "desc": "Fast and capable, for everyday work"},
        {"id": "haiku", "desc": "Fastest, for simple tasks"},
        {"id": "opusplan", "desc": "Opus while planning, Sonnet while doing"},
    ],
}


def _frontmatter(path):
    try:
        text = open(path, encoding="utf-8", errors="replace").read(4000)
    except Exception:
        return {}, ""
    meta, body = {}, text
    m = re.match(r"^---\s*\n(.*?)\n---\s*\n?(.*)$", text, re.S)
    if m:
        key = None
        for line in m.group(1).splitlines():
            k, sep, v = line.partition(":")
            if sep and k.strip() and not line[:1].isspace():
                key, v = k.strip().lower(), v.strip()
                meta[key] = "" if v in (">", "|", ">-", "|-") else v.strip("'\"")
            elif key and line[:1].isspace() and line.strip():  # folded / multi-line value
                meta[key] = (meta[key] + " " + line.strip()).strip()
        body = m.group(2)
    first = next((l.strip("# ").strip() for l in body.splitlines() if l.strip()), "")
    return meta, first


def _custom_commands(base, where):
    out = []
    root = os.path.join(base, ".claude", "commands")
    for path in sorted(glob.glob(os.path.join(root, "**", "*.md"), recursive=True)):
        rel = os.path.relpath(path, root)[:-3]
        name = rel.replace(os.sep, ":")
        meta, first = _frontmatter(path)
        out.append({"name": name, "desc": (meta.get("description") or first)[:140], "args": meta.get("argument-hint", ""),
                    "kind": "send", "source": where})
    return out


def _skills(base, where):
    out = []
    for path in sorted(glob.glob(os.path.join(base, ".claude", "skills", "*", "SKILL.md"))):
        meta, first = _frontmatter(path)
        if meta.get("user-invocable", "").lower() == "false":
            continue
        name = meta.get("name") or os.path.basename(os.path.dirname(path))
        out.append({"name": name, "desc": (meta.get("description") or first)[:140], "kind": "send", "source": where})
    return out


def list_commands(agent, cwd):
    cwd = os.path.expanduser(cwd or "")
    items = [dict(c, source="built-in") for c in BUILTIN.get(agent, [])]
    if agent == "claude-code":
        bases = [(HOME, "personal")]
        if cwd and os.path.isdir(cwd) and os.path.realpath(cwd) != os.path.realpath(HOME):
            bases.append((cwd, "project"))
        for base, where in bases:
            items += _custom_commands(base, where)
            items += _skills(base, where + " skill")
    if agent == "codex":  # your own prompts: ~/.codex/prompts/<name>.md, run as /prompts:<name>
        pdir = os.path.join(os.environ.get("CODEX_HOME", os.path.join(HOME, ".codex")), "prompts")
        for path in sorted(glob.glob(os.path.join(pdir, "*.md")))[:100]:
            meta, _ = _frontmatter(path)
            items.append({"name": "prompts:" + os.path.basename(path)[:-3], "desc": (meta.get("description") or "Your prompt")[:120],
                          "args": meta.get("argument-hint", ""), "kind": "send", "source": "personal"})
    seen, out = set(), []
    for c in items:  # first one wins, like Claude Code (built-in, then personal, then project)
        if c["name"] in seen:
            continue
        seen.add(c["name"])
        out.append(c)
    return {"commands": out, "models": MODELS.get(agent, [])}


# ---------- permission rules ----------
LISTS = ("allow", "ask", "deny")
RULE_RE = re.compile(r"^[A-Za-z_][\w\-]*(\(.{1,500}\))?$")
BACKUP_DIR = os.path.join(HOME, ".claude", "dashboard-backups")


def _scopes(cwd):
    cwd = os.path.expanduser(cwd or "")
    sc = [{"scope": "user", "label": "You (all projects)", "path": os.path.join(HOME, ".claude", "settings.json")}]
    if cwd and os.path.isdir(cwd) and os.path.realpath(cwd) != os.path.realpath(HOME):
        sc.append({"scope": "project", "label": "This project (shared, in git)", "path": os.path.join(cwd, ".claude", "settings.json")})
        sc.append({"scope": "local", "label": "This project (only you)", "path": os.path.join(cwd, ".claude", "settings.local.json")})
    return sc


def _load(path):
    if not os.path.exists(path):
        return {}, None
    try:
        return json.load(open(path)), None
    except Exception as e:
        return None, f"{os.path.basename(path)} isn't valid JSON ({e})"


def read_permissions(cwd):
    out = []
    for s in _scopes(cwd):
        data, err = _load(s["path"])
        perms = (data or {}).get("permissions") or {}
        out.append({**s, "exists": os.path.exists(s["path"]), "error": err,
                    **{k: [r for r in perms.get(k, []) if isinstance(r, str)] for k in LISTS},
                    "defaultMode": perms.get("defaultMode", "")})
    return {"scopes": out}


def edit_permission(cwd, scope, lst, rule, action):
    """action add|remove. Writes atomically, with a timestamped backup of the old file."""
    rule = (rule or "").strip()
    if lst not in LISTS:
        return {"ok": False, "error": "list must be allow, ask or deny"}
    if not RULE_RE.match(rule):
        return {"ok": False, "error": "a rule looks like Bash(npm run test:*), Read(./src/**), WebFetch(domain:example.com) or a tool name"}
    s = next((x for x in _scopes(cwd) if x["scope"] == scope), None)
    if not s:
        return {"ok": False, "error": "unknown settings file"}
    data, err = _load(s["path"])
    if err:
        return {"ok": False, "error": err + ". Fix it by hand first."}
    perms = data.setdefault("permissions", {})
    cur = perms.setdefault(lst, [])
    if action == "add":
        if rule in cur:
            return {"ok": True, "unchanged": True, **read_permissions(cwd)}
        for other in LISTS:  # a rule lives in one list: moving it to "allow" takes it out of "deny"
            if other != lst and rule in perms.get(other, []):
                perms[other].remove(rule)
        cur.append(rule)
    elif action == "remove":
        if rule not in cur:
            return {"ok": False, "error": "that rule isn't there any more"}
        cur.remove(rule)
    else:
        return {"ok": False, "error": "unknown action"}
    for k in LISTS:
        if k in perms and not perms[k]:
            del perms[k]
    if os.path.exists(s["path"]):
        os.makedirs(BACKUP_DIR, exist_ok=True)
        shutil.copy2(s["path"], os.path.join(BACKUP_DIR, f"{scope}-{os.path.basename(s['path'])}.{int(time.time())}"))
    os.makedirs(os.path.dirname(s["path"]), exist_ok=True)
    tmp = s["path"] + ".dash-tmp"
    with open(tmp, "w") as f:
        json.dump(data, f, indent=2)
        f.write("\n")
    os.replace(tmp, s["path"])
    return {"ok": True, **read_permissions(cwd)}
