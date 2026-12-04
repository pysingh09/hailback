#!/usr/bin/env python3
"""Regenerate the README screenshots from made-up demo data.

The real index.html runs in headless Chromium, and every /api/* call is answered from the
fixtures below, so no real session, folder or message can end up in a picture.

  pip install playwright pillow && playwright install chromium
  python3 tools/screenshots.py            # writes docs/screenshots/*.png
"""
import json, os, re, sys, time
from datetime import datetime, timezone

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
OUT = os.path.join(ROOT, "docs", "screenshots")
ORIGIN = "http://hailback.demo"
NOW = time.time()


def ago(sec):
    return NOW - sec


def iso(sec_ago):
    return datetime.fromtimestamp(NOW - sec_ago, timezone.utc).strftime("%Y-%m-%dT%H:%M:%S.000Z")


def session(sid, **kw):
    d = {"pid": 40000 + len(sid), "session_id": sid, "name": kw.get("agent_label", "Claude Code"), "cwd": "~/code",
         "raw_status": "idle", "state": "done", "priority": "", "escalation_reason": "", "parked": None,
         "pinned": False, "archived": False, "muted": False, "seen": ago(3600), "agent": "claude-code",
         "agent_label": "Claude Code", "level": 2, "since": ago(600), "started": ago(5400), "tty": "/dev/ttys00" + sid[-1],
         "tab_title": "", "pending_escalation": False, "needs_mac": None, "background_job": False, "kind": "interactive",
         "version": "2.1.0", "last_prompt": "", "last_reply": "", "last_tool": "", "last_activity": ago(60),
         "choices": [], "pending_tool": None, "last_prompt_ts": ago(900), "claude_ts": [], "queue": []}
    d.update(kw)
    return d


SESSIONS = [
    session("aaaaaaaa-0000-4000-8000-000000000001", state="approval", raw_status="idle", cwd="~/code/storefront",
            tab_title="Storefront · Checkout tests · Needs approval", priority="P1", pinned=True,
            last_prompt="Fix the failing checkout tests and run the suite", since=ago(40), last_activity=ago(40),
            last_reply="The coupon total was rounded before tax. I fixed `applyDiscount()` and want to run the whole suite.",
            claude_ts=[ago(40), ago(95)], seen=ago(400),
            pending_tool={"name": "Bash", "brief": "pnpm test --filter checkout"}),
    session("aaaaaaaa-0000-4000-8000-000000000002", state="approval", raw_status="idle", cwd="~/code/acme-api",
            tab_title="ACME-142 · Job queue · Design", last_prompt="Add a background job queue for invoice emails",
            last_reply="Before I write the worker: which backend should the queue use?", since=ago(180),
            claude_ts=[ago(180)], seen=ago(900),
            pending_tool={"name": "AskUserQuestion", "brief": "", "questions": [{
                "question": "Which backend should the job queue use?", "multi": False, "options": [
                    {"label": "Postgres (Recommended)", "description": "No new service: SKIP LOCKED on the existing database."},
                    {"label": "Redis", "description": "Fastest, but one more thing to run and back up."},
                    {"label": "SQLite", "description": "Simplest for a single machine."}]}]}),
    session("aaaaaaaa-0000-4000-8000-000000000003", state="working", raw_status="busy", cwd="~/code/acme-api",
            tab_title="ACME-139 · Rate limiter · Fixing", last_prompt="Add per-key rate limiting to the public API",
            last_tool="Edit src/middleware/rateLimit.ts", since=ago(320), last_activity=ago(3),
            last_reply="Token bucket is in place; now wiring it into the router.", claude_ts=[ago(30)], seen=ago(20),
            queue=[{"id": "q1", "text": "also add a test for burst traffic", "at": ago(25)}]),
    session("aaaaaaaa-0000-4000-8000-000000000004", state="needs_you", raw_status="idle", cwd="~/code/docs-site",
            tab_title="Docs · Search page · Review",
            last_reply="Preview is live at https://preview.example.dev/search. Want me to open the pull request?",
            since=ago(600), claude_ts=[ago(600)], seen=ago(1200)),
    session("aaaaaaaa-0000-4000-8000-000000000005", state="working", raw_status="busy", agent="codex", agent_label="Codex",
            name="Codex", level=1, cwd="~/code/mobile-app", tab_title="Mobile · Vitest migration",
            last_reply="Migrated 14 of 22 test files to Vitest.", last_tool="running tests", since=ago(900),
            claude_ts=[ago(50)], seen=ago(40)),
    session("aaaaaaaa-0000-4000-8000-000000000006", state="working", raw_status="busy", agent="shell", agent_label="Terminal",
            name="Shell", level=0, cwd="~/code/docs-site", tab_title="docs-site · dev server", last_tool="running pnpm",
            last_cmd="pnpm dev", program="pnpm", since=ago(1800)),
    session("aaaaaaaa-0000-4000-8000-000000000007", state="done", raw_status="idle", cwd="~/code/infra",
            tab_title="Infra · Nightly backups · Done", last_reply="Backups now rotate after 14 days. Restore tested on staging.",
            since=ago(2400), claude_ts=[ago(2400)], seen=ago(2000)),
    session("aaaaaaaa-0000-4000-8000-000000000008", state="done", raw_status="idle", agent="gemini", agent_label="Gemini",
            name="Gemini", level=0, cwd="~/code/ml-pipeline", tab_title="ML · Feature store notes",
            last_reply="Summary written to NOTES.md.", since=ago(5000)),
]

