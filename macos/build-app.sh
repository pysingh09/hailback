#!/bin/zsh
# Build Hailback.app (native, no webview) from this Swift package.
#   ./build-app.sh            -> build/Hailback.app
#   ./build-app.sh --install  -> also copy it to /Applications and open it
# Needs the Hailback server running on this computer (http://127.0.0.1:7788 by default; change with
#   defaults write com.hailback.mac serverURL http://127.0.0.1:7790 ).
set -eu
cd "$(dirname "$0")"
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
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSAppTransportSecurity</key><dict><key>NSAllowsLocalNetworking</key><true/></dict>
</dict></plist>
PLIST
codesign --force --deep --sign - "$app" >/dev/null 2>&1 || true  # ad-hoc signature, enough to run on this Mac
echo "built $app ($version)"

if [ "${1:-}" = "--install" ]; then
  pkill -x Hailback 2>/dev/null || true
  for _ in 1 2 3 4 5 6 7 8 9 10; do pgrep -x Hailback >/dev/null || break; sleep 0.3; done
  rm -rf /Applications/Hailback.app
  cp -R "$app" /Applications/
  open /Applications/Hailback.app
  echo "installed /Applications/Hailback.app"
fi
