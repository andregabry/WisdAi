#!/bin/sh
set -eu
test "$#" -eq 1
python_dir=$(CDPATH= cd -- "$(dirname -- "$1")" && pwd)
python="$python_dir/$(basename -- "$1")"
source_dir=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
work=$(mktemp -d "${TMPDIR:-/tmp}/wisdai-digital-e2e.XXXXXX")
trap 'rm -rf "$work"' EXIT
app="$work/Probe.app/Contents"
mkdir -p "$app/MacOS" "$app/Resources"
cp "$source_dir/Info.plist" "$app/Info.plist"
/usr/libexec/PlistBuddy -c 'Set :CFBundleIdentifier local.wisdai.captureprobe' "$app/Info.plist"
/usr/bin/say -v Luciana -o "$work/question.aiff" 'JARVIS, você está me ouvindo?'
/usr/bin/afconvert -f WAVE -d LEI16@16000 -c 1 "$work/question.aiff" "$work/question.wav"
xcrun coremlcompiler compile "$source_dir/Resources/SileroV6.mlpackage" "$app/Resources"
xcrun swiftc -swift-version 5 -target arm64-apple-macosx14.0 "$source_dir/WisdLiveAudioEngine.swift" \
    "$source_dir/tests/LiveDigitalEndToEnd.swift" -o "$app/MacOS/WisdAI"
"$app/MacOS/WisdAI" "$python" "$source_dir/tests/live-digital-bridge.py" \
    "$source_dir/WisdAILiveRuntime/live_server.py" "$work/question.wav"
