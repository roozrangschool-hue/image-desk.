#!/bin/bash
set -euxo pipefail

swift --version
swift build -c release --arch arm64 --product ImageDesk
BIN="$(swift build -c release --arch arm64 --show-bin-path)/ImageDesk"

APP="ImageDesk.app"
rm -rf "$APP" dmg_staging ImageDesk.dmg
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/ImageDesk"

# app icon: AppIcon.png (1024x1024) -> AppIcon.icns
if [ -f AppIcon.png ]; then
  rm -rf AppIcon.iconset && mkdir AppIcon.iconset
  for s in 16 32 128 256 512; do
    sips -z $s $s AppIcon.png --out "AppIcon.iconset/icon_${s}x${s}.png"
    sips -z $((s*2)) $((s*2)) AppIcon.png --out "AppIcon.iconset/icon_${s}x${s}@2x.png"
  done
  iconutil -c icns AppIcon.iconset -o "$APP/Contents/Resources/AppIcon.icns"
fi

cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key><string>Image Desk</string>
    <key>CFBundleDisplayName</key><string>Image Desk</string>
    <key>CFBundleIdentifier</key><string>com.roozrang.imagedesk</string>
    <key>CFBundleExecutable</key><string>ImageDesk</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>1.0</string>
    <key>CFBundleVersion</key><string>1</string>
    <key>LSMinimumSystemVersion</key><string>14.0</string>
    <key>NSHighResolutionCapable</key><true/>
    <key>NSPrincipalClass</key><string>NSApplication</string>
    <key>LSApplicationCategoryType</key><string>public.app-category.graphics-design</string>
</dict>
</plist>
PLIST

# ad-hoc signature (required for Apple Silicon to launch the app)
codesign --force --deep --sign - "$APP"
codesign --verify --verbose "$APP"
lipo -info "$APP/Contents/MacOS/ImageDesk"

mkdir dmg_staging
cp -R "$APP" dmg_staging/
ln -s /Applications dmg_staging/Applications
hdiutil create -volname "Image Desk" -srcfolder dmg_staging -ov -format UDZO ImageDesk.dmg
ls -la ImageDesk.dmg