CONVERSATIONS = {
    "aaaaaaaa-0000-4000-8000-000000000001": [
        {"role": "you", "text": "Fix the failing checkout tests and run the suite", "ts": iso(400)},
        {"role": "tool", "text": "Bash: pnpm test --filter checkout -- coupon", "ts": iso(380), "detail": {
            "name": "Bash", "done": True, "error": True, "cmd": "pnpm test --filter checkout -- coupon",
            "out": " FAIL  checkout/total.test.ts\n  ✕ coupon + tax (4 ms)\n    Expected: 54.45\n    Received: 54.40\n  ✕ free shipping threshold (2 ms)\n  ✓ plain total (1 ms)\n\nTests:  2 failed, 1 passed, 3 total"}},
        {"role": "claude", "text": "Two tests fail in `checkout/total.test.ts`:\n\n- **coupon + tax**: expected `€54.45`, got `€54.40`\n- **free shipping threshold**: off by one cent\n\nBoth come from rounding the discount before tax is added.", "ts": iso(300)},
        {"role": "tool", "text": "Read: src/checkout/applyDiscount.ts", "ts": iso(200), "detail": {
            "name": "Read", "done": True, "error": False, "arg": "src/checkout/applyDiscount.ts", "note": "42 lines read"}},
        {"role": "tool", "text": "Edit: src/checkout/applyDiscount.ts", "ts": iso(120), "detail": {
            "name": "Edit", "done": True, "error": False, "file": "src/checkout/applyDiscount.ts", "diff": [
                "@@ -12,5 +12,5 @@", " export function total(subtotal, discount, tax) {",
                "-  const d = Math.round(discount * 100) / 100;", "-  return (subtotal - d) * (1 + tax);",
                "+  const net = subtotal - discount;", "+  return Math.round(net * (1 + tax) * 100) / 100;", " }"]}},
        {"role": "claude", "text": "Fixed: the discount is now applied to the pre-tax total in cents and rounded once at the end.\n\n```ts\nconst net = subtotal - discount;\nreturn Math.round(net * (1 + tax)) / 100;\n```\n\nThe coupon tests pass. I want to run the whole checkout suite to be sure nothing else moved.", "ts": iso(40)},
    ],
    "aaaaaaaa-0000-4000-8000-000000000002": [
        {"role": "you", "text": "Add a background job queue for invoice emails", "ts": iso(400)},
        {"role": "tool", "text": "Grep \"sendInvoice\" in src/", "ts": iso(300)},
        {"role": "claude", "text": "Invoice emails are sent inline in the request today (`POST /invoices` waits ~1.8 s for SMTP). Moving them to a queue makes the endpoint fast and lets failed sends retry.\n\nBefore I write the worker: which backend should the queue use?", "ts": iso(180)},
    ],
    "aaaaaaaa-0000-4000-8000-000000000003": [
        {"role": "you", "text": "Add per-key rate limiting to the public API", "ts": iso(900)},
        {"role": "claude", "text": "Plan:\n\n1. Token bucket per API key, 100 requests/minute, burst 20\n2. `429` with a `Retry-After` header\n3. Limits configurable per plan", "ts": iso(600)},
        {"role": "tool", "text": "TodoWrite", "ts": iso(95), "detail": {"name": "TodoWrite", "done": True, "error": False, "todos": [
            {"text": "Token bucket per API key", "status": "completed"}, {"text": "Wire into the router", "status": "in_progress"},
            {"text": "429 + Retry-After", "status": "pending"}, {"text": "Tests for burst traffic", "status": "pending"}]}},
        {"role": "tool", "text": "Write: src/middleware/rateLimit.ts", "ts": iso(90), "detail": {
            "name": "Write", "done": True, "error": False, "file": "src/middleware/rateLimit.ts",
            "diff": ["+export function rateLimit({ perMinute = 100, burst = 20 } = {}) {", "+  const buckets = new Map();", "+  return (req, res, next) => {", "+    // …", "+  };", "+}"]}},
        {"role": "claude", "text": "Token bucket is in place; now wiring it into the router.", "ts": iso(30)},
        {"role": "tool", "text": "Edit: src/router.ts", "ts": iso(3), "detail": {"name": "Edit", "done": False, "error": False, "file": "src/router.ts", "diff": [
            "@@ -8,3 +8,4 @@", " const api = Router();", "+api.use(rateLimit({ perMinute: 100, burst: 20 }));", " api.get(\"/v1/invoices\", listInvoices);"]}},
    ],
    "aaaaaaaa-0000-4000-8000-000000000006": [
        {"role": "cmd", "text": "git pull --rebase", "ctx": "~/code/docs-site  main", "ts": ""},
        {"role": "out", "text": "Successfully rebased and updated refs/heads/main.", "ts": ""},
        {"role": "cmd", "text": "pnpm install", "ctx": "~/code/docs-site  main", "ts": ""},
        {"role": "out", "text": "Lockfile is up to date, resolution step is skipped\nPackages: +3\n+++\nDone in 1.4s", "ts": ""},
        {"role": "cmd", "text": "pnpm dev", "ctx": "~/code/docs-site  main", "ts": ""},
        {"role": "live", "program": "pnpm", "ts": "",
         "text": "  VITE v6.0.3  ready in 412 ms\n\n  ➜  Local:   http://localhost:5173/\n  ➜  Network: use --host to expose\n\n  12:41:07 [vite] page reload src/pages/search.md\n  12:41:19 [vite] hmr update /src/components/SearchBox.vue"},
    ],
}
CONVERSATIONS["aaaaaaaa-0000-4000-8000-000000000004"] = [
    {"role": "you", "text": "Build the new search page and deploy a preview", "ts": iso(2000)},
    {"role": "claude", "text": "Preview is live at https://preview.example.dev/search. Want me to open the pull request?", "ts": iso(600)},
]

