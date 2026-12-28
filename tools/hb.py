#!/usr/bin/env python3
"""Lets the main chat (or you, in a terminal) work with the other Hailback chats on this computer.

  hb.py chats                       every open chat: id, state, name, folder, how it ended
  hb.py read <id> [messages]        the last messages of a chat, open or old (default 12)
  hb.py send <id> <message>         type a message into a chat (queued if it's working)
  hb.py new <folder> <message>      start a Claude chat in a folder with this first message; prints its id
  hb.py wait <id> [minutes]         return when the chat finishes, asks something or needs an approval (default 60)
  hb.py end <id>                    end a chat
  hb.py search <words>              find an exact word or phrase in all chats, old ones too

<id> = the first 8 characters are enough. An approval is never given from here: only the user does that. Stdlib only.
Every text sent with send or new is also written to ~/.config/hailback/sent.jsonl, on this computer only: in the other
chat it looks as if the user typed it, and the list tells the two apart."""
import json, os, sys, time, urllib.error, urllib.parse, urllib.request
MAIN = os.environ.get("HAILBACK_MAIN") or os.path.expanduser("~/.config/hailback/main-chat.json")
INDEX = os.path.expanduser("~/.cache/hailback/search")
SENT = os.path.expanduser("~/.config/hailback/sent.jsonl")


def main_chat():
    try:
        with open(MAIN, encoding="utf-8") as f:
            return json.load(f)
    except (OSError, ValueError):
        return {}


BASE = os.environ.get("HAILBACK_URL") or main_chat().get("url") or "http://127.0.0.1:7788"


def call(path, body=None):
    r = urllib.request.Request(BASE + path, json.dumps(body).encode() if body is not None else None,
                               {"X-Dash": "1", "Origin": BASE, "Content-Type": "application/json"})
    try:
        with urllib.request.urlopen(r, timeout=60) as f:
            return json.load(f)
    except urllib.error.HTTPError as e:
        sys.exit(f"Hailback refused: {e.code} {e.read().decode(errors='replace')[:200]}")
    except OSError as e:
        sys.exit(f"Hailback's server didn't answer: {e}")


def chats():
    return [s for s in call("/api/sessions")["sessions"] if s.get("agent") != "shell"]


def pick(ss, cid):
    hits = [s for s in ss if len(cid) >= 6 and s["session_id"].startswith(cid)]
    return hits[0] if len(hits) == 1 else None


def find(cid):
    s = pick(chats(), cid)
    if not s:
        sys.exit(f"No open chat with the id {cid}. Run: hb.py chats")
    return s


def not_me(s):
    if s["session_id"] == main_chat().get("session_id"):
        sys.exit("That is the main chat itself.")
    return s


def line(s):
    name = s.get("tab_title") or s.get("name") or "chat"
    ago = int((time.time() - (s.get("last_activity") or time.time())) / 60)
    end = " ".join((s.get("last_reply") or "").split())[-160:]
    if s.get("state") == "approval":
        end = "WAITS FOR THE USER'S APPROVAL: " + str((s.get("pending_tool") or {}).get("brief") or "see its screen")[:160]
    me = " (main chat: you)" if s["session_id"] == main_chat().get("session_id") else ""
    return f"{s['session_id'][:8]} | {s.get('state')} | {name}{me} | {s.get('cwd')} | {ago} min ago | {end}"


def read(cid, n):
    s = pick(chats(), cid)
    if s:
        turns = call(f"/api/conversation?sid={s['session_id']}&limit=80")["turns"]
        rows = [("USER" if t.get("role") == "you" else "CHAT", str(t.get("text") or "")) for t in turns]
    else:  # an old chat: from the search index
        names = [f for f in (os.listdir(INDEX) if os.path.isdir(INDEX) else []) if len(cid) >= 6 and f.startswith(cid) and f.endswith(".jsonl")]
        if len(names) != 1:
            sys.exit(f"No chat with the id {cid}")
        with open(os.path.join(INDEX, names[0]), encoding="utf-8") as f:
            rows = [("USER" if r.get("r") in ("you", "user") else "CHAT", r.get("x", "")) for r in map(json.loads, f)]
    for who, text in [r for r in rows if r[1].strip()][-n:]:
        print(f"[{who}] {text[:3000]}\n")


