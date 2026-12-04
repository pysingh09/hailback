#!/bin/zsh
# Run the dashboard in the background at login (launchd), restarting it if it stops.
#   ./launchd/install.sh            install or update, then start
#   ./launchd/install.sh uninstall  stop and remove
# Env: DASH_PYTHON (python to use; default: the first python3 on PATH), DASH_PORT (default 7788),
#      DASH_LABEL (launchd label; default local.hailback).
set -eu
here="$(cd "$(dirname "$0")/.." && pwd)"
label="${DASH_LABEL:-local.hailback}"
plist="$HOME/Library/LaunchAgents/$label.plist"
domain="gui/$(id -u)"

if [[ "${1:-}" == "uninstall" ]]; then
  launchctl bootout "$domain/$label" 2>/dev/null || true
  rm -f "$plist"; echo "removed $label"; exit 0
fi

python="${DASH_PYTHON:-$(command -v python3)}"
port="${DASH_PORT:-7788}"
log="$HOME/Library/Logs/hailback.log"
mkdir -p "$HOME/Library/LaunchAgents" "$HOME/Library/Logs"
cat > "$plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>$label</string>
  <key>ProgramArguments</key>
  <array>
    <string>$python</string>
    <string>$here/server.py</string>
    <string>$port</string>
  </array>
  <key>RunAtLoad</key><true/>
  <key>KeepAlive</key><true/>
  <key>StandardOutPath</key><string>$log</string>
  <key>StandardErrorPath</key><string>$log</string>
</dict>
</plist>
EOF
launchctl bootout "$domain/$label" 2>/dev/null || true
launchctl bootstrap "$domain" "$plist"
echo "running: http://127.0.0.1:$port  (python: $python, log: $log)"
