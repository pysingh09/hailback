"""Agent CLIs are recognised from the process list the same way on macOS, Linux and Windows.
Run: python tools/test_agent_names.py   (CI runs it on all three)"""
import os, subprocess, sys

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
import providers as P  # noqa: E402

WIN = os.name == "nt"
cases = {  # command line -> program name
    "codex": "codex",
    "/opt/homebrew/bin/codex --config x": "codex",
    "gemini": "gemini",
    "/opt/homebrew/bin/node /opt/homebrew/bin/gemini": "gemini",
    "python3 /x/aider --model y": "aider",
    "cursor-agent": "cursor-agent",                      # Cursor CLI (bash launcher does exec -a "$0")
    "agy": "agy",
    "copilot --banner": "copilot",
    "opencode": "opencode",
    "qwen": "qwen",
    "node /usr/lib/node_modules/@github/copilot/index.js": "copilot",
    "node /usr/lib/node_modules/@qwen-code/qwen-code/cli.js": "qwen",
    "node /opt/cursor-agent/versions/2026.12.02/index.js": "cursor-agent",
}
if WIN:
    cases.update({
        r'"C:\Program Files\nodejs\node.exe" C:\Users\u\AppData\Roaming\npm\node_modules\@openai\codex\bin\codex.js': "codex",
        r'node C:\Users\u\AppData\Roaming\npm\node_modules\@google\gemini-cli\dist\index.js': "gemini",
        r'"C:\Users\u\AppData\Local\cursor-agent\node.exe" C:\Users\u\AppData\Local\cursor-agent\versions\2026.12.02\index.js': "cursor-agent",
        r'C:\Users\u\AppData\Local\Programs\agy\agy.exe': "agy",
        r'"C:\Program Files\PowerShell\7\pwsh.exe" -NoLogo': "pwsh",
        r'C:\Windows\system32\PING.EXE -t 127.0.0.1': "ping",
    })
bad = {a: (P._prog(a), want) for a, want in cases.items() if P._prog(a) != want}
assert not bad, bad
for prog in set(cases.values()) - {"pwsh", "ping", "claude"}:
    assert prog in P.KNOWN, prog

# `agent` is both Cursor's CLI and Grok's: told apart by the program file
me = os.getpid()
assert P._exe_path(me), "can't read this process's program file"
real = P._exe_path(me)
P.AMBIGUOUS["agent"] = [(os.path.basename(real).lower()[:6], "cursor-agent")]
assert P.agent_prog(me, "agent") == "cursor-agent", (real, P.agent_prog(me, "agent"))
assert P.agent_prog(me, "agent --model x") == "cursor-agent"
P.AMBIGUOUS["agent"] = [("no-such-dir", "grok")]
assert P.agent_prog(me, "agent") == "agent"

# config "agent_programs"
P.add_known({"my-agent.exe": "My agent", "bad name;rm": "x"})
assert P.KNOWN["my-agent"] == ("my-agent", "My agent", 0) and "bad name;rm" not in P.KNOWN
print(f"agent names: ok ({len(cases)} command lines, {'Windows' if WIN else sys.platform})")

if not WIN and sys.platform == "darwin":  # a renamed process (exec -a) keeps its real program file
    p = subprocess.Popen(["bash", "-c", "exec -a agent sleep 5"])
    import time; time.sleep(0.3)
    assert P._exe_path(p.pid).endswith("sleep"), P._exe_path(p.pid)
    p.kill()
    print("exec -a: program file still found")

# menus drawn by other agents become buttons (screens captured from the real programs)
AGY = """Accessing workspace:

~/projects/demo

Do you trust the contents of this project?

Antigravity CLI requires permission to read, edit, and execute files here.

  Yes, I trust this folder
> No, exit

  ↑/↓ Navigate · enter Confirm
                                                                                   auto · Gemini · high"""
GROK = """                                                  Grok Build

                                            Choose a sign-in method

                               Sign in with Cursor
                               For Cursor and unified accounts, and work SSO

                             ▶ Sign in with Grok last used
                               For Grok and unified accounts

                               Use a Cursor or xAI API key
                               Billed to the account that owns the key

    Select ↑/↓ | Continue Enter | Continue signed out Esc | Quit Ctrl+q"""