def wait(cid, minutes):
    sid = find(cid)["session_id"]
    end, began, seen = time.time() + minutes * 60, time.time(), False
    while time.time() < end:
        s = pick(chats(), sid)
        if not s:
            return print("That chat was ended.")
        seen = seen or s.get("state") == "working"
        # a message just sent can take a while to start
        if s.get("state") != "working" and (seen or s.get("state") == "approval" or time.time() - began > 45):
            time.sleep(2)
            s = pick(chats(), sid) or s
            if s.get("state") != "working":
                print(line(s) + "\n")
                return read(sid, 1)
        time.sleep(3)
    print(f"Still working after {minutes} minutes.")


def plain(text):
    """Only words for the chat to read: a first ! runs a shell command there, / a command of Claude Code, # writes to its memory."""
    text = text.strip()
    if not text or text[0] in "!/#" or not text[0].isprintable() or any(ord(c) < 32 and c not in "\n\t" or ord(c) == 127 for c in text):
        sys.exit("Only plain messages can be sent from here: no text that starts with !, / or #, and no control characters.")
    return text


def note(to, text):
    """Written before the text goes out: a text that can't be written down isn't sent."""
    row = {"t": round(time.time(), 3), "to": to, "from": os.environ.get("CLAUDE_CODE_SESSION_ID"), "text": text}
    try:
        os.makedirs(os.path.dirname(SENT), mode=0o700, exist_ok=True)
        with os.fdopen(os.open(SENT, os.O_WRONLY | os.O_CREAT | os.O_APPEND, 0o600), "a", encoding="utf-8") as f:
            f.write(json.dumps(row, ensure_ascii=False) + "\n")
    except OSError as e:
        sys.exit(f"Not sent: it couldn't be written to {SENT}: {e}")


def new(folder, text):
    text = plain(text)
    path = os.path.realpath(os.path.expanduser(folder))
    if not os.path.isdir(path):
        sys.exit(f"No such folder: {folder}")
    note(path, text)
    r = call("/api/new", {"path": path, "prompt": text, "agent": "claude-code", "terminal_tab": False})
    if not r.get("ok"):
        sys.exit(f"Couldn't start it: {r.get('error')}")
    for _ in range(60):
        s = next((s for s in chats() if s.get("tty") == r.get("tty") and not s.get("starting")), None)
        if s:
            return print(f"Started {s['session_id'][:8]} in {path}. Its first message is typed within some seconds.")
        time.sleep(1)
    print("Started, but it isn't listed yet. It may be asking the user to trust the folder.")


def send(cid, text):
    text = plain(text)
    s = not_me(find(cid))
    if s.get("state") == "approval":
        sys.exit("That chat waits for the user's approval first. Tell the user.")
    note(s["session_id"], text)
    if s.get("state") == "working":
        r = call("/api/queue", {"sid": s["session_id"], "action": "add", "text": text})
    else:
        r = call("/api/send", {"tty": s.get("tty"), "text": text})
    print("Sent." if r.get("ok") else f"Not sent: {r.get('error')}")


def main(a):
    cmd, rest = (a[0] if a else ""), a[1:]
    if cmd == "chats":
        print("\n".join(line(s) for s in chats()) or "No open chats.")
    elif cmd == "read" and rest:
        read(rest[0], int(rest[1]) if len(rest) > 1 else 12)
    elif cmd == "send" and len(rest) > 1:
        send(rest[0], " ".join(rest[1:]))
    elif cmd == "new" and len(rest) > 1:
        new(rest[0], " ".join(rest[1:]))
    elif cmd == "wait" and rest:
        wait(rest[0], float(rest[1]) if len(rest) > 1 else 60)
    elif cmd == "end" and rest:
        r = call("/api/end", {"sid": not_me(find(rest[0]))["session_id"]})
        print("Ended." if r.get("ok") else f"Not ended: {r.get('error')}")
    elif cmd == "search" and rest:
        for c in call("/api/search?q=" + urllib.parse.quote(" ".join(rest)))["results"][:12]:
            print(f"{c['session_id'][:8]} | {'open' if c.get('open') else 'old'} | {c.get('title')} | {c.get('cwd')} | {str(c.get('ts'))[:16]}")
            for h in c["hits"][:2]:
                print("    " + " ".join(h["snippet"].split())[:240] if isinstance(h["snippet"], str) else "    " + " ".join(h["text"].split())[:240])
    else:
        sys.exit(__doc__)


if __name__ == "__main__":
    main(sys.argv[1:])
