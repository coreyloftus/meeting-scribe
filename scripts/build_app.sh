#!/bin/bash
# Build MeetingScribe.app from the Swift package in app/ (personal, unsigned build).
#   bash scripts/build_app.sh [--dev] [--install]   # --dev skips -O; --install copies to /Applications
set -euo pipefail

MODE="release"
OPT_FLAG="-O"
DO_INSTALL=0
for arg in "$@"; do
    case "$arg" in
        --dev|--debug)
            MODE="debug"
            OPT_FLAG="-Onone"
            ;;
        --release)
            MODE="release"
            OPT_FLAG="-O"
            ;;
        --install)
            DO_INSTALL=1
            ;;
        *)
            echo "Usage: $0 [--dev|--release] [--install]" >&2
            exit 1
            ;;
    esac
done

REPO="$(cd "$(dirname "$0")/.." && pwd)"
APP_SRC="$REPO/app"
OUT="$APP_SRC/dist/MeetingScribe.app"
JOBS="$(sysctl -n hw.ncpu 2>/dev/null || echo 4)"

# Compile with swiftc directly — no SwiftPM needed (the app has no external
# dependencies, and bare CommandLineTools' SwiftPM manifest lib can be broken).
echo "→ swiftc incremental (${MODE}, -j${JOBS})…"
# CommandLineTools' macOS 27 SDK needs a SwiftUI macro plugin it doesn't ship; use the 26 SDK.
CLT=/Library/Developer/CommandLineTools
if [ -z "${SDKROOT:-}" ] && [ "$(xcode-select -p)" = "$CLT" ] && [ -d "$CLT/SDKs/MacOSX26.sdk" ]; then
    export SDKROOT="$CLT/SDKs/MacOSX26.sdk"
fi
BUILD_DIR="$APP_SRC/.build/inc-${MODE}"
OBJ_DIR="$BUILD_DIR/obj"
OFM="$BUILD_DIR/output-file-map.json"
mkdir -p "$OBJ_DIR"
BIN="$BUILD_DIR/MeetingScribe"

SWIFT_FILES=()
while IFS= read -r file; do
    SWIFT_FILES+=("$file")
done < <(find "$APP_SRC/Sources/MeetingScribe" -maxdepth 1 -name '*.swift' | sort)

{
    printf '{\n  "": {"swift-dependencies": "%s/master.swiftdeps"}' "$BUILD_DIR"
    idx=0
    for file in "${SWIFT_FILES[@]}"; do
        printf ',\n  "%s": {"object": "%s/%d.o", "dependencies": "%s/%d.d", "swift-dependencies": "%s/%d.swiftdeps"}' \
            "$file" "$OBJ_DIR" "$idx" "$OBJ_DIR" "$idx" "$OBJ_DIR" "$idx"
        idx=$((idx + 1))
    done
    printf '\n}\n'
} > "$OFM"

if ! swiftc -incremental -output-file-map "$OFM" \
    "$OPT_FLAG" -j "$JOBS" -parse-as-library \
    -target arm64-apple-macos14.0 \
    -module-name MeetingScribe \
    "${SWIFT_FILES[@]}" \
    -o "$BIN"; then
    echo "→ incremental compile failed; retrying clean swiftc…"
    rm -rf "$OBJ_DIR" "$BUILD_DIR/master.swiftdeps"
    mkdir -p "$OBJ_DIR"
    swiftc "$OPT_FLAG" -j "$JOBS" -parse-as-library \
        -target arm64-apple-macos14.0 \
        -module-name MeetingScribe \
        "${SWIFT_FILES[@]}" \
        -o "$BIN"
fi

echo "→ assembling bundle at $OUT"
rm -rf "$OUT"
mkdir -p "$OUT/Contents/MacOS" "$OUT/Contents/Resources"
cp -X "$BIN" "$OUT/Contents/MacOS/MeetingScribe"
# Generated once by scripts/make_icon.sh and committed.
cp -X "$APP_SRC/Resources/AppIcon.icns" "$OUT/Contents/Resources/AppIcon.icns"

cat > "$OUT/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key>              <string>Meeting Scribe</string>
    <key>CFBundleDisplayName</key>       <string>Meeting Scribe</string>
    <key>CFBundleIdentifier</key>        <string>com.meetingscribe.app</string>
    <key>CFBundleVersion</key>           <string>0.2.0</string>
    <key>CFBundleShortVersionString</key><string>0.2.0</string>
    <key>CFBundleExecutable</key>        <string>MeetingScribe</string>
    <key>CFBundlePackageType</key>       <string>APPL</string>
    <key>LSMinimumSystemVersion</key>    <string>14.0</string>
    <!-- Required whenever the app spawns scribed itself: ffmpeg captures the
         mic as a child of the daemon, so TCC attributes the request to this
         bundle. With no usage string macOS KILLS the requesting process instead
         of prompting — and Microphone has no "+" button in System Settings, so
         there is no way to grant it by hand. Symptom: ffmpeg exits instantly,
         logging only its banner and no error at all. (Under launchd the daemon
         is a child of launchd, not of us, and carries its own grant.) -->
    <key>NSMicrophoneUsageDescription</key>
    <string>Meeting Scribe records your microphone to transcribe meetings.</string>
    <key>NSCalendarsFullAccessUsageDescription</key>
    <string>Meeting Scribe reads calendar event titles and attendees to recommend folders for your meetings.</string>
    <key>NSCalendarsUsageDescription</key>
    <string>Meeting Scribe reads calendar event titles and attendees to recommend folders for your meetings.</string>
    <key>CFBundleIconFile</key>          <string>AppIcon</string>
    <key>NSHighResolutionCapable</key>   <true/>
</dict>
</plist>
PLIST

# Clear Finder/iCloud extended attributes that break codesign on rebuilds.
xattr -cr "$OUT" 2>/dev/null || true

# Sign with the stable local identity. Not cosmetic — see scripts/signing.sh.
# shellcheck source=scripts/signing.sh
source "$REPO/scripts/signing.sh"
sign_with_local_identity "$OUT"

if [[ "$DO_INSTALL" -eq 1 ]]; then
    echo "→ installing to /Applications"
    rm -rf "/Applications/MeetingScribe.app"
    cp -R "$OUT" "/Applications/MeetingScribe.app"
fi

echo "✓ built: $OUT"
