#!/bin/sh
set -eu
source_dir=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
work=$(mktemp -d "${TMPDIR:-/tmp}/wisdai-silero.XXXXXX")
trap 'rm -rf "$work"' EXIT
/usr/bin/say -v Luciana -o "$work/phrase.aiff" 'JARVIS, você está me ouvindo?'
/usr/bin/afconvert -f WAVE -d LEI16@16000 -c 1 "$work/phrase.aiff" "$work/phrase.wav"
xcrun coremlcompiler compile "$source_dir/Resources/SileroV6.mlpackage" "$work"
xcrun swiftc -swift-version 5 -target arm64-apple-macosx14.0 "$source_dir/WisdLiveAudioEngine.swift" \
    "$source_dir/tests/SileroSmoke.swift" -o "$work/silero-smoke"
"$work/silero-smoke" "$work/SileroV6.mlmodelc" "$work/phrase.wav"
