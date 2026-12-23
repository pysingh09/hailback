"""How a chat's agent says it feels, for the Mac app's avatar. One small file per chat, written by tools/feel.py and
read by the server. Stdlib only."""
import json, os, re, time

DIR = os.path.expanduser("~/.config/hailback/feelings")
NAMES = ("curious", "delighted", "proud", "amused", "warm", "unsure", "concerned", "determined")
KEEP_S = 86400
_SID = re.compile(r"^[0-9a-fA-F-]{36}$")


def write(sid, name, strength=0.8):
    """Saves the feeling; False (and nothing written) for an unknown feeling, a bad id or a bad strength."""
    try:
        strength = float(strength)
    except (TypeError, ValueError):
        return False
    if name not in NAMES or not _SID.match(sid or "") or not 0 < strength <= 1:
        return False
    os.makedirs(DIR, exist_ok=True)
    now = time.time()
    for f in os.listdir(DIR):  # chats that ended
        p = os.path.join(DIR, f)
        try:
            if now - os.path.getmtime(p) > KEEP_S:
                os.remove(p)
        except OSError:
            pass
    path = os.path.join(DIR, sid + ".json")
    tmp = f"{path}.{os.getpid()}.tmp"
    with open(tmp, "w") as f:
        json.dump({"name": name, "strength": strength, "at": now}, f)
    os.replace(tmp, path)
    return True


def read(sid):
    """{"name", "strength", "at"} or None; a missing, damaged or unknown one is None."""
    if not _SID.match(sid or ""):
        return None
    try:
        with open(os.path.join(DIR, sid + ".json")) as f:
            d = json.load(f)
        out = {"name": d["name"], "strength": float(d["strength"]), "at": float(d["at"])}
    except (OSError, ValueError, KeyError, TypeError):
        return None
    return out if out["name"] in NAMES and 0 < out["strength"] <= 1 else None
