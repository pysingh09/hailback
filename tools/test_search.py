"""Search across chats: finds your messages and Claude's replies, skips tool output, keeps the index up to date as
transcripts grow, and survives a rewritten transcript.
Run: python tools/test_search.py   (CI: Linux, macOS, Windows)"""
import json, os, sys, tempfile

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
import search  # noqa: E402

root = tempfile.mkdtemp()
proj, idx = os.path.join(root, "projects"), os.path.join(root, "index")
os.makedirs(os.path.join(proj, "-work-app"))
SID, SID2 = "11111111-1111-1111-1111-111111111111", "22222222-2222-2222-2222-222222222222"
path = os.path.join(proj, "-work-app", SID + ".jsonl")


def entry(kind, content, ts, **kw):
    return json.dumps({"type": kind, "cwd": "/work/app", "timestamp": ts, "message": {"role": kind, "content": content}, **kw})


lines = [
    entry("user", "How do I deploy the Zebra service?", "2026-12-01T10:00:00Z"),
    entry("assistant", [{"type": "text", "text": "Run make deploy; Zebra goes live in a minute."},
                        {"type": "tool_use", "id": "t1", "name": "Bash", "input": {"command": "echo zebra-tool"}}],
          "2026-12-01T10:00:05Z"),
    entry("user", [{"type": "tool_result", "tool_use_id": "t1", "content": "zebra in tool output"}], "2026-12-01T10:00:06Z"),
    entry("user", "<command-name>/zebra</command-name>", "2026-12-01T10:00:07Z"),
    entry("user", "meta zebra", "2026-12-01T10:00:08Z", isMeta=True),
    json.dumps({"type": "ai-title", "aiTitle": "Deploying Zebra", "sessionId": SID}),
    entry("assistant", [{"type": "text", "text": 'She said "quoted words" here.'}], "2026-12-01T10:01:00Z"),
]
open(path, "w").write("\n".join(lines) + "\n")

ix = search.Index(proj, idx, skip=("<command-",))
r = ix.search("zebra")
assert len(r) == 1 and r[0]["title"] == "Deploying Zebra" and r[0]["cwd"] == "/work/app", r
roles = sorted(h["role"] for h in r[0]["hits"])
assert roles == ["claude", "you"], r[0]["hits"]                 # no tool call, tool output, command or meta line
assert "Zebra" in r[0]["hits"][0]["snippet"] and r[0]["open"] is False
assert ix.search("ZEBRA")[0]["count"] == 2                      # case doesn't matter
assert ix.search('"quoted words"')[0]["hits"][0]["role"] == "claude"   # quotes in the search
assert ix.search("z") == [] and ix.search("nothing like this") == []

# the transcript grows (and its last line is half written): only complete new lines are added
with open(path, "a") as f:
    f.write(entry("user", "Zebra again, later", "2026-12-02T09:00:00Z") + "\n" + '{"type":"user","mess')
assert ix.search("zebra")[0]["count"] == 3
assert ix.search("zebra", live={SID: "My tab"})[0]["title"] == "My tab"
assert ix.search("zebra", live={SID: "My tab"})[0]["open"] is True

# a fresh Index reads the saved index instead of starting over; another chat shows up
open(os.path.join(proj, "-work-app", SID2 + ".jsonl"), "w").write(
    entry("user", "unrelated zebra question", "2026-12-03T09:00:00Z") + "\n")
ix2 = search.Index(proj, idx, skip=("<command-",))
assert ix2.meta.get(SID), "index kept between runs"
r = ix2.search("zebra", live={SID: "My tab"})
assert [c["session_id"] for c in r] == [SID, SID2], r           # open tabs first, then newest

# a rewritten (shorter) transcript is indexed again from the start; a deleted one is forgotten
open(path, "w").write(entry("user", "only giraffes now", "2026-12-04T09:00:00Z") + "\n")
assert [c["session_id"] for c in ix2.search("zebra")] == [SID2]
os.remove(os.path.join(proj, "-work-app", SID2 + ".jsonl"))
assert ix2.search("zebra") == [] and SID2 not in ix2.meta
print("search across chats: ok")
