#!/bin/zsh
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
FINAL_APP_DIR="$ROOT_DIR/Build/CodexControl.app"
BUILD_STAGING="$(mktemp -d)"
trap 'rm -rf "$BUILD_STAGING"' EXIT
APP_DIR="$BUILD_STAGING/CodexControl.app"
WIDGET_DIR="$APP_DIR/Contents/PlugIns/CodexControlWidget.appex"
# Public distributions default to an anonymous ad-hoc signature. Personal
# certificates are used only when explicitly requested for a private build.
SIGNING_IDENTITY="${CODE_SIGN_IDENTITY:--}"
# On this host the system `swift`/`xcrun` wrappers are arm64e while the
# installed Xcode toolchain is arm64. Prefer the normal wrappers, but fall
# back to the matching Xcode binaries when libxcrun cannot be loaded. This
# keeps packaging usable without changing the selected SDK or signing flow.
DEVELOPER_DIR_PATH="${DEVELOPER_DIR:-$(/usr/bin/xcode-select -p)}"
TOOLCHAIN_BIN="$DEVELOPER_DIR_PATH/Toolchains/XcodeDefault.xctoolchain/usr/bin"
typeset -a SWIFT_BUILD_COMMAND SWIFTC_COMMAND STRIP_COMMAND
if SDK_PATH="$(xcrun --sdk macosx --show-sdk-path 2>/dev/null)"; then
  SWIFT_BUILD_COMMAND=(swift build)
  SWIFTC_COMMAND=(xcrun --sdk macosx swiftc)
  STRIP_COMMAND=(xcrun strip)
else
  SDK_PATH="$DEVELOPER_DIR_PATH/Platforms/MacOSX.platform/Developer/SDKs/MacOSX.sdk"
  SWIFT_BUILD_COMMAND=("$TOOLCHAIN_BIN/swift-build")
  SWIFTC_COMMAND=("$TOOLCHAIN_BIN/swiftc")
  STRIP_COMMAND=("$TOOLCHAIN_BIN/strip")
fi
# The matching Xcode SwiftPM binary still consults xcrun unless SDKROOT is
# explicit. This matters on hosts whose system xcrun is arm64e while Xcode's
# toolchain is arm64.
export SDKROOT="$SDK_PATH"
typeset -a SWIFT_FLAGS BUILD_FLAGS SIGN_FLAGS
SWIFT_FLAGS=(-file-prefix-map "$ROOT_DIR=/CodexControl" -debug-prefix-map "$ROOT_DIR=/CodexControl")
if [[ -n "${TOOLCHAIN_VFS_OVERLAY:-}" ]]; then
  SWIFT_FLAGS+=(-vfsoverlay "$TOOLCHAIN_VFS_OVERLAY")
fi
if [[ -n "${TOOLCHAIN_MODULE_CACHE:-}" ]]; then
  SWIFT_FLAGS+=(-module-cache-path "$TOOLCHAIN_MODULE_CACHE")
fi
BUILD_FLAGS=(-c release --jobs 1 --scratch-path "$ROOT_DIR/.build-release")
for flag in "${SWIFT_FLAGS[@]}"; do
  BUILD_FLAGS+=(-Xswiftc "$flag")
done

cd "$ROOT_DIR"
"${SWIFT_BUILD_COMMAND[@]}" "${BUILD_FLAGS[@]}"
BIN_DIR="$("${SWIFT_BUILD_COMMAND[@]}" "${BUILD_FLAGS[@]}" --show-bin-path)"
rm -rf "$APP_DIR"
mkdir -p "$APP_DIR/Contents/MacOS" "$APP_DIR/Contents/Resources" "$APP_DIR/Contents/Helpers" "$WIDGET_DIR/Contents/MacOS"
cp "$BIN_DIR/CodexControl" "$APP_DIR/Contents/MacOS/CodexControl"
cp "$ROOT_DIR/Support/Info.plist" "$APP_DIR/Contents/Info.plist"
cp "$ROOT_DIR/Support/CodexControl.icns" "$APP_DIR/Contents/Resources/CodexControl.icns"
cp "$ROOT_DIR/LICENSE" "$APP_DIR/Contents/Resources/LICENSE.txt"
cp "$ROOT_DIR/NOTICE" "$APP_DIR/Contents/Resources/NOTICE.txt"
cp "$ROOT_DIR/Support/WidgetInfo.plist" "$WIDGET_DIR/Contents/Info.plist"

GEMINI_HELPER="$APP_DIR/Contents/Helpers/gemini-app-usage"
"${SWIFTC_COMMAND[@]}" -O -sdk "$SDK_PATH" -target "$(uname -m)-apple-macos14.0" \
  "${SWIFT_FLAGS[@]}" "$ROOT_DIR"/Support/GeminiApp/*.swift -o "$GEMINI_HELPER"
"${SWIFTC_COMMAND[@]}" -parse-as-library -application-extension -O \
  -sdk "$SDK_PATH" -target "$(uname -m)-apple-macos14.0" \
  -module-name CodexControlWidget "${SWIFT_FLAGS[@]}" \
  "$ROOT_DIR/Sources/CodexControlWidget/CodexControlWidget.swift" \
  -framework Foundation -framework SwiftUI -framework WidgetKit \
  -Xlinker -e -Xlinker _NSExtensionMain \
  -o "$WIDGET_DIR/Contents/MacOS/CodexControlWidget"

ANTIGRAVITY_HELPER="$APP_DIR/Contents/Helpers/antigravity-usage"
"${SWIFTC_COMMAND[@]}" -O -sdk "$SDK_PATH" -target "$(uname -m)-apple-macos14.0" \
  "${SWIFT_FLAGS[@]}" "$ROOT_DIR"/Support/Antigravity/*.swift -o "$ANTIGRAVITY_HELPER"

# Remove debug records and filesystem metadata before signing the distributable.
"${STRIP_COMMAND[@]}" -S "$APP_DIR/Contents/MacOS/CodexControl" "$WIDGET_DIR/Contents/MacOS/CodexControlWidget" "$GEMINI_HELPER" "$ANTIGRAVITY_HELPER"
xattr -cr "$APP_DIR"
SIGN_FLAGS=(--force --sign "$SIGNING_IDENTITY")
if [[ "$SIGNING_IDENTITY" != "-" ]]; then
  SIGN_FLAGS+=(--options runtime --timestamp)
fi
codesign "${SIGN_FLAGS[@]}" --entitlements "$ROOT_DIR/Support/Widget.entitlements" "$WIDGET_DIR"
# Keep the Accessibility designated requirement aligned with the main app so
# macOS TCC treats the embedded reader as part of the authorized application.
codesign "${SIGN_FLAGS[@]}" --identifier com.ademisler.codexcontrol "$GEMINI_HELPER"
codesign "${SIGN_FLAGS[@]}" --identifier com.ademisler.codexcontrol.antigravity-usage "$ANTIGRAVITY_HELPER"
codesign "${SIGN_FLAGS[@]}" "$APP_DIR"
codesign --verify --deep --strict "$APP_DIR"
mkdir -p "$ROOT_DIR/Build"
rm -rf "$FINAL_APP_DIR"
ditto --noextattr --norsrc "$APP_DIR" "$FINAL_APP_DIR"
codesign --verify --deep --strict "$FINAL_APP_DIR"
printf '%s\n' "$FINAL_APP_DIR"
