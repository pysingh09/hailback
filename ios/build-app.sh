#!/bin/bash
# Builds the iPhone app and, with --install, installs it on a connected iPhone (USB or same Wi-Fi), no App Store.
# Needs Xcode, xcodegen (brew install xcodegen) and an Apple developer account signed in to Xcode.
# Team: HB_TEAM, else the team of your Apple Development certificate. Bundle id: HB_BUNDLE_ID (default dev.hailback.ios).
set -euo pipefail
cd "$(dirname "$0")"
command -v xcodegen >/dev/null || { echo "install xcodegen first: brew install xcodegen"; exit 1; }
TEAM="${HB_TEAM:-$(security find-certificate -a -c "Apple Development" -p 2>/dev/null \
  | openssl x509 -noout -subject 2>/dev/null | sed -n 's/.*OU *= *\([A-Z0-9]\{10\}\).*/\1/p' | head -1)}"
[ -n "$TEAM" ] || { echo "no Apple Development certificate found; set HB_TEAM=<your team id>"; exit 1; }
xcodegen generate --quiet
xcodebuild -project Hailback.xcodeproj -scheme Hailback -configuration Release -destination 'generic/platform=iOS' \
  -derivedDataPath build -allowProvisioningUpdates -skipPackagePluginValidation DEVELOPMENT_TEAM="$TEAM" \
  ${HB_BUNDLE_ID:+HB_BUNDLE_ID="$HB_BUNDLE_ID"} -quiet build
APP=build/Build/Products/Release-iphoneos/Hailback.app
echo "built $APP (team $TEAM)"
if [ "${1:-}" = "--install" ]; then
  DEV="${HB_DEVICE:-$(xcrun devicectl list devices 2>/dev/null | awk '/iPhone/ && !/simulated/ && / (available|connected) / {for(i=1;i<=NF;i++) if ($i ~ /^[0-9A-F-]{25,36}$/) {print $i; exit}}')}"
  [ -n "$DEV" ] || { echo "no iPhone found: connect it (unlocked, trusted), or set HB_DEVICE"; exit 1; }
  xcrun devicectl device install app --device "$DEV" "$APP"
  xcrun devicectl device process launch --device "$DEV" "$(defaults read "$PWD/$APP/Info" CFBundleIdentifier)" || true
fi
