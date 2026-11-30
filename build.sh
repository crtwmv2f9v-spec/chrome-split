#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")" && pwd)"
APP_NAME="ChromeSplit"
BUILD_DIR="$ROOT_DIR/build"
APP_BUNDLE="$BUILD_DIR/$APP_NAME.app"
INSTALL_DIR="$HOME/Applications"
INSTALL_APP="$INSTALL_DIR/$APP_NAME.app"
BIN_SHIM="$HOME/.local/bin/chrome-split"
LAUNCH_AGENT="$HOME/Library/LaunchAgents/com.local.chromesplit.plist"

rm -rf "$BUILD_DIR"
mkdir -p "$APP_BUNDLE/Contents/MacOS" "$APP_BUNDLE/Contents/Resources"

echo "[1/6] Compiling native arm64 Swift binary..."
swiftc -O \
    -swift-version 5 \
    -target arm64-apple-macosx13.0 \
    -framework AppKit \
    -framework Foundation \
    -framework Carbon \
    -framework ApplicationServices \
    "$ROOT_DIR/Sources/Models.swift" \
    "$ROOT_DIR/Sources/WindowController.swift" \
    "$ROOT_DIR/Sources/HUDPanel.swift" \
    "$ROOT_DIR/Sources/HotKeyManager.swift" \
    "$ROOT_DIR/Sources/SplitEngine.swift" \
    "$ROOT_DIR/Sources/AppDelegate.swift" \
    "$ROOT_DIR/Sources/main.swift" \
    -o "$APP_BUNDLE/Contents/MacOS/$APP_NAME"

echo "[2/6] Copying Info.plist and generating AppIcon.icns..."
cp "$ROOT_DIR/Info.plist" "$APP_BUNDLE/Contents/Info.plist"

ICONSET_DIR="$BUILD_DIR/AppIcon.iconset"
mkdir -p "$ICONSET_DIR"
swift - "$ICONSET_DIR" <<'SWIFT'
import AppKit
import Foundation

let outDir = CommandLine.arguments[1]
let sizes: [(Int, String)] = [
    (16, "icon_16x16.png"),
    (32, "icon_16x16@2x.png"),
    (32, "icon_32x32.png"),
    (64, "icon_32x32@2x.png"),
    (128, "icon_128x128.png"),
    (256, "icon_128x128@2x.png"),
    (256, "icon_256x256.png"),
    (512, "icon_256x256@2x.png"),
    (512, "icon_512x512.png"),
    (1024, "icon_512x512@2x.png")
]

for (px, filename) in sizes {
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
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)

    let rect = NSRect(x: 0, y: 0, width: px, height: px)
    let inset = CGFloat(px) * 0.08
    let bgRect = rect.insetBy(dx: inset, dy: inset)
    let bgPath = NSBezierPath(roundedRect: bgRect, xRadius: CGFloat(px) * 0.22, yRadius: CGFloat(px) * 0.22)

    let grad = NSGradient(
        starting: NSColor(calibratedRed: 0.16, green: 0.44, blue: 0.86, alpha: 1.0),
        ending: NSColor(calibratedRed: 0.09, green: 0.20, blue: 0.48, alpha: 1.0)
    )!
    grad.draw(in: bgPath, angle: -90)

    // Draw clean 40/60 split panes glyph
    let pad = CGFloat(px) * 0.22
    let gap = CGFloat(px) * 0.045
    let innerW = CGFloat(px) - pad * 2
    let innerH = CGFloat(px) * 0.48
    let y0 = (CGFloat(px) - innerH) / 2.0
    let leftW = (innerW - gap) * 0.40
    let rightW = (innerW - gap) * 0.60
    let r = CGFloat(px) * 0.06

    let leftRect = NSRect(x: pad, y: y0, width: leftW, height: innerH)
    NSColor.white.withAlphaComponent(0.96).setFill()
    NSBezierPath(roundedRect: leftRect, xRadius: r, yRadius: r).fill()

    let rightRect = NSRect(x: pad + leftW + gap, y: y0, width: rightW, height: innerH)
    NSColor.white.withAlphaComponent(0.45).setFill()
    NSBezierPath(roundedRect: rightRect, xRadius: r, yRadius: r).fill()
    NSColor.white.withAlphaComponent(0.95).setStroke()
    let rightStroke = NSBezierPath(roundedRect: rightRect, xRadius: r, yRadius: r)
    rightStroke.lineWidth = max(1.0, CGFloat(px) * 0.032)
    rightStroke.stroke()

    NSGraphicsContext.restoreGraphicsState()
    let data = rep.representation(using: .png, properties: [:])!
    try data.write(to: URL(fileURLWithPath: "\(outDir)/\(filename)"))
}
SWIFT

iconutil -c icns "$ICONSET_DIR" -o "$APP_BUNDLE/Contents/Resources/AppIcon.icns"

echo "[3/6] Ad-hoc signing $APP_NAME.app..."
codesign --force --deep --sign - "$APP_BUNDLE"

echo "[4/6] Installing to $INSTALL_APP and CLI shim $BIN_SHIM..."
launchctl bootout "gui/$(id -u)/com.local.chromesplit" 2>/dev/null || true
pkill -x "$APP_NAME" 2>/dev/null || true
sleep 0.2

mkdir -p "$INSTALL_DIR" "$(dirname "$BIN_SHIM")"
rm -rf "$INSTALL_APP"
cp -R "$APP_BUNDLE" "$INSTALL_APP"

cat > "$BIN_SHIM" <<'EOF'
#!/usr/bin/env bash
exec "$HOME/Applications/ChromeSplit.app/Contents/MacOS/ChromeSplit" --cmd "${1:-toggle}"
EOF
chmod +x "$BIN_SHIM"

echo "[5/6] Installing LaunchAgent $LAUNCH_AGENT..."
mkdir -p "$(dirname "$LAUNCH_AGENT")"
cat > "$LAUNCH_AGENT" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>KeepAlive</key>
	<false/>
	<key>Label</key>
	<string>com.local.chromesplit</string>
	<key>ProcessType</key>
	<string>Interactive</string>
	<key>ProgramArguments</key>
	<array>
		<string>$INSTALL_APP/Contents/MacOS/$APP_NAME</string>
	</array>
	<key>RunAtLoad</key>
	<true/>
	<key>StandardErrorPath</key>
	<string>/tmp/chromesplit.err.log</string>
	<key>StandardOutPath</key>
	<string>/tmp/chromesplit.out.log</string>
</dict>
</plist>
EOF

launchctl bootstrap "gui/$(id -u)" "$LAUNCH_AGENT"

echo "[6/6] Installing Alfred 5 workflow..."
python3 "$ROOT_DIR/install_alfred_workflow.py" "$BUILD_DIR/AppIcon.iconset/icon_256x256.png"

echo "Done: $INSTALL_APP"
