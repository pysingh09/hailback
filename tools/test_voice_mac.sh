#!/bin/sh
# The Mac voice conversation: the microphone opens after each answer, never while it speaks, and closes when you're done.
# Needs macOS with Swift. No sound, microphone or windows. Usage: tools/test_voice_mac.sh
set -eu
cd "$(dirname "$0")/.."
out="$(mktemp -d)"; trap 'rm -rf "$out"' EXIT; mkdir "$out/home"
swiftc -parse-as-library macos/Sources/Hailback/VoiceControl.swift tools/voice_check/talk.swift -o "$out/talk"
CFFIXED_USER_HOME="$out/home" "$out/talk"
