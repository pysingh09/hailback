#!/bin/zsh
# Natural voices for Listen: installs the free Kokoro voice model (about 110 MB, runs on this Mac) and keeps its
# small local service running at login (launchd), restarting it if it stops.
#   ./tools/kokoro_setup.sh            install or update, then start
#   ./tools/kokoro_setup.sh uninstall  stop the service (the downloaded files stay in the folder below)
# Env: KOKORO_DIR (default ~/.cache/hailback/kokoro), KOKORO_PORT (default 8179), KOKORO_LABEL (default local.hailback-tts)
# Licenses: kokoro-onnx and onnxruntime MIT, the Kokoro model Apache-2.0.
set -eu
here="$(cd "$(dirname "$0")/.." && pwd)"
dir="${KOKORO_DIR:-$HOME/.cache/hailback/kokoro}"
port="${KOKORO_PORT:-8179}"
label="${KOKORO_LABEL:-local.hailback-tts}"
plist="$HOME/Library/LaunchAgents/$label.plist"
domain="gui/$(id -u)"
release="https://github.com/thewh1teagle/kokoro-onnx/releases/download/model-files-v1.0"

if [[ "${1:-}" == "uninstall" ]]; then
  launchctl bootout "$domain/$label" 2>/dev/null || true
  rm -f "$plist"; echo "removed $label (files kept in $dir)"; exit 0
fi

mkdir -p "$dir" "$HOME/Library/LaunchAgents" "$HOME/Library/Logs"
[[ -x "$dir/venv/bin/python" ]] || python3 -m venv "$dir/venv"
"$dir/venv/bin/pip" install -q --disable-pip-version-check kokoro-onnx
for f in kokoro-v1.0.int8.onnx voices-v1.0.bin; do
  [[ -s "$dir/$f" ]] || { echo "downloading $f…"; curl -fSL --progress-bar -o "$dir/$f.part" "$release/$f" && mv "$dir/$f.part" "$dir/$f"; }
done

log="$HOME/Library/Logs/hailback-tts.log"
cat > "$plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>$label</string>
  <key>ProgramArguments</key>
  <array>
    <string>$dir/venv/bin/python</string>
    <string>-I</string>
    <string>$here/tools/kokoro_server.py</string>
    <string>$dir</string>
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
echo "Kokoro voices: http://127.0.0.1:$port (log: $log). Hailback finds it there; set \"tts_url\" in config.json if you change the port."
