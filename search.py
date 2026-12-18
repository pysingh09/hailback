"""Search across chats: your messages and Claude's replies in every Claude Code transcript
(~/.claude/projects/*/<id>.jsonl). Tool calls and their output are left out.

Transcripts are gigabytes, mostly tool output, so searching them directly is slow. Instead a small text index is
kept (one file per chat, only the messages) in ~/.cache/hailback/search. Transcripts only grow, so each update reads
just what was added since the last one; the first build reads everything once. Stdlib only.
"""
import glob, json, os, re, threading

MAX_LINE = 2_000_000  # longer lines are screenshots or huge tool output, never a message worth finding
INDEX_VERSION = 1
_lock = threading.Lock()
_MSG = re.compile(r'"type":\s*"(?:user|assistant)"')
_TITLE = re.compile(r'"type":\s*"(?:ai|custom)-title"')


def _text_blocks(content):
    if isinstance(content, str):
        return [content]
    return [b.get("text", "") for b in content or [] if isinstance(b, dict) and b.get("type") == "text"]


def _snippet(text, m, width=90):
    a, b = max(0, m.start() - width), min(len(text), m.end() + width)
    s = re.sub(r"\s+", " ", text[a:b]).strip()
    return ("…" if a else "") + s + ("…" if b < len(text) else "")


def _ts_key(ts):
    from datetime import datetime
    try:
        return datetime.fromisoformat(ts.replace("Z", "+00:00")).timestamp()
    except Exception:
        return 0.0


class Index:
    def __init__(self, proj_dir, index_dir, clean=lambda t: t.strip(), skip=()):
        self.proj_dir, self.dir, self.clean, self.skip = proj_dir, index_dir, clean, tuple(skip)
        self.meta_path = os.path.join(index_dir, "meta.json")
        self.meta = {}  # session id -> {offset, size, mtime, title, custom, cwd}
        try:
            m = json.load(open(self.meta_path))
            if m.get("v") == INDEX_VERSION:
                self.meta = m.get("chats", {})
        except Exception:
            pass

    def _save(self):
        tmp = self.meta_path + ".tmp"
        with open(tmp, "w") as f:
            json.dump({"v": INDEX_VERSION, "chats": self.meta}, f)
        os.replace(tmp, self.meta_path)

    def _messages(self, line, m):
        """The messages in one transcript line (and its title / folder, kept in m)."""
        if len(line) > MAX_LINE:
            return []
        if _TITLE.search(line):
            try:
                e = json.loads(line)
                if e.get("type") == "custom-title" and e.get("customTitle"):
                    m["custom"] = e["customTitle"]
                elif e.get("type") == "ai-title" and e.get("aiTitle"):
                    m["title"] = e["aiTitle"]
            except Exception:
                pass
            return []
        if '"tool_result"' in line or not _MSG.search(line):  # unescaped quotes: a real tool result, never a message
            return []
        try:
            e = json.loads(line)
        except Exception:
            return []
        t = e.get("type")
        if t not in ("user", "assistant") or e.get("isMeta") or e.get("isSidechain"):
            return []
        if not m.get("cwd") and e.get("cwd"):
            m["cwd"] = e["cwd"]
        content = (e.get("message") or {}).get("content")
        ts = e.get("timestamp", "")
        if t == "user":
            if isinstance(content, list) and any(isinstance(b, dict) and b.get("type") == "tool_result" for b in content):
                return []
            text = self.clean("\n".join(_text_blocks(content)))
            if not text or text.startswith(self.skip) or text.startswith("This session is being continued"):
                return []
            return [{"r": "you", "t": ts, "x": text[:20000]}]
        return [{"r": "claude", "t": ts, "x": x.strip()[:40000]} for x in _text_blocks(content) if x.strip()]

    def _update_one(self, path):
        sid = os.path.basename(path)[:-len(".jsonl")]
        try:
            st = os.stat(path)
        except OSError:
            return
        m = self.meta.get(sid)
        if m and m.get("path") == path and m["size"] == st.st_size and m["mtime"] == st.st_mtime:
            return
        out = os.path.join(self.dir, sid + ".jsonl")
        if not m or m.get("path") != path or st.st_size < m.get("offset", 0):  # new, moved or rewritten: start over
            m = {"path": path, "offset": 0, "title": "", "custom": "", "cwd": ""}
            mode = "w"
        else:
            mode = "a"
        with open(path, "rb") as f:
            f.seek(m["offset"])
            data = f.read()
        end = data.rfind(b"\n") + 1  # a half-written last line waits for the next update
        rows = []
        for line in data[:end].decode("utf-8", "ignore").splitlines():
            rows += self._messages(line, m)
        with open(out, mode, encoding="utf-8") as f:
            for r in rows:
                f.write(json.dumps(r, ensure_ascii=False) + "\n")
        m.update(offset=m["offset"] + end, size=st.st_size, mtime=st.st_mtime)
        self.meta[sid] = m

    def update(self):
        """Brings the index up to date with the transcripts (only what changed)."""
        with _lock:
            os.makedirs(self.dir, exist_ok=True)
            paths = glob.glob(os.path.join(self.proj_dir, "*", "*.jsonl"))
            for p in paths:
                self._update_one(p)
            alive = {os.path.basename(p)[:-len(".jsonl")] for p in paths}
            for sid in [s for s in self.meta if s not in alive]:  # transcript deleted: forget it
                self.meta.pop(sid, None)
                try:
                    os.remove(os.path.join(self.dir, sid + ".jsonl"))
                except OSError:
                    pass
            self._save()

    def search(self, q, live=None, limit=40, per_chat=5):
        """Chats whose messages contain `q` (case-insensitive): open tabs first, then newest first.

        live: {session_id: title} of the chats running now; those are marked open and keep their tab's name."""
        q = (q or "").strip()
        if len(q) < 2:
            return []
        self.update()
        live = live or {}
        rx = re.compile(re.escape(q), re.I)
        raw = re.compile(re.escape(json.dumps(q, ensure_ascii=False)[1:-1]), re.I)  # as written in the index's JSON
        out = []
        for sid, m in sorted(self.meta.items(), key=lambda kv: -kv[1].get("mtime", 0)):
            hits = []
            try:
                fh = open(os.path.join(self.dir, sid + ".jsonl"), encoding="utf-8")
            except OSError:
                continue
            with fh:
                for line in fh:
                    if not raw.search(line):
                        continue
                    try:
                        r = json.loads(line)
                    except Exception:
                        continue
                    mt = rx.search(r["x"])
                    if mt:
                        hits.append({"role": r["r"], "ts": r["t"], "snippet": _snippet(r["x"], mt), "text": r["x"]})
            if not hits:
                continue
            hits.sort(key=lambda h: h["ts"], reverse=True)
            out.append({"session_id": sid, "title": live.get(sid) or m.get("custom") or m.get("title")
                        or os.path.basename(m.get("cwd", "")) or "Chat",
                        "cwd": m.get("cwd", ""), "open": sid in live, "ts": hits[0]["ts"], "count": len(hits),
                        "hits": hits[:per_chat]})
            if len(out) >= limit:
                break
        out.sort(key=lambda c: (not c["open"], -_ts_key(c["ts"])))
        return out
