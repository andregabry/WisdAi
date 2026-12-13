#!/bin/sh
set -eu

if [ "$#" -lt 2 ] || [ "$#" -gt 3 ]; then
    printf 'Usage: %s <compiled arm64 codex binary> <output.dmg> [codex-code-mode-host binary]\n' "$0" >&2
    exit 2
fi

source_dir=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
repo=$(CDPATH= cd -- "$source_dir/../.." && pwd)
binary=$1
output=$2
host_binary=${3:-"$(dirname -- "$binary")/codex-code-mode-host"}
if [ -e "$output" ] || [ -L "$output" ]; then
    printf 'Output already exists: %s\n' "$output" >&2
    exit 1
fi
file "$binary" | grep -q 'Mach-O 64-bit executable arm64'
if [ -f "$host_binary" ]; then
    file "$host_binary" | grep -q 'Mach-O 64-bit executable arm64'
else
    printf 'Missing required codex-code-mode-host binary: %s\n' "$host_binary" >&2
    exit 1
fi
# Use a certificate-backed requirement when a local development identity is unambiguous.
# Set WISDAI_CODESIGN_IDENTITY to select a specific identity for subsequent builds.
signing_identity=${WISDAI_CODESIGN_IDENTITY:-}
if [ -z "$signing_identity" ]; then
    signing_identity=$(security find-identity -v -p codesigning 2>/dev/null |
        awk '/"Apple Development:/ { identity=$2; count++ } END { if (count == 1) print identity }')
fi
signing_identity=${signing_identity:--}

work=$(mktemp -d "${TMPDIR:-/tmp}/wisdai-desktop.XXXXXX")
trap 'python3 -c "import shutil, sys; shutil.rmtree(sys.argv[1])" "$work"' EXIT
app="$work/image/WisdAI.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
xcrun swiftc -swift-version 5 -target arm64-apple-macosx14.0 -parse-as-library -O \
    "$source_dir/DesktopRecovery.swift" "$source_dir/DesktopAccounts.swift" "$source_dir/DesktopModels.swift" "$source_dir/DesktopModals.swift" "$source_dir/UnifiedAgenticPipeline.swift" "$source_dir/DesktopInspector.swift" "$source_dir/WisdLiveHardwareProfile.swift" "$source_dir/WisdLivePersonality.swift" "$source_dir/WisdLiveAudioEngine.swift" "$source_dir/WisdLiveCoreBridge.swift" "$source_dir/WisdLiveCoordinator.swift" "$source_dir/WisdLiveVoiceOrb.swift" "$source_dir/WisdCode.swift" "$source_dir/DesktopPanels.swift" "$source_dir/DesktopShell.swift" "$source_dir/DesktopSettings.swift" "$source_dir/DesktopSpace.swift" -o "$app/Contents/MacOS/WisdAI"
cp -c "$binary" "$app/Contents/MacOS/codex"
xcrun strip -S -x "$app/Contents/MacOS/codex"
if [ -f "$host_binary" ]; then
    cp -c "$host_binary" "$app/Contents/MacOS/codex-code-mode-host"
    xcrun strip -S -x "$app/Contents/MacOS/codex-code-mode-host"
    codesign --force --sign "$signing_identity" "$app/Contents/MacOS/codex-code-mode-host"
fi
cp "$source_dir/Info.plist" "$app/Contents/"
git_commit=$(git -C "$repo" rev-parse HEAD 2>/dev/null || printf 'unknown')
git_branch=$(git -C "$repo" rev-parse --abbrev-ref HEAD 2>/dev/null || printf 'unknown')
build_ts=$(date -u +"%Y-%m-%dT%H:%M:%SZ")
/usr/libexec/PlistBuddy -c "Add :WisdAIGitCommit string $git_commit" "$app/Contents/Info.plist" 2>/dev/null || /usr/libexec/PlistBuddy -c "Set :WisdAIGitCommit $git_commit" "$app/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Add :WisdAIGitBranch string $git_branch" "$app/Contents/Info.plist" 2>/dev/null || /usr/libexec/PlistBuddy -c "Set :WisdAIGitBranch $git_branch" "$app/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Add :WisdAIBuildTimestamp string $build_ts" "$app/Contents/Info.plist" 2>/dev/null || /usr/libexec/PlistBuddy -c "Set :WisdAIBuildTimestamp $build_ts" "$app/Contents/Info.plist"
find "$source_dir/Resources" -maxdepth 1 -type f -exec cp {} "$app/Contents/Resources/" \;
(
    cd "$source_dir/Resources/SileroV6.mlpackage"
    shasum -a 256 -c ../SileroV6.sha256
)
xcrun coremlcompiler compile "$source_dir/Resources/SileroV6.mlpackage" "$app/Contents/Resources"
if [ -d "$source_dir/WisdAILiveRuntime" ]; then
    mkdir -p "$app/Contents/Resources/WisdAILiveRuntime"
    cp "$source_dir/WisdAILiveRuntime/"*.py "$app/Contents/Resources/WisdAILiveRuntime/" 2>/dev/null || true
fi
cp "$repo/LICENSE" "$repo/NOTICE" "$app/Contents/Resources/" 2>/dev/null || cp "$repo/codex/LICENSE" "$repo/codex/NOTICE" "$app/Contents/Resources/" 2>/dev/null || true
codesign --force --sign "$signing_identity" "$app/Contents/MacOS/codex"
codesign --force --sign "$signing_identity" "$app"
codesign --verify --deep --strict "$app"
ln -s /Applications "$work/image/Applications"
hdiutil create -srcfolder "$work/image" -volname "WisdAI Desktop" -fs HFS+ -format UDZO "$work/WisdAI.dmg"
hdiutil verify "$work/WisdAI.dmg"
mv -n "$work/WisdAI.dmg" "$output"
