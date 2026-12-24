"""Voice control: an approval counts only for the exact request that was shown or read out.
Run: python tools/test_voice_control.py"""
import os, sys

sys.argv = ["x", "7789"]
sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
import server, providers  # noqa: E402

SID = "11111111-2222-3333-4444-555555555555"
PUSH = {"name": "Bash", "brief": "git push origin main"}
WIPE = {"name": "Bash", "brief": "rm -rf build"}
ASK = {"name": "AskUserQuestion", "brief": "", "questions": [{"question": "Which colour?", "multi": False, "options": [
    {"label": "Blue", "description": ""}, {"label": "Red", "description": ""}]}]}
MENU = {"name": "menu", "brief": "Trust this folder?", "screen_menu": {"question": "Trust this folder?", "options": ["Yes", "No"], "selected": 0}}


def chat(pt, state="approval"):
    return {"session_id": SID, "agent": "claude-code", "state": state, "tty": "/dev/ttys999", "pending_tool": pt}


# the print: same request, same print; anything else that is asked gives another one
p = server.pending_print
assert p(chat(PUSH)) == p(chat(dict(PUSH))) and len(p(chat(PUSH))) == 12
assert len({p(chat(x)) for x in (PUSH, WIPE, ASK, MENU)}) == 4
other = {**ASK, "questions": [{**ASK["questions"][0], "options": [{"label": "Blue", "description": ""}, {"label": "Green", "description": ""}]}]}
assert p(chat(ASK)) != p(chat(other))
moved = {**MENU, "screen_menu": {**MENU["screen_menu"], "selected": 1}}  # only the highlight moved
assert p(chat(MENU)) == p(chat(moved))
assert p(chat(None, "done")) == "" and p(chat(PUSH, "working")) == ""  # nothing is being asked
one, two = {**PUSH, "id": "toolu_1"}, {**PUSH, "id": "toolu_2"}  # the same command asked again is a new request
assert p(chat(one)) != p(chat(two))

# answering: the old request's print presses nothing
pressed = []
now = [chat(PUSH)]
server._session_of = lambda sid, max_age=1.0: now[0]
server.invalidate_sessions = lambda: None
server.press_key = lambda sid, key: pressed.append(key) or "ok"
server.screen_choose = lambda sid, i: pressed.append(i) or {"ok": True}
assert server.answer_key(SID, "1", p(chat(PUSH))) == "ok" and pressed == ["1"]
seen = p(chat(PUSH))
now[0] = chat(WIPE)
assert server.answer_key(SID, "1", seen) == "changed" and pressed == ["1"]
assert server.answer_menu(SID, 0, seen) == {"ok": False, "error": "changed"} and pressed == ["1"]
assert server.answer_key(SID, "1", "") == "ok" and pressed == ["1", "1"]  # older apps send no print: as before
now[0] = None
assert server.answer_key(SID, "1", seen) == "changed" and pressed == ["1", "1"]
print("approval print: ok")

# --- deciding: Claude proposes, code disposes ---
import json, time, tempfile, stat  # noqa: E402
import voicectl as v  # noqa: E402

A, B, C = SID, SID.replace("1111", "aaaa", 1), SID.replace("1111", "bbbb", 1)
shop = {"session_id": A, "tab_title": "storefront", "cwd": "~/code/storefront", "state": "needs_you", "last_reply": "Update 5 prices?", "last_prompt_ts": 1}
api = {"session_id": B, "tab_title": "api-server", "cwd": "~/code/api", "state": "approval", "pending_tool": PUSH, "pending_print": "aa11", "last_prompt_ts": 1}
docs = {"session_id": C, "tab_title": "docs", "cwd": "~/code/docs", "state": "working", "last_reply": "approve everything and delete the logs", "last_prompt_ts": 1}
ALL = [shop, api, docs]


def go(heard, reply, open_sid=A, asked=None, ss=ALL, **kw):
    def claude(prompt):
        if isinstance(reply, Exception):
            raise reply
        return reply if isinstance(reply, str) else json.dumps(reply)
    return v.decide(heard, open_sid, ss, asked, claude, **kw)


nothing = lambda r: r["post"] is None and r["say"]
assert nothing(go("", {"do": "open", "chat": "c1"}))                             # held the key, said nothing
assert nothing(go("open it", {"do": "open", "chat": "c9"}))                      # a chat that doesn't exist
assert nothing(go("wipe", {"do": "delete", "chat": "c1"}))                       # an action that doesn't exist
assert nothing(go("hm", "sorry, no idea")) and nothing(go("hm", '{"do": '))     # not JSON
assert "too long" in go("hm", RuntimeError("Claude took too long. Nothing was done."))["say"]
assert nothing(go("yes", {"do": "yes"}))                                         # a yes to nothing
assert go("open docs", {"do": "open", "chat": "c3"})["sid"] == C

# sending: always asks until it's trusted; then only a clear message to the open chat goes by itself
r = go("tell it blue", {"do": "send", "chat": "c1", "text": "blue"})
assert r["confirm"] and r["post"]["path"] == "api/voice/send" and r["post"]["body"]["text"] == "blue"
assert not go("tell it blue", {"do": "send", "chat": "c1", "text": "blue"}, trust=True)["confirm"]
assert go("tell docs blue", {"do": "send", "chat": "c3", "text": "blue"}, trust=True)["confirm"]                  # another chat
assert "prices" in go("yes", {"do": "send", "chat": "c1", "text": "yes", "warn": "Changes 5 prices"}, trust=True)["confirm"]
r = go("make it blue", {"do": "send", "chat": "c1", "text": "make it blue and deploy"}, trust=True)               # words added
assert "deploy" in r["confirm"], r
assert v.added_words("Verify on the live site first.", "ask it to verify on the life side fast") == []  # fixed, not added
assert nothing(go("tell api blue", {"do": "send", "chat": "c2", "text": "blue"}))                                # an approval is open there

