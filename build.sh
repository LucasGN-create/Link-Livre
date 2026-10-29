#!/bin/zsh
set -eu
BASE="${0:A:h}"
DEST="${1:-$BASE/../outputs/Link Livre.app}"
mkdir -p "$DEST/Contents/MacOS" "$DEST/Contents/Resources" "$BASE/module-cache"
xcrun swiftc -swift-version 5 -O -parse-as-library -target arm64-apple-macos13.0 -module-cache-path "$BASE/module-cache" "$BASE"/Sources/*.swift -framework AppKit -framework SwiftUI -framework Combine -framework AVFoundation -o "$DEST/Contents/MacOS/LinkLivre"
cp -R "$BASE/Resources/." "$DEST/Contents/Resources/"
xcrun swift -module-cache-path "$BASE/module-cache" "$BASE/make-icon.swift" "$BASE/AppIcon.iconset"
cp "$BASE/AppIcon.icns" "$DEST/Contents/Resources/AppIcon.icns"
cat > "$DEST/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleName</key><string>Link Livre</string>
<key>CFBundleDisplayName</key><string>Link Livre</string>
<key>CFBundleIdentifier</key><string>com.linklivre.local</string>
<key>CFBundleVersion</key><string>2.4.0</string>
<key>CFBundleShortVersionString</key><string>2.4</string>
<key>CFBundleExecutable</key><string>LinkLivre</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleIconFile</key><string>AppIcon</string>
<key>LSMinimumSystemVersion</key><string>13.0</string>
<key>LSApplicationCategoryType</key><string>public.app-category.utilities</string>
<key>NSHighResolutionCapable</key><true/>
<key>NSHumanReadableCopyright</key><string>Link Livre · Ferramentas e licenças em Contents/Resources/licenses.</string>
<key>NSAppTransportSecurity</key><dict><key>NSAllowsArbitraryLoads</key><true/></dict>
</dict></plist>
PLIST
printf 'APPL????' > "$DEST/Contents/PkgInfo"
chmod +x "$DEST/Contents/MacOS/LinkLivre" "$DEST/Contents/Resources/tools/"*
/usr/bin/codesign --force --deep --sign - "$DEST"
/usr/bin/codesign --verify --deep --strict "$DEST"