EVENTS = [{"id": f"e{i}", "ts": s["since"], "sid": s["session_id"], "kind": k, "title": s["tab_title"],
           "project": s["cwd"].rsplit("/", 1)[-1], "text": s["last_reply"][:120], "priority": s["priority"], "read": False, "live": True}
          for i, (s, k) in enumerate([(SESSIONS[0], "approval"), (SESSIONS[1], "approval"), (SESSIONS[3], "needs_you")])]


def api(path, query):
    sid = (re.search(r"sid=([^&]+)", query or "") or [None, ""])[1]
    if path == "/api/sessions":
        return {"now": time.time(), "sessions": SESSIONS, "client": "remote", "via": {"kind": "tailscale", "label": "Tailscale"},
                "host": {"name": "Studio Mac", "kind": "Mac"}, "unread": 3, "push": True, "channel": "auto",
                "app_devices": 1, "app_push_available": True, "active_channels": ["app"]}
    if path == "/api/conversation":
        return {"turns": CONVERSATIONS.get(sid, [{"role": "claude", "text": next((s["last_reply"] for s in SESSIONS if s["session_id"] == sid), ""), "ts": iso(60)}])}
    if path == "/api/events":
        return {"events": EVENTS}
    if path == "/api/agents":
        return {"agents": [{"id": "claude-code", "name": "Claude Code", "command": "claude"}, {"id": "codex", "name": "Codex", "command": "codex"},
                           {"id": "gemini", "name": "Gemini", "command": "gemini"}, {"id": "shell", "name": "Shell", "command": ""}]}
    if path == "/api/info":
        s = next((x for x in SESSIONS if x["session_id"] == sid), SESSIONS[0])
        return {"agent": s["agent_label"], "agent_id": s["agent"], "level": s["level"], "title": s["tab_title"], "cwd": s["cwd"],
                "state": s["state"], "pid": s["pid"], "started": s["started"], "version": "2.1.0", "model": "claude-opus",
                "context_tokens": 48200, "context_window": 200000, "your_messages": 6, "claude_messages": 14, "tool_steps": 31,
                "compactions": 0, "transcript_bytes": 412000, "git_branch": "fix/checkout-rounding", "last_activity": s["last_activity"],
                "memory_mb": 310, "cpu": 2.5, "processes": 3}
    if path == "/api/screen":
        return {"locked": False, "state": "working", "text": "⏺ Update(src/router.ts)\n  ⎿  Updated src/router.ts with 1 addition\n\n✻ Wiring rate limiter into the router… (esc to interrupt · 1m 12s · ↓ 2.4k tokens)\n  ⎿  ☒ Token bucket per API key\n     ◼ Wire into the router\n     ☐ 429 + Retry-After\n     ☐ Tests for burst traffic\n\n╭──────────────────────────────────────────────╮\n│ >                                            │\n╰──────────────────────────────────────────────╯\n  ⏵⏵ accept edits on (shift+tab to cycle)"}
    if path == "/api/endpoints":
        return {"id": "demo", "endpoints": []}
    return {"ok": True}


