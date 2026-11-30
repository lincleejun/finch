#!/bin/sh
# Build build/Finch.app. Needs only the Swift toolchain (no Xcode).
#   SIGN_ID   codesign identity; default "-" (ad-hoc). A stable identity keeps
#             the Photos permission across rebuilds.
#   VERSION   default 0.1.0
set -eu
cd "$(dirname "$0")/.."
VERSION="${VERSION:-0.1.0}"
APP=build/Finch.app

swift build -c release
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
cp .build/release/Finch "$APP/Contents/MacOS/Finch"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>Finch</string>
  <key>CFBundleDisplayName</key><string>Finch</string>
  <key>CFBundleIdentifier</key><string>cc.outman.finch</string>
  <key>CFBundleExecutable</key><string>Finch</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundleDevelopmentRegion</key><string>en</string>
  <key>CFBundleDocumentTypes</key>
  <array><dict>
    <key>CFBundleTypeName</key><string>Folder</string>
    <key>CFBundleTypeRole</key><string>Viewer</string>
    <key>LSHandlerRank</key><string>None</string>
    <key>LSItemContentTypes</key><array><string>public.folder</string></array>
  </dict></array>
  <key>NSServices</key>
  <array><dict>
    <key>NSMenuItem</key><dict><key>default</key><string>Add to Finch Wallpapers</string></dict>
    <key>NSMessage</key><string>addToFinch</string>
    <key>NSPortName</key><string>Finch</string>
    <key>NSSendFileTypes</key><array><string>public.folder</string></array>
  </dict></array>
  <key>CFBundleShortVersionString</key><string>${VERSION}</string>
  <key>CFBundleVersion</key><string>${VERSION}</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSUIElement</key><true/>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSHumanReadableCopyright</key><string>MIT License</string>
  <key>NSPhotoLibraryUsageDescription</key><string>Finch shows photos from the albums you choose as your desktop wallpaper.</string>
  <key>NSAppleEventsUsageDescription</key><string>Finch asks Photos to show the current wallpaper photo.</string>
  <key>NSRemovableVolumesUsageDescription</key><string>Finch reads photos from the folders you add.</string>
  <key>NSNetworkVolumesUsageDescription</key><string>Finch reads photos from the folders you add.</string>
  <key>NSDesktopFolderUsageDescription</key><string>Finch reads photos from the folders you add.</string>
  <key>NSDocumentsFolderUsageDescription</key><string>Finch reads photos from the folders you add.</string>
  <key>NSDownloadsFolderUsageDescription</key><string>Finch reads photos from the folders you add.</string>
</dict>
</plist>
PLIST

# The Finder service's menu title, in English and Simplified Chinese.
mkdir -p "$APP/Contents/Resources/en.lproj" "$APP/Contents/Resources/zh-Hans.lproj"
echo '"Add to Finch Wallpapers" = "Add to Finch Wallpapers";' > "$APP/Contents/Resources/en.lproj/ServicesMenu.strings"
echo '"Add to Finch Wallpapers" = "添加到 Finch 壁纸";' > "$APP/Contents/Resources/zh-Hans.lproj/ServicesMenu.strings"

# App icon, drawn by scripts/make-icon.swift. Without iconutil the app keeps the generic icon.
if command -v iconutil >/dev/null 2>&1; then
  ICONSET="$(mktemp -d)/AppIcon.iconset"
  mkdir -p "$ICONSET" "$APP/Contents/Resources"
  {
    swiftc -O scripts/make-icon.swift -o "$ICONSET/../make-icon"
    for pt in 16 32 128 256 512; do
      "$ICONSET/../make-icon" "$ICONSET/icon_${pt}x${pt}.png" "$pt"
      "$ICONSET/../make-icon" "$ICONSET/icon_${pt}x${pt}@2x.png" "$((pt * 2))"
    done
    iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"
  } || echo "warning: could not make the app icon" >&2
  rm -rf "$(dirname "$ICONSET")"
fi

codesign --force --sign "${SIGN_ID:--}" "$APP"
echo "Built $APP ($VERSION)"
