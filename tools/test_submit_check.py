"""A message typed into an agent counts as sent only once it left the input box (issue #11).
Run: python tools/test_submit_check.py"""
import os, sys

sys.argv = ["x", "7789"]
sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
import server, providers  # noqa: E402

MSG = "how should we do marketing for this we got insta account"
CASES = {  # screen tail -> still in the input box?
    "Codex: typed, Enter lost": ("• AGENTS.md already exists\n› how should we do marketing for this we\n"
                                 "  got insta account brand/svg/logo.svg\n  default · ~/projects/demo", True),
    "Codex: submitted, working": ("› how should we do marketing for this we\n  got insta\n• Working (5s • esc to interrupt)\n"
                                  "› Summarize recent commits\n  default", False),
    "Codex: queued while working": ("• Working (9s • esc to interrupt)\n  ↳ how should we do marketing for this\n"
                                    "› Summarize recent commits\n  default", False),
    "Codex: already answered": ("› how should we do marketing for this we\n• Start with three posts a week.\n"
                                "› Summarize recent commits\n  default", False),
    "Claude Code: typed, Enter lost": ("╭────────╮\n│ > how should we do marketing for this we │\n╰────────╯\n  ? for shortcuts", True),
    "Claude Code: thinking": ("> how should we do marketing for this\n✻ Thinking… (esc to interrupt)\n╭──╮\n│ >  │", False),
}
for name, (screen, want) in CASES.items():
    providers.screen_text = lambda *a, _s=screen, **k: _s
    got = server._unsent("/dev/ttys999", MSG)
    assert got == want, f"{name}: got {got}"

# _submit_check presses Enter again while the message is stuck, and reports it if it never leaves
screens = iter([CASES["Codex: typed, Enter lost"][0], CASES["Codex: submitted, working"][0]])
providers.screen_text = lambda *a, **k: next(screens)
server.time.sleep = lambda s: None
presses = []
assert server._submit_check("/dev/ttys999", MSG, lambda: presses.append(1)) == "ok" and presses == [1]
providers.screen_text = lambda *a, **k: CASES["Codex: typed, Enter lost"][0]
presses.clear()
assert "still in its input box" in server._submit_check("/dev/ttys999", MSG, lambda: presses.append(1)) and len(presses) == 2
print(f"submit check: ok ({len(CASES)} screens)")

# no system notification to a device that has the app on screen (issue #19); tests still go through
server.APP_OPEN.clear()
server.APP_OPEN["phone"] = server.time.time()
assert server.app_open("phone") and not server.app_open("desktop")
r = server.deliver("t", "b", "", device="phone")
assert "skipped" in r, r
server.APP_OPEN["phone"] = server.time.time() - 60  # app closed or in the background: polls stop
assert not server.app_open("phone")
server.load_state = lambda: {"channel": "off"}
assert "skipped" not in server.deliver("t", "b", "", device="phone", endpoint="x")
print("no push while the app is open: ok")

# away detection works on every platform (it used to call macOS's ioreg everywhere, so pushes never went out)
idle = server._idle_seconds()
assert isinstance(idle, int) and idle >= 0, idle
print(f"idle time: ok ({'unknown, counted as away' if idle == server.AWAY_UNKNOWN else str(idle) + ' s'})")