# open the last "Edit" step so the pictures show a diff, and scroll the chat to the end
OPEN_EDIT = """() => { const e = [...document.querySelectorAll('details.step')].filter(x => x.querySelector('b')?.textContent === 'Edit').pop();
  if (e) e.open = true; const th = document.querySelector('#thread'); th.scrollTop = th.scrollHeight; }"""


def shoot():
    from playwright.sync_api import sync_playwright
    os.makedirs(OUT, exist_ok=True)

    def handle(route):
        url = route.request.url[len(ORIGIN):] or "/"
        path, _, query = url.partition("?")
        if path.startswith("/api/"):
            return route.fulfill(status=200, content_type="application/json", body=json.dumps(api(path, query)))
        f = os.path.join(ROOT, "index.html" if path == "/" else path.lstrip("/"))
        if not os.path.isfile(f):
            return route.fulfill(status=404, body="")
        ctype = {"html": "text/html", "js": "text/javascript", "png": "image/png", "webmanifest": "application/manifest+json",
                 "css": "text/css", "svg": "image/svg+xml"}.get(f.rsplit(".", 1)[-1], "application/octet-stream")
        route.fulfill(status=200, content_type=ctype, body=open(f, "rb").read())

    shots = []
    with sync_playwright() as p:
        # CHROMIUM=/path/to/chrome uses an already-installed browser instead of Playwright's own
        browser = p.chromium.launch(executable_path=os.environ.get("CHROMIUM") or None)

        def page_for(**ctx):
            c = browser.new_context(service_workers="block", color_scheme="dark", **ctx)
            # dark theme; and act like the installed Home Screen app (no "Add to Home Screen" hint)
            c.add_init_script("try{localStorage.setItem('theme','dark')}catch(e){};"
                              "Object.defineProperty(navigator,'standalone',{get:()=>true})")
            c.route(f"{ORIGIN}/**", handle)
            pg = c.new_page()
            pg.goto(ORIGIN + "/")
            pg.wait_for_timeout(1500)
            return pg

        # desktop: board, then a chat open beside it
        d = page_for(viewport={"width": 1440, "height": 900}, device_scale_factor=2)
        d.click('button.tab[data-tab="status"]'); d.wait_for_timeout(1000)
        d.screenshot(path=f"{OUT}/desktop-board.png"); shots.append("desktop-board")
        d.click('button.tab[data-tab="chats"]'); d.wait_for_timeout(600)
        d.goto(ORIGIN + "/#s=" + SESSIONS[0]["session_id"]); d.wait_for_timeout(1500)
        d.evaluate(OPEN_EDIT); d.wait_for_timeout(300)
        d.screenshot(path=f"{OUT}/desktop-chat.png"); shots.append("desktop-chat")

        iphone = dict(viewport={"width": 390, "height": 844}, device_scale_factor=3, is_mobile=True, has_touch=True,
                      user_agent="Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1")
        m = page_for(**iphone)
        m.screenshot(path=f"{OUT}/phone-chats.png"); shots.append("phone-chats")
        for name, i in (("phone-approval", 0), ("phone-question", 1), ("phone-shell", 5)):
            m.goto(ORIGIN + "/#s=" + SESSIONS[i]["session_id"]); m.wait_for_timeout(1500)
            m.evaluate(OPEN_EDIT); m.wait_for_timeout(300)
            m.screenshot(path=f"{OUT}/{name}.png"); shots.append(name)
            m.goto(ORIGIN + "/"); m.wait_for_timeout(800)
        browser.close()
    hero()
    social()
    shots += ["hero", "social-preview"]
    print("wrote", ", ".join(shots), "to", OUT)


