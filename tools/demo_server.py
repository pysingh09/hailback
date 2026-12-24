#!/usr/bin/env python3
"""A fake Hailback server with made-up chats, for screenshots of the native Mac and iPhone apps.

No real session, folder or message can end up in a picture: every answer comes from the fixtures below.

  python3 tools/demo_server.py 7791 [--story]   # --story: the storefront chat plays approve -> tests -> done
  open -n /Applications/Hailback.app --args -serverURL http://127.0.0.1:7791
"""
import base64
import json
import sys
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import urlparse, parse_qs

NOW = time.time()


def chat(sid, title, agent, label, state, cwd, ago, **kw):
    d = {"session_id": sid, "name": label, "tab_title": title, "agent": agent, "agent_label": label, "state": state,
         "tty": "/dev/ttys0" + sid[-2:], "cwd": cwd, "term": True, "last_activity": NOW - ago, "pinned": False,
         "archived": False}
    d.update(kw)
    return d


SESSIONS = [
    chat("demo-01", "storefront", "claude-code", "Claude Code", "approval", "~/code/storefront", 20,
         pending_tool={"name": "Bash", "brief": "pnpm test --filter checkout"}),
    chat("demo-02", "api-server", "codex", "Codex", "working", "~/code/api-server", 5),
    chat("demo-03", "mobile-app", "claude-code", "Claude Code", "needs_you", "~/code/mobile-app", 240,
         pending_tool={"name": "AskUserQuestion", "questions": [{"question": "Which chart library?", "options": [
             {"label": "Swift Charts"}, {"label": "DGCharts"}], "multi": False}]}),
    chat("demo-04", "docs-site", "shell", "zsh", "working", "~/code/docs-site", 30),
    chat("demo-05", "infra", "gemini", "Gemini CLI", "done", "~/code/infra", 3600),
    chat("demo-06", "blog", "claude-code", "Claude Code", "done", "~/code/blog", 7200),
]

E = "\x1b["
DIM, BOLD, RST = E + "2m", E + "1m", E + "0m"
ORANGE, GREEN, RED, BLUE, GREY = E + "38;5;173m", E + "38;5;71m", E + "38;5;167m", E + "38;5;68m", E + "38;5;245m"

SCREENS = {
    "demo-01": "\r\n".join([
        f"{GREY}>{RST} The coupon field accepts expired codes. Fix it and run the checkout tests.",
        "",
        f"{ORANGE}●{RST} I'll check how coupons are validated.",
        "",
        f"{GREEN}●{RST} {BOLD}Read{RST}(src/checkout/coupon.ts)",
        f"  {GREY}⎿  Read 84 lines{RST}",
        "",
        f"{GREEN}●{RST} {BOLD}Update{RST}(src/checkout/coupon.ts)",
        f"  {GREY}⎿  Updated src/checkout/coupon.ts with 3 additions and 1 removal{RST}",
        f"     {GREY}41{RST}   {RED}-  if (coupon.code === input) return coupon;{RST}",
        f"     {GREY}41{RST}   {GREEN}+  if (coupon.code !== input) return null;{RST}",
        f"     {GREY}42{RST}   {GREEN}+  if (coupon.expiresAt < Date.now()) return null;{RST}",
        f"     {GREY}43{RST}   {GREEN}+  return coupon;{RST}",
        "",
        f"{ORANGE}●{RST} Now the tests.",
        "",
        f"{BLUE}╭──────────────────────────────────────────────────────────────╮{RST}",
        f"{BLUE}│{RST} {BOLD}Bash command{RST}                                                 {BLUE}│{RST}",
        f"{BLUE}│{RST}                                                              {BLUE}│{RST}",
        f"{BLUE}│{RST}   pnpm test --filter checkout                                {BLUE}│{RST}",
        f"{BLUE}│{RST}   {GREY}Run the checkout test suite{RST}                                {BLUE}│{RST}",
        f"{BLUE}│{RST}                                                              {BLUE}│{RST}",
        f"{BLUE}│{RST} Do you want to proceed?                                      {BLUE}│{RST}",
        f"{BLUE}│{RST} {BLUE}❯ 1. Yes{RST}                                                     {BLUE}│{RST}",
        f"{BLUE}│{RST}   2. Yes, and don't ask again for pnpm test                  {BLUE}│{RST}",
        f"{BLUE}│{RST}   3. No, and tell Claude what to do differently              {BLUE}│{RST}",
        f"{BLUE}╰──────────────────────────────────────────────────────────────╯{RST}",
    ]),
    "demo-02": "\r\n".join([
        f"{GREY}›{RST} Add rate limiting to the public API",
        "",
        f"{BOLD}• Explored{RST}",
        f"  {GREY}└ Read middleware/index.ts, routes/public.ts{RST}",
        "",
        f"{BOLD}• Edited{RST} middleware/rateLimit.ts {GREEN}(+38){RST}",
        f"{BOLD}• Edited{RST} routes/public.ts {GREEN}(+2){RST} {RED}(-1){RST}",
        "",
        f"{BOLD}• Ran{RST} npm test -- rateLimit",
        f"  {GREY}└ PASS  tests/rateLimit.test.ts (6 tests){RST}",
        "",
        f"{ORANGE}◦ Working{RST} {GREY}(48s • esc to interrupt){RST}",
    ]),
}


APPROVAL = SCREENS["demo-01"]
BASE = APPROVAL.split(f"\r\n{BLUE}╭")[0]
PICKED = APPROVAL.replace(f"{BLUE}❯ 1. Yes{RST}", f"{BLUE}❯ 1. Yes{RST}").replace("Do you want to proceed?", f"Do you want to proceed? {GREEN}✓{RST}     ")
TESTS = ["coupon › accepts a valid code", "coupon › rejects an expired code", "coupon › rejects an unknown code",
         "cart › applies the discount", "cart › keeps totals in cents", "checkout › charges the right amount"]


