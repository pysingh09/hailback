#!/bin/sh
# The Mac avatar: one right mood from many chats, a window that drags, clicks and closes, keeps out of the way, and easy on the eyes.
# Needs macOS with Swift. Usage: tools/test_avatar_mac.sh [picture.png]  (also saves picture-light.png)
set -eu
cd "$(dirname "$0")/.."
src=macos/Sources/Hailback; out="$(mktemp -d)"; trap 'rm -rf "$out"' EXIT
swiftc -parse-as-library "$src/AvatarMood.swift" tools/avatar_check/mood.swift -o "$out/mood"
swiftc -parse-as-library "$src/AvatarDodge.swift" tools/avatar_check/dodge.swift -o "$out/dodge"
swiftc -parse-as-library "$src/AvatarMood.swift" "$src/AvatarRenderer.swift" "$src/AvatarDodge.swift" "$src/AvatarPanel.swift" tools/avatar_check/panel.swift -o "$out/panel"
swiftc -O -parse-as-library "$src/AvatarMood.swift" "$src/AvatarRenderer.swift" tools/avatar_check/comfort.swift -o "$out/comfort"
"$out/mood"
"$out/dodge"
mkdir "$out/home"; CFFIXED_USER_HOME="$out/home" "$out/panel"  # its own home: your avatar switch stays as it is
"$out/comfort" "$@" & dark=$!   # both themes at once
"$out/comfort" --day ${1:+"${1%.png}-light.png"}; wait $dark
