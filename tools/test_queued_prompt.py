"""A message typed into a busy Claude Code chat shows in the conversation (it's logged as a queued_command attachment).
Run: python tools/test_queued_prompt.py"""
import json, os, sys, tempfile

sys.argv = ["x", "7789"]
sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
import server  # noqa: E402

SID = "11111111-2222-4333-8444-555555555555"
tmp = tempfile.mkdtemp()
os.makedirs(f"{tmp}/-demo")
server.PROJ_DIR = tmp


def write(entries):
    with open(f"{tmp}/-demo/{SID}.jsonl", "w") as f:
        f.write("\n".join(json.dumps(e) for e in entries) + "\n")
    server._conv_cache.clear()
    return server._conversation_uncached(SID)


def user(text, ts):
    return {"type": "user", "timestamp": ts, "message": {"role": "user", "content": text}}


def queued(text, ts, kind="human", mode="prompt"):
    return {"type": "attachment", "timestamp": ts, "attachment": {
        "type": "queued_command", "prompt": text, "commandMode": mode, "origin": {"kind": kind}, "humanTurn": kind == "human"}}


def claude(text, ts):
    return {"type": "assistant", "timestamp": ts, "message": {"role": "assistant", "content": [{"type": "text", "text": text}]}}


# absorbed mid-turn: only the attachment holds the message
turns = write([user("Run the tests", "2026-01-01T00:00:00Z"), queued("Reply with exactly: QUEUED-OK", "2026-01-01T00:00:05Z"),
               claude("QUEUED-OK", "2026-01-01T00:00:09Z")])
assert [(t["role"], t["text"]) for t in turns] == [
    ("you", "Run the tests"), ("you", "Reply with exactly: QUEUED-OK"), ("claude", "QUEUED-OK")], turns

# delivered later as its own message too: shown once
turns = write([queued("And the docs", "2026-01-01T00:00:05Z"), user("And the docs", "2026-01-01T00:00:20Z")])
assert [t["text"] for t in turns if t["role"] == "you"] == ["And the docs"], turns

# not typed by a person (task notifications and the like): not shown as yours
turns = write([queued("<task-notification>done</task-notification>", "2026-01-01T00:00:05Z", kind="task")])
assert not [t for t in turns if t["role"] == "you"], turns

print("queued messages in the conversation: ok")
