#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
CONFIG="${1:-release}"
APP_NAME="Vigil"
BUILD_DIR="$ROOT_DIR/build"
APP_BUNDLE="$BUILD_DIR/$APP_NAME.app"
CONTENTS_DIR="$APP_BUNDLE/Contents"
MACOS_DIR="$CONTENTS_DIR/MacOS"
RESOURCES_DIR="$CONTENTS_DIR/Resources"

echo "[1/4] Building Swift executable ($CONFIG)..."
cd "$ROOT_DIR"
swift build -c "$CONFIG" --product Vigil

BIN_PATH="$(swift build -c "$CONFIG" --show-bin-path)/Vigil"
if [[ ! -f "$BIN_PATH" ]]; then
  echo "Error: built binary not found at $BIN_PATH" >&2
  exit 1
fi

echo "[2/4] Generating AppIcon.icns..."
ICONSET_DIR="$BUILD_DIR/Vigil.iconset"
rm -rf "$ICONSET_DIR"
mkdir -p "$ICONSET_DIR"
swift - "$ICONSET_DIR" << 'SWIFT'
import AppKit
import Foundation

let outDir = CommandLine.arguments[1]
let sizes: [(String, Int)] = [
    ("icon_16x16.png", 16),
    ("icon_16x16@2x.png", 32),
    ("icon_32x32.png", 32),
    ("icon_32x32@2x.png", 64),
    ("icon_128x128.png", 128),
    ("icon_128x128@2x.png", 256),
    ("icon_256x256.png", 256),
    ("icon_256x256@2x.png", 512),
    ("icon_512x512.png", 512),
    ("icon_512x512@2x.png", 1024)
]

for (filename, px) in sizes {
    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: px,
        pixelsHigh: px,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    )!
    rep.size = NSSize(width: px, height: px)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)

    let s = CGFloat(px)
    let rect = NSRect(x: 0, y: 0, width: s, height: s)
    let bgRect = rect.insetBy(dx: s * 0.08, dy: s * 0.08)
    let bgPath = NSBezierPath(roundedRect: bgRect, xRadius: s * 0.21, yRadius: s * 0.21)
    let grad = NSGradient(
        starting: NSColor(calibratedRed: 0.10, green: 0.14, blue: 0.24, alpha: 1.0),
        ending: NSColor(calibratedRed: 0.16, green: 0.36, blue: 0.78, alpha: 1.0)
    )!
    grad.draw(in: bgPath, angle: 65)

    // Stylized Vigil eye + pulse ring
    let ringRect = NSRect(x: s * 0.22, y: s * 0.30, width: s * 0.56, height: s * 0.40)
    let eyePath = NSBezierPath()
    eyePath.move(to: NSPoint(x: ringRect.minX, y: ringRect.midY))
    eyePath.curve(
        to: NSPoint(x: ringRect.maxX, y: ringRect.midY),
        controlPoint1: NSPoint(x: s * 0.36, y: s * 0.74),
        controlPoint2: NSPoint(x: s * 0.64, y: s * 0.74)
    )
    eyePath.curve(
        to: NSPoint(x: ringRect.minX, y: ringRect.midY),
        controlPoint1: NSPoint(x: s * 0.64, y: s * 0.26),
        controlPoint2: NSPoint(x: s * 0.36, y: s * 0.26)
    )
    eyePath.close()
    NSColor.white.withAlphaComponent(0.92).setStroke()
    eyePath.lineWidth = max(1.5, s * 0.055)
    eyePath.stroke()

    let irisRadius = s * 0.115
    let iris = NSBezierPath(ovalIn: NSRect(x: s * 0.5 - irisRadius, y: s * 0.5 - irisRadius, width: irisRadius * 2, height: irisRadius * 2))
    NSColor(calibratedRed: 0.30, green: 0.78, blue: 1.0, alpha: 1.0).setFill()
    iris.fill()

    let pupilRadius = s * 0.05
    let pupil = NSBezierPath(ovalIn: NSRect(x: s * 0.5 - pupilRadius, y: s * 0.5 - pupilRadius, width: pupilRadius * 2, height: pupilRadius * 2))
    NSColor(calibratedRed: 0.06, green: 0.10, blue: 0.20, alpha: 1.0).setFill()
    pupil.fill()

    NSGraphicsContext.restoreGraphicsState()
    if let data = rep.representation(using: .png, properties: [:]) {
        try? data.write(to: URL(fileURLWithPath: outDir).appendingPathComponent(filename))
    }
}
SWIFT

echo "[3/4] Assembling $APP_BUNDLE..."
rm -rf "$APP_BUNDLE"
mkdir -p "$MACOS_DIR" "$RESOURCES_DIR"
cp "$BIN_PATH" "$MACOS_DIR/$APP_NAME"
chmod +x "$MACOS_DIR/$APP_NAME"
iconutil -c icns "$ICONSET_DIR" -o "$RESOURCES_DIR/AppIcon.icns" || true
rm -rf "$ICONSET_DIR"

cat > "$CONTENTS_DIR/Info.plist" << 'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>ko</string>
    <key>CFBundleDisplayName</key>
    <string>Vigil</string>
    <key>CFBundleExecutable</key>
    <string>Vigil</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIdentifier</key>
    <string>com.vigilmac.app</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>Vigil</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>0.1.0</string>
    <key>CFBundleVersion</key>
    <string>1</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>LSApplicationCategoryType</key>
    <string>public.app-category.utilities</string>
</dict>
</plist>
EOF

echo "[4/4] Ad-hoc signing $APP_BUNDLE..."
codesign --force --deep --sign - "$APP_BUNDLE" >/dev/null 2>&1 || true

echo "Done! Launch with:"
echo "  open \"$APP_BUNDLE\""