def running(n, done=False):
    lines = [BASE, f"{GREEN}●{RST} {BOLD}Bash{RST}(pnpm test --filter checkout)"]
    lines += [f"  {GREY}⎿{RST}  {GREEN}✓{RST} {t}" if i else f"  {GREY}⎿  {GREEN}✓{RST} {t}" for i, t in enumerate(TESTS[:n])]
    if done:
        lines += [f"     {GREEN}{BOLD}Tests  14 passed{RST} {GREY}(1.8s){RST}", "",
                  f"{ORANGE}●{RST} Fixed: expired coupons are now rejected, and all 14 checkout tests pass.", "",
                  f"{GREY}────────────────────────────────────────────────────────────────{RST}",
                  f"{GREY}>{RST} "]
    else:
        lines += ["", f"{ORANGE}✻ Running tests…{RST} {GREY}({n + 2}s · esc to interrupt){RST}"]
    return "\r\n".join(lines)


# The story for demo-01, in seconds from when its terminal opens: (from, state, screen)
STORY = [(0, "approval", APPROVAL), (4.5, "approval", PICKED), (5.5, "working", running(0))]
STORY += [(6 + i * 0.7, "working", running(i + 1)) for i in range(len(TESTS))]
STORY += [(6 + len(TESTS) * 0.7 + 0.6, "done", running(len(TESTS), True))]
T0 = [None]
ACKED = [False]


def story_at(t):
    if not ACKED[0]:
        return STORY[0]  # waits on screen until you answer it in the app
    cur = STORY[0]
    for f in STORY:
        if t >= f[0]:
            cur = f
    return cur


def screen(sid):
    return SCREENS.get(sid) or f"{GREY}~/code{RST} $ "


class H(BaseHTTPRequestHandler):
    def log_message(self, *a):
        pass

    def send(self, obj, code=200):
        b = json.dumps(obj).encode()
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(b)))
        self.end_headers()
        self.wfile.write(b)

    def do_GET(self):
        u = urlparse(self.path)
        q = {k: v[0] for k, v in parse_qs(u.query).items()}
        if u.path == "/api/sessions":
            chats = [dict(c) for c in SESSIONS]
            if T0[0]:
                st = story_at(time.time() - T0[0])[1]
                chats[0]["state"] = st
                chats[0]["last_activity"] = time.time() if st != "approval" else chats[0]["last_activity"]
                if st != "approval":
                    chats[0]["pending_tool"] = None
            return self.send({"sessions": chats, "phone_open": False})
        if u.path == "/api/agents":
            return self.send({"agents": [{"id": "claude-code", "name": "Claude Code"}, {"id": "codex", "name": "Codex"},
                                         {"id": "shell", "name": "Shell"}]})
        if u.path == "/api/search":
            def hit(role, text, ago):
                ts = time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(NOW - ago))
                return {"role": role, "text": text, "snippet": text[:120], "ts": ts}
            return self.send({"results": [
                {"session_id": "demo-01", "title": "storefront", "cwd": "~/code/storefront", "open": True, "ts": "", "count": 2, "hits": [
                    hit("you", "The coupon field accepts expired codes. Fix it and run the checkout tests.", 300),
                    hit("claude", "The coupon check now refuses expired codes. All 14 checkout tests pass.", 60)]},
                {"session_id": "old-01", "title": "pricing page", "cwd": "~/code/storefront", "open": False, "ts": "", "count": 1, "hits": [
                    hit("claude", "The coupon banner is hidden when the cart is empty.", 86400)]}]})
        if u.path == "/api/resolve":
            return self.send({"sid": q.get("sid", "")})
        if u.path == "/api/term/stream":
            self.send_response(200)
            self.send_header("Content-Type", "text/event-stream")
            self.end_headers()

            def ev(name, data):
                self.wfile.write(f"event: {name}\ndata: {data}\n\n".encode())
                self.wfile.flush()
            ev("hello", json.dumps({"vid": "demo", "mode": "keys"}))
            def draw(text):
                ev("data", base64.b64encode(("\x1b[2J\x1b[H" + text).encode()).decode())
            sid = q.get("sid", "")
            try:
                if sid == "demo-01" and "--story" in sys.argv:
                    T0[0] = T0[0] or time.time()
                    shown = None
                    while True:
                        f = story_at(time.time() - T0[0])
                        if f is not shown:
                            draw(f[2])
                            shown = f
                        if f is STORY[-1]:
                            break
                        time.sleep(0.1)
                else:
                    draw(screen(sid))
                while True:
                    time.sleep(10)
                    self.wfile.write(b": k\n\n")
                    self.wfile.flush()
            except OSError:
                return
        return self.send({})

    def do_POST(self):
        u = urlparse(self.path)
        if u.path in ("/api/key", "/api/screen-choose", "/api/send") and not ACKED[0]:
            ACKED[0] = True
            T0[0] = time.time() - 4.5  # straight to "picked"
        if u.path == "/api/voice/history":
            return self.send({"ok": True, "history": [
                {"ts": time.time() - 120, "heard": "What is storefront doing?", "do": "answer", "chat": "storefront",
                 "answer": "It wants to run the checkout tests."},
                {"ts": time.time() - 900, "heard": "Tell blog to fix the broken links", "do": "send", "chat": "blog",
                 "answer": "Sent to blog."}]})
        self.send({"ok": True})


if __name__ == "__main__":
    port = next((int(a) for a in sys.argv[1:] if a.isdigit()), 7791)
    ThreadingHTTPServer(("127.0.0.1", port), H).serve_forever()
