"""Where do requests go: an open chat, a new one, or the main chat? Asks the real model with made-up chats and folders,
and does nothing else. Needs Claude Code, signed in; not part of CI. Run it after changing voicectl.SYSTEM.
Run: python tools/check_routes.py [times]"""
import os, sys
from concurrent.futures import ThreadPoolExecutor

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
import voicectl  # noqa: E402

FOLDERS = ["~/code/storefront", "~/code/api", "~/code/docs", "~/code/garden-app", "~/code"]


def chat(n, name, folder, state="done", said="", **k):
    return {"session_id": str(n) * 36, "tab_title": name, "cwd": folder, "state": state, "last_reply": said, "reply_whole": True, "last_prompt_ts": 1, **k}


STORE = chat(1, "Checkout page fixes", "~/code/storefront", said="The checkout button is aligned on phones now.")
API = chat(2, "API rate limits", "~/code/api", "working", "Adding the limiter.")
MAIN = chat(3, "Main chat", "~/code", said="The release is out. Should I also write the release note?", main=True)
OPEN = [STORE, API]
NEW, SEND, TO_MAIN = "api/new", "api/voice/send", "api/voice/main"
CASES = [  # (what you say, the chats, what may happen: (path, chat or folder))
    # one project without an open chat: a chat of its own, not the main one
    ("Please explain how the garden app decides when to send a watering reminder: what counts as dry, how reminders are grouped, and what happens when the "
     "weather service can't be reached. Separate what you confirmed from guesses and cite the code. This is read-only. Reply here or open a dedicated chat if needed.", OPEN, [(NEW, "~/code/garden-app")]),
    ("fix the login screen of the garden app", OPEN, [(NEW, "~/code/garden-app")]),
    ("why is the docs search so slow, look into it", OPEN, [(NEW, "~/code/docs")]),
    ("review the garden app for accessibility, improve what you find, run its tests and build it", OPEN, [(NEW, "~/code/garden-app")]),
    ("garden app: research which push service would suit us and write it up", [*OPEN, MAIN], [(NEW, "~/code/garden-app")]),
    # one project with an open chat: that one
    ("on the checkout page the total is cut off, fix that and run the tests", OPEN, [(SEND, STORE["session_id"])]),
    ("what limit did we choose for the API and why", [*OPEN, MAIN], [(SEND, API["session_id"]), (None, None)]),
    ("start a new chat in docs and write a changelog page", OPEN, [(NEW, "~/code/docs")]),
    # the main chat, on purpose
    ("ask the main chat what is left to do today", OPEN, [(TO_MAIN, None)]),
    ("when the API chat is done, tell the checkout chat to use the new limits, and tell me when both are ready", OPEN, [(TO_MAIN, None)]),
    ("what did we decide last month about the pricing, in some older chat", OPEN, [(TO_MAIN, None)]),
    ("find me a quiet hotel near the station in Kyoto for next weekend", OPEN, [(TO_MAIN, None)]),
    ("compare the error handling in the storefront and the API and make them the same", OPEN, [(TO_MAIN, None)]),
    ("yes, write the release note too", [*OPEN, MAIN], [(TO_MAIN, None)]),
]


def one(case):
    """-> (as it should be, a line about it). A Claude of its own: each stands by itself."""
    heard, ss, right = case
    claude = voicectl.Claude()
    try:
        d = voicectl.decide(heard, "", ss, None, claude, trust=True, folders=FOLDERS)
    finally:
        claude.stop()
    p = d.get("post") or {}
    body = p.get("body") or {}
    got = (p.get("path"), body.get("path") if p.get("path") == NEW else body.get("sid"))
    ok = got in right
    return ok, f"{'ok ' if ok else 'BAD'} {d['do']} {(got[1] or '')[:20]} | {heard[:60]} | {(d.get('confirm') or d['say'])[:110]} | wait {d.get('wait')}"


def main():
    times = int(sys.argv[1]) if len(sys.argv) > 1 else 1
    with ThreadPoolExecutor(4) as ex:  # four at a time: more would slow each other past the time a decision may take
        got = list(ex.map(one, [c for c in CASES for _ in range(times)]))
    print("\n".join(line for _, line in got))
    bad = sum(not ok for ok, _ in got)
    print(f"{bad} of {len(got)} wrong" if bad else f"ALL OK ({len(got)})")
    return bool(bad)


if __name__ == "__main__":
    sys.exit(main())