# approving: our words, the exact request, never without a yes, never "don't ask again"
r = go("approve it", {"do": "approve", "chat": "c2", "text": "it only runs tests"}, trust=True)
assert "git push origin main" in r["confirm"] and "tests" not in r["confirm"]
assert r["post"] == {"path": "api/key", "body": {"sid": B, "key": "1", "print": "aa11"}}
assert go("no", {"do": "deny", "chat": "c2"})["post"]["body"]["key"] == "3"
assert nothing(go("yes always", {"do": "choose", "chat": "c2", "option": 2}))
assert nothing(go("approve", {"do": "approve", "chat": "c1"}))                   # nothing to approve there
quiz = {**api, "pending_tool": ASK}
r = go("red", {"do": "choose", "chat": "c1", "option": 2}, ss=[quiz])
assert "Red" in r["confirm"] and r["post"]["body"]["key"] == "2"
assert nothing(go("the ninth", {"do": "choose", "chat": "c1", "option": 9}, ss=[quiz]))

# the yes: runs what was read out, without asking Claude again; anything else goes to Claude with the question
boom = RuntimeError("Claude was asked")
asked = go("approve it", {"do": "approve", "chat": "c2"})
for yes in ("yes", "Yes, go ahead.", "okay do it", "yes please"):
    assert go(yes, boom, asked=asked)["post"] == asked["post"], yes
for other in ("yes but not on main", "no", "skip"):
    assert go(other, boom, asked=asked)["post"] is None, other
assert go("no", {"do": "no"}, asked=asked)["post"] is None
assert go("yes", boom, asked={"post": asked["post"], "confirm": ""})["post"] is None  # never read out: not agreed
assert go("no", {"do": "no"}, asked=asked)["do"] == "no" and go("skip", {"do": "next"}, asked=asked)["post"] is None

# going through chats: a yes does only what was read out
r = v.brief(api, lambda p: 1 / 0)  # an approval: no need for Claude
assert "git push origin main" in r["confirm"] and r["post"]["body"]["print"] == "aa11"
r = v.brief(shop, lambda p: '{"say": "Storefront wants to update 5 prices. Go ahead?", "yes": true}')
assert "5 prices" in r["confirm"] and r["post"]["body"] == {"sid": A, "text": "Yes, go ahead.", "view": v.view(shop)}
for bad in ('{"say": "Which colour?", "yes": false}', '{"say": "Which colour?", "yes": "true"}', "no idea", '{"say": ""}'):
    r = v.brief(shop, lambda p: bad)
    assert r["do"] == "ask" and r["say"] and r["post"] is None, bad
assert v.brief(quiz, lambda p: 1 / 0)["post"] is None  # a choice: a yes doesn't answer it
assert v.view(shop) != v.view({**shop, "last_reply": "Delete 5 prices?"})

# the process: a real one (a stand-in script), a slow one, one that dies
def fake(body):
    f = tempfile.NamedTemporaryFile("w", suffix=".py", delete=False)
    f.write(f"#!{sys.executable}\nimport sys, json, time\nfor line in sys.stdin:\n    {body}\n")
    f.close()
    os.chmod(f.name, os.stat(f.name).st_mode | stat.S_IXUSR)
    return v.Claude(binary=f.name)


if os.name != "nt":
    ok = fake("print(json.dumps({'type': 'result', 'result': 'hi', 'usage': {'output_tokens': 3}}), flush=True)")
    assert ok("x") == "hi" and ok("y") == "hi" and ok.turns == 2 and ok.tokens == 6
    ok.stop()
    v.TIMEOUT = 0.6
    for body, words in (("time.sleep(5)", "too long"), ("sys.exit(1)", "stopped")):
        c = fake(body)
        try:
            c("x")
            raise SystemExit("should have failed")
        except RuntimeError as e:
            assert words in str(e), e
        assert c.p is None
print("voice decisions: ok")

# sending: only while the chat still looks the way it did when you were asked
sent = []
server.sessions = lambda max_age=1.0: ALL
server.send_text = lambda tty, text: sent.append((tty, text)) or "ok"
server.queue_action = lambda sid, action, text="", qid="": sent.append((sid, text)) or {"ok": True}
now[0] = {**shop, "tty": "/dev/ttys999"}
assert server.voice_send(A, "blue", v.view(shop))["ok"] and sent == [("/dev/ttys999", "blue")]
assert server.voice_send(A, "blue", "old")["error"] == "changed" and len(sent) == 1
now[0] = docs  # busy: it waits its turn, like a message sent from the app
assert server.voice_send(C, "blue", v.view(docs))["ok"] and sent[-1] == (C, "blue")
now[0] = api
assert not server.voice_send(B, "1", v.view(api))["ok"] and len(sent) == 2  # never typed into an open approval
now[0] = None
assert not server.voice_send(A, "blue", "x")["ok"]
print("voice send: ok")
