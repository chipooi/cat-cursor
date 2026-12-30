#!/bin/zsh
# Builds build/CatCursor.app. With --package also dist/CatCursor-mac.zip, for Macs with Apple and Intel chips alike.
# The signature is an ad-hoc one: on another Mac the first start has to be allowed by hand.
set -euo pipefail
cd "${0:A:h}/.."
if [[ "${1:-}" == --package ]]; then
  ARCHES=(--arch arm64 --arch x86_64) APP=build/package/CatCursor.app
else
  ARCHES=() APP=build/CatCursor.app
fi
swift build -c release $ARCHES
BIN="$(swift build -c release $ARCHES --show-bin-path)/CatCursor"
rm -rf "$APP"; mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/CatCursor"
strip -S "$APP/Contents/MacOS/CatCursor"      # the debugging notes name folders of this Mac
SET=build/icon.iconset; rm -rf "$SET"; mkdir -p "$SET"
"$BIN" --icon build/icon.png
for s in 16 32 128 256 512; do
  sips -z $s $s build/icon.png --out "$SET/icon_${s}x${s}.png" >/dev/null
  sips -z $((s*2)) $((s*2)) build/icon.png --out "$SET/icon_${s}x${s}@2x.png" >/dev/null
done
iconutil -c icns "$SET" -o "$APP/Contents/Resources/AppIcon.icns"; rm -rf "$SET"
cat > "$APP/Contents/Info.plist" <<'P'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleIdentifier</key><string>local.catcursor</string>
  <key>CFBundleName</key><string>CatCursor</string>
  <key>CFBundleDisplayName</key><string>猫咪光标</string>
  <key>CFBundleExecutable</key><string>CatCursor</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>0.1.0</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSUIElement</key><true/>
  <key>NSHighResolutionCapable</key><true/>
</dict></plist>
P
codesign --force --sign - "$APP"
echo "$APP"
if [[ "${1:-}" == --package ]]; then
  lipo -archs "$APP/Contents/MacOS/CatCursor"
  mkdir -p dist; cp scripts/mac-readme.txt build/package/使用说明.txt
  rm -f dist/CatCursor-mac.zip; ditto -c -k --norsrc build/package dist/CatCursor-mac.zip
  echo dist/CatCursor-mac.zip
fi
