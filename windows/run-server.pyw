"""Runs Hailback in the background on Windows (pythonw: no console window), logging to a file.
Started at sign-in by the task that windows/install-service.ps1 registers.
  pythonw windows\\run-server.pyw [port]
Log: %LOCALAPPDATA%\\Hailback\\hailback.log (the previous one is kept as hailback.old.log)."""
import os
import runpy
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
log_dir = os.path.join(os.environ.get("LOCALAPPDATA") or os.path.expanduser("~"), "Hailback")
os.makedirs(log_dir, exist_ok=True)
log = os.path.join(log_dir, "hailback.log")
if os.path.exists(log) and os.path.getsize(log) > 5_000_000:
    os.replace(log, os.path.join(log_dir, "hailback.old.log"))
sys.stdout = sys.stderr = open(log, "a", buffering=1, encoding="utf-8", errors="replace")
os.chdir(ROOT)
sys.path.insert(0, ROOT)
sys.argv = [os.path.join(ROOT, "server.py")] + sys.argv[1:]
runpy.run_path(sys.argv[0], run_name="__main__")
