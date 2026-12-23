#!/usr/bin/env python3
"""Claude Code hook (UserPromptSubmit): while Hailback reads replies aloud, ask Claude to end each reply with a
line written for listening, `Voice: …`. Hailback reads that line instead of trimming the reply itself.

The Mac app creates ~/.config/hailback/voice-summary-on when "Read replies aloud" is on and removes it when it's
off; without that file this hook adds nothing. Add it to ~/.claude/settings.json:
  "hooks": {"UserPromptSubmit": [{"hooks": [{"type": "command", "command": "python3 <hailback>/tools/voice_hook.py"}]}]}
While the avatar shows (~/.config/hailback/avatar-on), it also asks Claude to set the avatar's expression (tools/feel.py).
Stdlib only.
"""
import json, os, re, sys, time

FLAG = os.path.expanduser("~/.config/hailback/voice-summary-on")
NOTE = ("Hailback reads your replies aloud right now. End your final message of this turn with one line that starts "
        "with `Voice:`: one or two short, plain sentences meant to be heard, saying what got done or found and any "
        "question you need answered. No markdown, file paths, code or numbers that only make sense on screen in that "
        "line. Keep the rest of the reply as usual.")

AVATAR_FLAG = os.path.expanduser("~/.config/hailback/avatar-on")
FEEL = os.path.join(os.path.dirname(os.path.abspath(__file__)), "feel.py")
AVATAR_NOTE = ("Hailback shows an avatar of you on screen. When how the work feels to you really changes, set its expression: "
               'python3 "{feel}" {sid} <feeling> [strength 0-1], with one of: curious, delighted, proud, amused, warm, unsure, '
               "concerned, determined. Join it to a command you are running anyway. At most a few times per task, only when "
               "something caused it, and don't mention it in your reply.")


def avatar_on():
    """The app refreshes the flag every 5 minutes; an old one means it crashed."""
    try:
        return time.time() - os.path.getmtime(AVATAR_FLAG) < 900
    except OSError:
        return False


def notes(stdin):
    out = [NOTE] if os.path.exists(FLAG) else []
    if avatar_on():
        try:
            sid = json.loads(stdin).get("session_id") or ""
        except (ValueError, AttributeError):
            sid = ""
        if re.match(r"^[0-9a-fA-F-]{36}$", str(sid)):
            out.append(AVATAR_NOTE.format(feel=FEEL, sid=sid))
    return "\n\n".join(out)


if __name__ == "__main__":
    try:
        text = notes(sys.stdin.read())
    except Exception:
        text = notes("")
    if text:
        print(json.dumps({"hookSpecificOutput": {"hookEventName": "UserPromptSubmit", "additionalContext": text}}))