CODEX_IDLE = """╭──────────────────────────────╮
│ >_ OpenAI Codex              │
╰──────────────────────────────╯
› Summarize recent commits
  default · ~/projects/demo"""
m = P.screen_menu(AGY)
assert m == {"question": "Do you trust the contents of this project?", "options": ["Yes, I trust this folder", "No, exit"],
             "selected": 1}, m
m = P.screen_menu(GROK)
assert m["options"] == ["Sign in with Cursor", "Sign in with Grok last used", "Use a Cursor or xAI API key"], m
assert m["selected"] == 1 and "sign-in method" in m["question"], m
assert P.screen_menu(CODEX_IDLE) is None
assert P.screen_menu("~/demo\n> ls\nfile.txt\n> ") is None  # a plain prompt is not a menu
CLAUDE = """ Do you want to proceed?
 ❯ 1. Yes
   2. Yes, and don't ask again for rm commands in /x
   3. No, and tell Claude what to do differently (esc)

 Esc to cancel · Tab to amend"""
MODEL = """ Select model

   1. Default (recommended)  Opus for complex tasks
 ❯ 2. Sonnet                 Fast everyday model
     Good for most coding
   3. Haiku                  Fastest

 Enter to confirm · Esc to exit"""
assert P.screen_menu(CLAUDE)["options"][0] == "Yes" and len(P.screen_menu(CLAUDE)["options"]) == 3
assert P.screen_menu(MODEL)["options"] == ["Default (recommended) · Opus for complex tasks", "Sonnet · Fast everyday model",
                                         "Haiku · Fastest"] and P.screen_menu(MODEL)["selected"] == 1
print("menus (Claude Code, Antigravity, Grok/Cursor): ok")

# interactive prompts (issue #13): idle while waiting, typed line by line
repls = {"python3": "Python", "python3.12": "Python", "python3 -i app.py": "Python", "ipython": "IPython",
         "node": "Node.js", "psql -h db -U app shop": "PostgreSQL", "mysql -u root": "MySQL", "sqlite3 test.db": "SQLite",
         "sqlplus scott@orcl": "Oracle SQL*Plus", "sql admin@db": "Oracle SQLcl", "mongosh": "MongoDB", "redis-cli": "Redis",
         "python manage.py shell": "Django shell", "python3 manage.py dbshell": "Django shell",
         "bin/rails c": "Rails console", "irb": "Ruby (irb)", "R": "R",
         "python3 app.py": "", "python -m http.server": "", "node server.js": "", "python -c 'print(1)'": "", "ls -la": ""}
if WIN:
    repls.update({r'"C:\Python313\python.exe"': "Python", r'C:\pg\bin\psql.exe -U app': "PostgreSQL",
                  r'"C:\Python313\python.exe" C:\app\main.py': ""})
bad = {a: (P.repl_kind(a), want) for a, want in repls.items() if P.repl_kind(a) != want}
assert not bad, bad
import server  # noqa: E402
py = {"repl": "Python"}
assert server.repl_lines(py, "x = 1") is None
assert server.repl_lines(py, "def f(x):\n    y = x\n\n    return y\nprint(f(2))\nfor i in range(2):\n    print(i)") == \
    ["def f(x):", "    y = x", "    return y", "", "print(f(2))", "for i in range(2):", "    print(i)", ""]
assert server.repl_lines(py, "if a:\n    b()\nelse:\n    c()") == ["if a:", "    b()", "else:", "    c()", ""]
assert server.repl_lines({"repl": "SQLite"}, "select 1\n\nfrom t;") == ["select 1", "", "from t;"]
assert server.repl_lines({}, "a\nb") is None
print(f"interactive prompts: ok ({len(repls)} command lines)")

# Codex pickers (issue #15) and agents' status lines (issue #16)
CODEX_PERMS = """  Update Model Permissions


  1. Ask for approval
  2. Approve for me
› 3. Full Access (current)
  4. Read Only

  enter select · esc back"""
m = P.screen_menu(CODEX_PERMS)
assert m == {"question": "Update Model Permissions", "options": ["Ask for approval", "Approve for me", "Full Access (current)",
             "Read Only"], "selected": 2}, m
