#!/bin/sh
# Builds the release program and wraps it as ZeroCut.app next to this script.
set -e
cd "$(dirname "$0")"
swift build -c release --disable-sandbox --product ZeroCut
APP=ZeroCut.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp .build/release/ZeroCut "$APP/Contents/MacOS/ZeroCut"
[ -f assets/AppIcon.icns ] || ./scripts/make-icon.sh
cp assets/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleName</key><string>ZeroCut</string>
  <key>CFBundleDisplayName</key><string>ZeroCut</string>
  <key>CFBundleIdentifier</key><string>io.github.sahilsk.zerocut</string>
  <key>CFBundleExecutable</key><string>ZeroCut</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>ZeroCutCommit</key><string>$(git rev-parse --short HEAD 2>/dev/null || echo unknown)</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>1.0</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSMinimumSystemVersion</key><string>13.0</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSPrincipalClass</key><string>NSApplication</string>
  <key>CFBundleDocumentTypes</key><array><dict>
    <key>CFBundleTypeName</key><string>Video or audio</string>
    <key>CFBundleTypeRole</key><string>Viewer</string>
    <key>LSHandlerRank</key><string>Alternate</string>
    <key>LSItemContentTypes</key><array><string>public.movie</string><string>public.audio</string><string>public.audiovisual-content</string></array>
  </dict></array>
</dict></plist>
PLIST
codesign --force --sign - "$APP" >/dev/null 2>&1 || true
echo "Built $APP"
