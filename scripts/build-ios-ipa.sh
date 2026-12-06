#!/usr/bin/env bash
#
# build-ios-ipa.sh — build an UNSIGNED LabForge iOS .ipa for SideStore / AltStore.
#
# Usage: ./scripts/build-ios-ipa.sh [--version 1.4.0] [--build-number 1]
#                                   [--output dist/LabForge-iOS.ipa] [--keep-project]
#
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

VERSION="1.4.0"
BUILD_NUMBER="1"
OUTPUT="dist/LabForge-iOS.ipa"
KEEP_PROJECT=0

while [[ $# -gt 0 ]]; do
    case "$1" in
        --version)      VERSION="${2:?--version needs a value}"; shift 2 ;;
        --build-number) BUILD_NUMBER="${2:?--build-number needs a value}"; shift 2 ;;
        --output)       OUTPUT="${2:?--output needs a path}"; shift 2 ;;
        --keep-project) KEEP_PROJECT=1; shift ;;
        -h|--help)      sed -n '2,8p' "$0"; exit 0 ;;
        *) echo "Unknown argument: $1" >&2; exit 2 ;;
    esac
done

# 1. Tooling checks
if ! command -v xcodebuild >/dev/null 2>&1 || ! xcodebuild -version >/dev/null 2>&1; then
    echo "error: full Xcode is required (xcodebuild not usable)." >&2
    echo "       Install Xcode from the App Store, then: sudo xcode-select -s /Applications/Xcode.app" >&2
    exit 1
fi
if ! command -v xcodegen >/dev/null 2>&1; then
    echo "error: XcodeGen is not installed. Run: brew install xcodegen" >&2
    exit 1
fi

STAGING="$(mktemp -d "${TMPDIR:-/tmp}/labforge-ios.XXXXXX")"
PROJECT="iOS/LabForgeIOS.xcodeproj"
cleanup() {
    rm -rf "$STAGING"
    if [[ "$KEEP_PROJECT" -eq 0 ]]; then
        rm -rf "$ROOT/$PROJECT"
    fi
}
trap cleanup EXIT

# 2. Full-bleed opaque 1024x1024 AppIcon
echo "==> Generating iOS AppIcon"
swift scripts/generate-icon.swift --ios-only --ios-png iOS/Resources/Assets.xcassets/AppIcon.appiconset/AppIcon-1024.png

# 3. Generate Xcode project
echo "==> Generating Xcode project (XcodeGen)"
xcodegen generate --spec iOS/project.yml --project iOS

# 4. Build (unsigned)
echo "==> Building Release for iphoneos"
xcodebuild -project "$PROJECT" \
    -scheme LabForgeIOS \
    -configuration Release \
    -sdk iphoneos \
    -destination 'generic/platform=iOS' \
    -derivedDataPath "$STAGING/DerivedData" \
    MARKETING_VERSION="$VERSION" \
    CURRENT_PROJECT_VERSION="$BUILD_NUMBER" \
    CODE_SIGNING_ALLOWED=NO \
    CODE_SIGNING_REQUIRED=NO \
    CODE_SIGN_IDENTITY="" \
    DEVELOPMENT_TEAM="" \
    build

# 5. Verify product
APP="$STAGING/DerivedData/Build/Products/Release-iphoneos/LabForge.app"
if [[ ! -d "$APP" ]]; then
    echo "error: build product not found: $APP" >&2
    exit 1
fi
[[ -f "$APP/Info.plist" ]] || { echo "error: Info.plist missing in LabForge.app" >&2; exit 1; }
[[ -x "$APP/LabForge" ]]   || { echo "error: executable LabForge missing in LabForge.app" >&2; exit 1; }

# 6. Package unsigned .ipa (Payload/LabForge.app at zip root)
echo "==> Packaging IPA"
mkdir -p "$STAGING/ipa/Payload"
ditto "$APP" "$STAGING/ipa/Payload/LabForge.app"
case "$OUTPUT" in /*) OUT_ABS="$OUTPUT" ;; *) OUT_ABS="$ROOT/$OUTPUT" ;; esac
mkdir -p "$(dirname "$OUT_ABS")"
rm -f "$OUT_ABS"
(cd "$STAGING/ipa" && zip -qry "$OUT_ABS" Payload)

# 7. Summary
SIZE="$(du -h "$OUT_ABS" | cut -f1)"
echo
echo "✓ LabForge iOS IPA built (unsigned)"
echo "  Path:    $OUT_ABS"
echo "  Size:    $SIZE"
echo "  Version: $VERSION ($BUILD_NUMBER)"
echo "  Next:    install with SideStore / AltStore / Sideloadly using a free Apple ID (it re-signs on device)."
