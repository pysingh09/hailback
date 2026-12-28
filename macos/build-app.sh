#!/bin/zsh
# Build Hailback.app (native, no webview) from this Swift package.
#   ./build-app.sh            -> build/Hailback.app
#   ./build-app.sh --install  -> also copy it to /Applications and open it
# Needs the Hailback server running on this computer (http://127.0.0.1:7788 by default; change with
#   defaults write com.hailback.mac serverURL http://127.0.0.1:7790 ).
set -eu
cd "$(dirname "$0")"

# One installed app, one source: main. On 2026-12-27 a build from an older main replaced an app built from an
# unmerged branch, and its features disappeared. So --install needs an up-to-date main with nothing uncommitted.
# To try a branch before merging it: --install --unmerged. While that branch exists, main won't replace it.
branch=$(git -C .. rev-parse --abbrev-ref HEAD 2>/dev/null || echo unknown)
if [ "${1:-}" = "--install" ] && [ "${2:-}" != "--unmerged" ]; then
  stop() { echo "not installed: $1" >&2; exit 1; }
  git -C .. fetch -q origin main || stop "can't reach GitHub to check that main is up to date"
  [ "$(git -C .. rev-parse HEAD)" = "$(git -C .. rev-parse origin/main)" ] || stop "this folder ($branch) isn't the latest main. Merge first, or add --unmerged to try it"
  [ -z "$(git -C .. status --porcelain --untracked-files=no)" ] || stop "there are uncommitted changes. Merge them first, or add --unmerged to try them"
  was=$(plutil -extract HBBranch raw /Applications/Hailback.app/Contents/Info.plist 2>/dev/null) || was=main
  if [ "$was" != main ] && git -C .. show-ref --verify --quiet "refs/heads/$was"; then
    stop "the installed app has unmerged work from branch $was. Merge that branch and delete it first"
  fi
fi
swift build -c release
bin="$(swift build -c release --show-bin-path)/Hailback"
app="build/Hailback.app"
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$bin" "$app/Contents/MacOS/Hailback"

# icon from the web app's icon
set="build/Hailback.iconset"
rm -rf "$set"; mkdir -p "$set"
for s in 16 32 64 128 256 512; do
  sips -z $s $s ../icons/icon-512.png --out "$set/icon_${s}x${s}.png" >/dev/null
  d=$((s * 2)); [ $d -le 512 ] && sips -z $d $d ../icons/icon-512.png --out "$set/icon_${s}x${s}@2x.png" >/dev/null  # privacy-ok: icon name, not an email
done
cp ../icons/icon-512.png "$set/icon_512x512@2x.png"  # privacy-ok: icon name, not an email
iconutil -c icns "$set" -o "$app/Contents/Resources/Hailback.icns"
rm -rf "$set"
# notification sounds: needs you / finished (macOS system sounds, bundled so notifications can name them)
cp /System/Library/Sounds/Glass.aiff /System/Library/Sounds/Hero.aiff "$app/Contents/Resources/"

version=$(git -C .. describe --tags --always 2>/dev/null || echo dev)
cat > "$app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleName</key><string>Hailback</string>
  <key>CFBundleDisplayName</key><string>Hailback</string>
  <key>CFBundleIdentifier</key><string>com.hailback.mac</string>
  <key>CFBundleExecutable</key><string>Hailback</string>
  <key>CFBundleIconFile</key><string>Hailback</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>${version}</string>
  <key>CFBundleVersion</key><string>${version}</string>
  <key>HBBranch</key><string>${branch}</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSMicrophoneUsageDescription</key><string>Dictate into a chat (⇧⌘D) or talk to Hailback (while you hold its key); your speech is turned into text on this Mac.</string>
  <key>NSAppTransportSecurity</key><dict><key>NSAllowsLocalNetworking</key><true/></dict>
</dict></plist>
PLIST
# Sign with your Apple Development certificate when there is one (macOS only allows notifications for a
# properly signed app); otherwise an ad-hoc signature, which runs but can't notify. Override: SIGN_ID=...
ents="$(mktemp -t hailback-ents).plist"  # hardened runtime: dictation and voice control need this to record
cat > "$ents" <<ENTS
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict><key>com.apple.security.device.audio-input</key><true/></dict></plist>
ENTS
id="${SIGN_ID:-$(security find-identity -v -p codesigning 2>/dev/null | awk -F'"' '/Apple Development|Developer ID Application/ {print $2; exit}')}"
if [ -n "$id" ] && codesign --force --deep --options runtime --entitlements "$ents" --sign "$id" "$app" >/dev/null 2>&1; then
  echo "signed with: $id"
else
  codesign --force --deep --sign - "$app" >/dev/null 2>&1 || true
  echo "signed ad-hoc (no certificate): notifications won't be allowed"
fi
echo "built $app ($version)"

if [ "${1:-}" = "--install" ]; then
  pkill -x Hailback 2>/dev/null || true
  for _ in 1 2 3 4 5 6 7 8 9 10; do pgrep -x Hailback >/dev/null || break; sleep 0.3; done
  rm -rf /Applications/Hailback.app
  cp -R "$app" /Applications/
  open /Applications/Hailback.app
  echo "installed /Applications/Hailback.app"
fi