def hero():
    """Desktop chat with the phone approval screen in front of it: the picture at the top of the README."""
    from PIL import Image, ImageDraw, ImageFilter
    desk = Image.open(f"{OUT}/desktop-chat.png").convert("RGBA")
    phone = Image.open(f"{OUT}/phone-approval.png").convert("RGBA")
    W, H = 3000, 1900
    canvas = Image.new("RGBA", (W, H), (0, 0, 0, 0))

    def framed(img, width, radius, border):
        img = img.resize((width, round(img.height * width / img.width)), Image.LANCZOS)
        w, h = img.width + 2 * border, img.height + 2 * border
        frame = Image.new("RGBA", (w, h), (0, 0, 0, 0))
        ImageDraw.Draw(frame).rounded_rectangle((0, 0, w - 1, h - 1), radius + border, fill=(40, 42, 48, 255))
        mask = Image.new("L", img.size, 0)
        ImageDraw.Draw(mask).rounded_rectangle((0, 0, img.width - 1, img.height - 1), radius, fill=255)
        frame.paste(img, (border, border), mask)
        return frame

    def shadowed(img, at):
        sh = Image.new("RGBA", canvas.size, (0, 0, 0, 0))
        m = Image.new("RGBA", img.size, (0, 0, 0, 150))
        sh.paste(m, (at[0] + 10, at[1] + 24), img)
        canvas.alpha_composite(sh.filter(ImageFilter.GaussianBlur(28)))
        canvas.alpha_composite(img, at)

    d = framed(desk, 2500, 24, 6)
    shadowed(d, (40, 60))
    p = framed(phone, 760, 70, 14)
    shadowed(p, (W - p.width - 40, H - p.height - 30))
    canvas.save(f"{OUT}/hero.png", optimize=True)


def social():
    """GitHub social preview (Settings → General → Social preview): 1280x640, under 1 MB."""
    from PIL import Image, ImageDraw, ImageFont
    W, H = 1280, 640
    c = Image.new("RGB", (W, H), (21, 22, 26))
    hero = Image.open(f"{OUT}/hero.png").convert("RGBA")
    hero.thumbnail((830, 600), Image.LANCZOS)
    c.paste(hero, (W - hero.width - 24, (H - hero.height) // 2), hero)

    def font(size, bold=False):
        for f in ("/System/Library/Fonts/SFNS.ttf", "/System/Library/Fonts/Helvetica.ttc", "DejaVuSans-Bold.ttf" if bold else "DejaVuSans.ttf"):
            try:
                ft = ImageFont.truetype(f, size)
                if bold and f.endswith("SFNS.ttf"):
                    ft.set_variation_by_name("Bold")
                return ft
            except Exception:
                continue
        return ImageFont.load_default()

    dr = ImageDraw.Draw(c)
    x = 48
    dr.text((x, 200), "Hailback", font=font(64, True), fill=(240, 240, 242))
    y = 290
    for line in ("Answer your terminal", "AI coding agents", "from anywhere."):
        dr.text((x, y), line, font=font(30), fill=(190, 192, 198)); y += 40
    dr.text((x, y + 26), "Claude Code · Codex · Gemini · shells", font=font(20), fill=(126, 211, 158))
    dr.text((x, H - 70), "github.com/pysingh09/hailback", font=font(19), fill=(130, 134, 142))
    c.save(f"{OUT}/social-preview.png", optimize=True)


if __name__ == "__main__" and "--social" in sys.argv:
    social()
    print("wrote", f"{OUT}/social-preview.png")
elif __name__ == "__main__":
    shoot()
