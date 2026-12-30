"""What was delivered, remembered across a restart: a request that is sent again with the same X-Hb-Req key is never done twice,
and the app can ask what became of one that got no answer. Kept: keys, times and how it went. Never the words. Stdlib only."""
import json, os, threading, time

KEEP = 86400    # seconds a key is remembered
MOST = 2000     # keys
TELLS = ("ok", "error", "queued", "sid", "tty", "said")  # what is kept of an answer
CUT = "Hailback's server stopped while it was sending this, so I can't tell if it arrived"


class Once:
    def __init__(self, path):
        self.path, self.lock = path, threading.Lock()
        self.kept = {}            # key -> {"t", "done": Event, "resp": (code, body, ctype), "cut": bool}
        self.since = time.time()  # every key from this time on is known
        self.lines = 0
        self._load()

    def _load(self):
        try:
            with open(self.path, encoding="utf-8") as f:
                rows = f.read().split("\n")
        except OSError:
            return  # nothing is known of before
        now, whole = time.time(), True
        for i, row in enumerate(rows):
            if not row:
                continue
            try:
                r = json.loads(row)
                key, t = str(r["k"]), float(r["t"])
            except (ValueError, KeyError, TypeError):
                whole = whole and i >= len(rows) - 2  # the last line may be cut off by a stop: its key has a line before it, or never got going
                continue
            if now - t > KEEP:
                continue
            e = self.kept.setdefault(key, self._entry(t, cut=True))  # begun, and no word of an end: cut off
            if isinstance(r.get("r"), dict):
                e["resp"], e["cut"] = (200, json.dumps(r["r"]), "application/json"), False
        if whole:
            self.since = now - KEEP
        self._trim()
        self._rewrite()

    @staticmethod
    def _entry(t, cut=False):
        e = {"t": t, "done": threading.Event(), "cut": cut}
        if cut:
            e["resp"] = (200, json.dumps({"ok": False, "error": CUT, "unsure": True}), "application/json")
            e["done"].set()
        return e

    def _trim(self):
        now = time.time()
        for k in sorted(self.kept, key=lambda k: self.kept[k]["t"]):
            e = self.kept[k]
            if now - e["t"] <= KEEP and len(self.kept) <= MOST:
                break
            if e["done"].is_set():
                self.since = max(self.since, e["t"])
                del self.kept[k]

    def _rewrite(self):
        rows = [{"k": k, "t": e["t"], **({} if e["cut"] or "resp" not in e else {"r": json.loads(e["resp"][1])})} for k, e in self.kept.items()]
        try:
            os.makedirs(os.path.dirname(self.path), exist_ok=True)
            with os.fdopen(os.open(self.path + ".tmp", os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600), "w", encoding="utf-8") as f:
                f.write("".join(json.dumps(r) + "\n" for r in rows))
            os.replace(self.path + ".tmp", self.path)
            self.lines = len(rows)
        except OSError:
            pass  # until a restart it's known anyway

    def _write(self, row):
        try:
            os.makedirs(os.path.dirname(self.path), exist_ok=True)
            fd = os.open(self.path, os.O_WRONLY | os.O_CREAT | os.O_APPEND, 0o600)
            with os.fdopen(fd, "a", encoding="utf-8") as f:
                f.write(json.dumps(row) + "\n")
            self.lines += 1
        except OSError:
            pass

    def claim(self, key):
        """(entry, True) the first time: do it, then finish(). Else (the first one's entry, False): its answer is there, or will be."""
        with self.lock:
            e = self.kept.get(key)
            if e:
                return e, False
            self._trim()
            if self.lines > 4 * MOST:
                self._rewrite()
            e = self.kept[key] = self._entry(time.time())
            self._write({"k": key, "t": e["t"]})  # before it is done: a stop in the middle is noticed
            return e, True

    def finish(self, key, code=500, body="", ctype="application/json"):
        with self.lock:
            e = self.kept[key]
            try:
                r = json.loads(body) if code < 500 else None  # it broke somewhere on the way: nobody knows how far it got
            except ValueError:
                r = None
            if isinstance(r, dict):
                e["resp"] = (code, body, ctype)
                self._write({"k": key, "t": e["t"], "r": {k: r[k] for k in TELLS if k in r}})
            else:
                e["cut"] = True
                e["resp"] = (200, json.dumps({"ok": False, "error": CUT, "unsure": True}), "application/json")
            e["done"].set()

    def look(self, key, at):
        """What became of a request first sent at `at`: done (with its answer), working, cut (it may have been done), unknown (it
        never came: safe to send again with this key), or expired (too long ago to know)."""
        with self.lock:
            e = self.kept.get(key)
            if not e:
                return {"state": "unknown" if at >= self.since else "expired"}
            if not e["done"].is_set():
                return {"state": "working"}
            return {"state": "cut"} if e["cut"] else {"state": "done", "resp": json.loads(e["resp"][1])}
