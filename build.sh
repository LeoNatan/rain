#!/bin/zsh
# Build Rain.saver without Xcode (Command Line Tools only).
# Shaders are compiled at runtime from Shaders.metal, since the CLT have no `metal` compiler.
#   ./build.sh            -> build/Rain.saver
#   ./build.sh install    -> also copy to ~/Library/Screen Savers
set -euo pipefail
cd "${0:A:h}"

OUT=build/Rain.saver/Contents
rm -rf build
mkdir -p "$OUT/MacOS" "$OUT/Resources"

# Version, bundle ID and deployment target come from the Xcode project so the two builds stay in sync.
setting() { sed -nE "s/.*\"$1\": \"([^\"]*)\".*/\1/p" rain.xcodeproj/project.xcproj | head -1; }
VERSION=$(setting MARKETING_VERSION)
BUILD=$(setting CURRENT_PROJECT_VERSION)
BUNDLE_ID=$(setting PRODUCT_BUNDLE_IDENTIFIER)
MIN_OS=$(setting MACOSX_DEPLOYMENT_TARGET)
COPYRIGHT=$(setting INFOPLIST_KEY_NSHumanReadableCopyright)

for arch in arm64 x86_64; do
  swiftc -O -swift-version 5 -target $arch-apple-macos$MIN_OS -module-name Rain \
    -emit-library -Xlinker -bundle -o build/Rain-$arch rain/*.swift \
    -framework ScreenSaver -framework Metal -framework QuartzCore -framework AppKit
done
lipo -create build/Rain-arm64 build/Rain-x86_64 -output "$OUT/MacOS/Rain"
rm build/Rain-arm64 build/Rain-x86_64

cp rain/Shaders.metal rain/thumbnail.png rain/thumbnail@2x.png "$OUT/Resources/"
# The photo scenes' blurred HDR photographs.
for f in rain/*.bgh(N); do cp "$f" "$OUT/Resources/"; done
# The sound of the rain.
for f in rain/*.m4a(N); do cp "$f" "$OUT/Resources/"; done
# Optional custom street photos (see "Your own street" in README.md).
for f in rain/background*.{jpg,jpeg,heic,png}(N); do cp "$f" "$OUT/Resources/"; done

cat > "$OUT/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDevelopmentRegion</key><string>en</string>
  <key>CFBundleDisplayName</key><string>Rain</string>
  <key>CFBundleExecutable</key><string>Rain</string>
  <key>CFBundleIdentifier</key><string>$BUNDLE_ID</string>
  <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
  <key>CFBundleName</key><string>Rain</string>
  <key>CFBundlePackageType</key><string>BNDL</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>$BUILD</string>
  <key>LSMinimumSystemVersion</key><string>$MIN_OS</string>
  <key>NSHumanReadableCopyright</key><string>$COPYRIGHT</string>
  <key>NSPrincipalClass</key><string>RainView</string>
</dict>
</plist>
PLIST

codesign --force --sign - build/Rain.saver
echo "Built build/Rain.saver"

if [[ "${1:-}" == install ]]; then
  rm -rf ~/Library/Screen\ Savers/Rain.saver
  cp -R build/Rain.saver ~/Library/Screen\ Savers/
  echo "Installed to ~/Library/Screen Savers/Rain.saver"
  # macOS keeps the previous build loaded in its screen saver engine; restart it (it comes back on demand)
  killall legacyScreenSaver 2>/dev/null && echo "Restarted legacyScreenSaver" || true
  echo "Quit and reopen System Settings if it is open."
fi
