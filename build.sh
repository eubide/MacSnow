#!/bin/bash
set -euo pipefail

BUNDLE_ID="com.github.eubide.MacSnow"
MIN_MACOS="14.0"

cd "$(dirname "$0")"

VERSION=$(sed -nE '1s|^// --- MacSnow ([0-9.]+),.*|\1|p' MacSnow.swift)
if [ -z "$VERSION" ]; then
    echo "First line of MacSnow.swift must read '// --- MacSnow <version>, ...'" >&2
    exit 1
fi
BUILD_NUMBER=$(git rev-list --count HEAD)

BUILD="build"
APP="$BUILD/MacSnow.app"
ZIP="$BUILD/MacSnow.app.zip"

rm -rf "$BUILD"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

for arch in arm64 x86_64; do
    swiftc -O -parse-as-library \
        -target "$arch-apple-macos$MIN_MACOS" \
        MacSnow.swift -o "$BUILD/MacSnow-$arch"
done
lipo -create "$BUILD/MacSnow-arm64" "$BUILD/MacSnow-x86_64" \
    -output "$APP/Contents/MacOS/MacSnow"
rm "$BUILD/MacSnow-arm64" "$BUILD/MacSnow-x86_64"

ICONSET="$BUILD/MacSnow.iconset"
mkdir -p "$ICONSET"
for size in 16 32 128 256 512; do
    sips -z $size $size MacSnow.png --out "$ICONSET/icon_${size}x${size}.png" >/dev/null
    double=$((size * 2))
    sips -z $double $double MacSnow.png --out "$ICONSET/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/MacSnow.icns"
rm -rf "$ICONSET"

cat > "$APP/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleExecutable</key>
    <string>MacSnow</string>
    <key>CFBundleIdentifier</key>
    <string>$BUNDLE_ID</string>
    <key>CFBundleName</key>
    <string>MacSnow</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>$VERSION</string>
    <key>CFBundleVersion</key>
    <string>$BUILD_NUMBER</string>
    <key>CFBundleIconFile</key>
    <string>MacSnow</string>
    <key>LSMinimumSystemVersion</key>
    <string>$MIN_MACOS</string>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSPrincipalClass</key>
    <string>NSApplication</string>
</dict>
</plist>
EOF

codesign --force --sign - "$APP"
ditto -c -k --norsrc --noextattr --keepParent "$APP" "$ZIP"

echo "Built $APP and $ZIP"
