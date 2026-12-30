#!/bin/sh
# The Mac voice conversation: the microphone opens after each answer, never while it speaks unless its own voice is kept out, and closes when you're done.
# Needs macOS with Swift. No sound, microphone or windows. Usage: tools/test_voice_mac.sh
set -eu
cd "$(dirname "$0")/.."
out="$(mktemp -d)"; trap 'rm -rf "$out"' EXIT
swiftc -parse-as-library macos/Sources/Hailback/VoiceControl.swift macos/Sources/Hailback/Delivery.swift tools/voice_check/talk.swift -o "$out/talk"
for n in 1 2 3 4 5; do
  mkdir "$out/home$n"; (CFFIXED_USER_HOME="$out/home$n" "$out/talk" $n > "$out/$n" 2>&1 && echo 0 > "$out/$n.rc" || echo 1 > "$out/$n.rc") &
done
wait; cat "$out/1" "$out/2" "$out/3" "$out/4" "$out/5"
if [ "$(cat "$out"/*.rc | sort -u)" = 0 ]; then exit 0; else exit 1; fi  # said outright: the old sh of macOS loses it to the trap
