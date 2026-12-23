#!/usr/bin/env python3
"""An agent sets how it feels right now, for Hailback's avatar: feel.py <session id> <feeling> [strength 0-1]"""
import os, sys

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
import feelings  # noqa: E402

if __name__ == "__main__":
    a = sys.argv[1:]
    if len(a) not in (2, 3) or not feelings.write(*a):
        sys.exit("usage: feel.py <session id> <" + "|".join(feelings.NAMES) + "> [strength 0-1]")
