#!/usr/bin/env bash
set -euo pipefail

DYLIB_NAME="libprism"
PLATFORM="${PLATFORM:-ios}"
OUT="${OUT:-build}"
FRONTEND_SRC="frontend"

case "$PLATFORM" in
  catalyst)
    SDK_NAME="macosx"
    TARGET="arm64-apple-ios15.0-macabi"
    METAL_TARGET="air64-apple-ios15.0-macabi"
    ;;
  ios)
    SDK_NAME="iphoneos"
    TARGET="arm64-apple-ios15.0"
    METAL_TARGET="air64-apple-ios15.0"
    ;;
  *) printf 'unsupported PLATFORM: %s (use ios or catalyst)\n' "$PLATFORM" >&2; exit 1 ;;
esac
SDK=$(xcrun --sdk "$SDK_NAME" --show-sdk-path)
CXXFLAGS=(-std=c++17 -target "$TARGET" -isysroot "$SDK" -fmodules -fobjc-arc
  -fvisibility=hidden -fvisibility-inlines-hidden)
if [[ "$PLATFORM" == catalyst ]]; then
  CXXFLAGS+=(-iframework "$SDK/System/iOSSupport/System/Library/Frameworks")
fi

mkdir -p "$OUT"
BUNDLE_DIR="$OUT/${DYLIB_NAME}.bundle"
rm -f "$OUT/${DYLIB_NAME}.dylib" \
  "$BUNDLE_DIR/dylib.sha256" \
  "$BUNDLE_DIR/auth.html" \
  "$BUNDLE_DIR/index.html" "$BUNDLE_DIR/server.html" \
  "$BUNDLE_DIR/app.js" "$BUNDLE_DIR/style.css"

BUILD_TMP=$(mktemp -d "$OUT/.prism-build.XXXXXX")
trap 'rm -rf "$BUILD_TMP"' EXIT
CXXFLAGS+=(-Iheaders -I.)

OBJECTS=()
for SOURCE in main.mm backend/auth/keyclient.mm backend/auth/keypanel.mm \
    backend/dispatch/PrismDispatcher.mm backend/info/info.mm \
    backend/gameinfo/gameinfo.mm backend/gameinfo/playerlist.mm backend/explorer/explorer.mm \
    backend/localplayer/localplayer.mm backend/server/server.mm backend/esp/esprenderer.mm \
    backend/aimbot/aimbot.mm backend/triggerbot/triggerbot.mm; do
  NAME="${SOURCE##*/}"
  OBJECT="$OUT/${NAME%.*}.o"
  xcrun --sdk "$SDK_NAME" clang++ "${CXXFLAGS[@]}" -o "$OBJECT" -c "$SOURCE"
  OBJECTS+=("$OBJECT")
done


mkdir -p "$BUNDLE_DIR"
cp "Resources/AppIcon.png" "$BUNDLE_DIR/"
cp -R "DexIcons" "$BUNDLE_DIR/"

xcrun --sdk "$SDK_NAME" metal -target "$METAL_TARGET" -fmodules-cache-path="$BUILD_TMP/metal-cache" \
  -c "backend/esp/espshaders.metal" -o "$OUT/espshaders.air"
xcrun --sdk "$SDK_NAME" metallib "$OUT/espshaders.air" -o "$BUNDLE_DIR/espshaders.metallib"

HTML_DIR="$BUILD_TMP/html"
mkdir -p "$HTML_DIR"
gzip -n -9 -c "$FRONTEND_SRC/index.html" > "$HTML_DIR/index.gz"
gzip -n -9 -c "backend/server/server.html" > "$HTML_DIR/server.gz"
gzip -n -9 -c "backend/auth/auth.html" > "$HTML_DIR/auth.gz"


xcrun --sdk "$SDK_NAME" clang++ "${CXXFLAGS[@]}" \
  -dynamiclib \
  -Xlinker -exported_symbols_list -Xlinker /dev/null \
  -framework WebKit \
  -framework UIKit \
  -framework CoreGraphics \
  -framework Foundation \
  -framework Security \
  -framework AuthenticationServices \
  -framework Metal \
  -framework QuartzCore \
  -framework CoreText \
  -lz \
  -Xlinker -sectcreate -Xlinker __TEXT -Xlinker __prism_index -Xlinker "$HTML_DIR/index.gz" \
  -Xlinker -sectcreate -Xlinker __TEXT -Xlinker __prism_server -Xlinker "$HTML_DIR/server.gz" \
  -Xlinker -sectcreate -Xlinker __TEXT -Xlinker __prism_auth -Xlinker "$HTML_DIR/auth.gz" \
  -o "$OUT/${DYLIB_NAME}.dylib" \
  -Xlinker -install_name \
  -Xlinker "@executable_path/Frameworks/libprism/libprism.dylib" \
  -Xlinker -rpath \
  -Xlinker /usr/lib/swift \
  -ObjC \
  "${OBJECTS[@]}"


xcrun --sdk "$SDK_NAME" strip -S -x "$OUT/${DYLIB_NAME}.dylib"
codesign -f -s - --timestamp=none "$OUT/${DYLIB_NAME}.dylib"

printf '%s\n' "$OUT/${DYLIB_NAME}.dylib (embedded frontend, server, and sign-in HTML)" "$BUNDLE_DIR (images, icons, and Metal resources)"
xcrun vtool -show-build "$OUT/${DYLIB_NAME}.dylib"