assert server._picker_command({"agent": "codex"}, "/permissions") and server._picker_command({"agent": "codex"}, "/model")
assert not server._picker_command({"agent": "codex"}, "/permissions read-only")  # with an argument it's set directly
assert not server._picker_command({"agent": "codex"}, "/status") and not server._picker_command({"agent": "claude-code"}, "/model")
import commands  # noqa: E402
assert "permissions" in [c["name"] for c in commands.list_commands("codex", "")["commands"]]
lines = {
    "› Ask Codex to do anything\n\n  gpt-5.6 default · ~/projects/demo\n  ← for agents · ? for shortcuts      ⚠ 1 warning · f2 to view":
        "gpt-5.6 default · ~/projects/demo · ⚠ 1 warning",
    "› long message that\n  wraps\n\n  gpt-5.6 default · ~/projects/very/\n  long/folder": "gpt-5.6 default · ~/projects/very/long/folder",
    "─────\n❯\n─────\n  ⏵⏵ auto mode on": "⏵⏵ auto mode on",
    "────\n❯ fix it\n────\n  ⏵⏵ accept edits on (shift+tab to cycle)\n  Opus · ctx 41% · main": "⏵⏵ accept edits on · Opus · ctx 41% · main",
    "~/demo\n❯ ls\nfile.txt\n❯": "",
}
bad = {k: P.status_line(k) for k, want in lines.items() if P.status_line(k) != want}
assert not bad, bad
print("Codex pickers and status lines: ok")

# New chat offers installed agents only, at most 5 with the terminal last (issue #27)
P.installed = lambda cmds: {c: c in {"claude", "codex", "cursor-agent", "agy", "opencode", "my-wrap", "copilot"} for c in cmds}
lst = P.new_chat_agents()
assert [a["id"] for a in lst] == ["claude-code", "codex", "cursor", "antigravity", "shell"], lst
assert lst[-1]["name"] == ("PowerShell" if WIN else "Terminal") and lst[-1]["command"] == ""
lst = P.new_chat_agents(recent=["opencode", "codex", "opencode"])          # recently used first
assert [a["id"] for a in lst][:2] == ["opencode", "codex"], lst
lst = P.new_chat_agents([{"id": "claude-code", "name": "Claude Code", "command": "my-wrap claude"},
                         {"id": "gemini", "name": "Gemini", "command": "gemini"}, {"id": "shell", "name": "Shell", "command": ""}])
assert lst[0]["command"] == "my-wrap claude" and "gemini" in [a["id"] for a in lst], lst   # configured: offered even if not found
assert len(lst) <= 5 and lst[-1]["id"] == "shell"
assert P._title("⠏ my-project", "Codex", "codex", "/x") == "my-project" and P._title("✳ fix bug", "Claude", "claude", "/x") == "fix bug"
print("New chat agent list: ok")
lst = P.new_chat_agents([{"name": "Claude Code", "command": "claude"}, {"name": "My bot", "command": "my-wrap bot"}, {"name": "Shell", "command": ""}])
assert [a["id"] for a in lst][:2] == ["my-bot", "claude-code"] and lst[-1]["id"] == "shell", lst   # old configs without ids
print("configs without ids: ok")

# Codex rollouts: newer ones write response_item messages; context Codex injects isn't shown as yours
import json as _j, tempfile as _t  # noqa: E402
_f = _t.NamedTemporaryFile("w", suffix=".jsonl", delete=False)
for rec in [{"type": "response_item", "payload": {"type": "message", "role": "user", "content": [{"type": "input_text", "text": "<environment_context>\n<cwd>/x</cwd>"}]}},
            {"type": "response_item", "payload": {"type": "message", "role": "user", "content": [{"type": "input_text", "text": "# AGENTS.md instructions for /x"}]}},
            {"type": "response_item", "payload": {"type": "message", "role": "user", "content": [{"type": "input_text", "text": "fix the bug"}]}},
            {"type": "event_msg", "payload": {"type": "user_message", "message": "fix the bug"}},
            {"type": "response_item", "payload": {"type": "message", "role": "assistant", "content": [{"type": "output_text", "text": "Done."}]}},
            {"type": "event_msg", "payload": {"type": "agent_message", "message": "Done."}}]:
    _f.write(_j.dumps(rec) + "\n")
_f.close()
_turns = P.codex_parse(_f.name)["turns"]
assert [(x["role"], x["text"]) for x in _turns] == [("you", "fix the bug"), ("agent", "Done.")], _turns
print("Codex rollouts (both formats, no duplicates, no injected context): ok")
