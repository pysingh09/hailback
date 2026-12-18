#!/usr/bin/env python3
"""Claude Code hook (UserPromptSubmit): while Hailback reads replies aloud, ask Claude to end each reply with a
line written for listening, `Voice: …`. Hailback reads that line instead of trimming the reply itself.

The Mac app creates ~/.config/hailback/voice-summary-on when "Read replies aloud" is on and removes it when it's
off; without that file this hook adds nothing. Add it to ~/.claude/settings.json:
  "hooks": {"UserPromptSubmit": [{"hooks": [{"type": "command", "command": "python3 <hailback>/tools/voice_hook.py"}]}]}
Stdlib only.
"""
import json, os, sys

FLAG = os.path.expanduser("~/.config/hailback/voice-summary-on")
NOTE = ("Hailback reads your replies aloud right now. End your final message of this turn with one line that starts "
        "with `Voice:`: one or two short, plain sentences meant to be heard, saying what got done or found and any "
        "question you need answered. No markdown, file paths, code or numbers that only make sense on screen in that "
        "line. Keep the rest of the reply as usual.")

if __name__ == "__main__":
    try:
        sys.stdin.read()  # the hook's input; not needed
    except Exception:
        pass
    if os.path.exists(FLAG):
        print(json.dumps({"hookSpecificOutput": {"hookEventName": "UserPromptSubmit", "additionalContext": NOTE}}))
