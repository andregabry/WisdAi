#!/bin/sh
set -eu
source_dir=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
work=$(mktemp -d "${TMPDIR:-/tmp}/wisdai-coordinator.XXXXXX")
trap 'rm -rf "$work"' EXIT
app="$work/Probe.app/Contents"
mkdir -p "$app/MacOS" "$app/Resources"
cp "$source_dir/Info.plist" "$app/Info.plist"
/usr/libexec/PlistBuddy -c 'Set :CFBundleIdentifier local.wisdai.coordinatorprobe' "$app/Info.plist"
/usr/libexec/PlistBuddy -c 'Set :CFBundleExecutable WisdAICoordinatorSmoke' "$app/Info.plist"

python3 - "$source_dir" "$work" <<'PY'
from pathlib import Path
import sys
source, target = map(Path, sys.argv[1:])
for path in source.glob("*.swift"):
    text = path.read_text()
    if path.name == "WisdCode.swift":
        text = text[:text.index("@main")]
    (target / path.name).write_text(text)
PY
/usr/bin/say -v Luciana -o "$work/recall.aiff" 'Qual foi o codinome que eu disse?'
/usr/bin/say -v Luciana -o "$work/project.aiff" 'Qual é o status do projeto ativo?'
/usr/bin/say -v Luciana -o "$work/other.aiff" 'Quanto é dois mais três?'
xcrun coremlcompiler compile "$source_dir/Resources/SileroV6.mlpackage" "$app/Resources"
cp "$source_dir/tests/LiveCoordinatorEndToEnd.swift" "$work/"

xcrun swiftc -D WISDAI_DIGITAL_TEST -swift-version 5 -target arm64-apple-macosx14.0 -parse-as-library \
    "$work"/*.swift -o "$app/MacOS/WisdAICoordinatorSmoke"
"$app/MacOS/WisdAICoordinatorSmoke" "$work/recall.aiff" "$work/project.aiff" "$work/other.aiff"
