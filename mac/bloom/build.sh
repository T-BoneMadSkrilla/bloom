#!/bin/bash
# Builds Bloom.app: the SwiftUI library (Bloom) and, inside it, the player
# (Contents/Helpers/Bloom Player.app: Swift + Metal + AVAudioEngine over
# PokeDaisy's engine, mGBA and melonDS, built for arm64 by core/build_core.sh).
#
#   mac/bloom/build.sh [out dir]      default: <repo>/build/bloom
#
# Needs Xcode and CMake (brew install cmake).
set -euo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
src="$(cd "$here/../.." && pwd)"
out="${1:-$src/build/bloom}"
work="$out/work"
app="$out/Bloom.app"
version="0.1.0"
core="$out/core"

if [ -z "${DEVELOPER_DIR:-}" ] && [ -d /Applications/Xcode.app ]; then
  export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
fi

git -C "$src" submodule update --init third_party/mgba third_party/melonds

mkdir -p "$work"
"$here/core/build_core.sh" "$core"

swiftc -O -target arm64-apple-macos14 -import-objc-header "$here/Player/Bridging.h" -I "$core/include" \
  "$here"/Player/*.swift -L "$core" -lpkcore -lc++ -lz -o "$work/Bloom Player"
swiftc -O -parse-as-library -target arm64-apple-macos14 "$here"/Sources/Bloom/*.swift -o "$work/Bloom"

plist() { # name, executable, identifier, extra keys
  cat <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>$1</string>
  <key>CFBundleDisplayName</key><string>$1</string>
  <key>CFBundleExecutable</key><string>$2</string>
  <key>CFBundleIdentifier</key><string>$3</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$version</string>
  <key>CFBundleVersion</key><string>$version</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.games</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSHumanReadableCopyright</key><string>Free software under the GNU GPL v3. Based on PokeDaisy by Lidor Itzhari - https://pokedaisy.com</string>
  $4
</dict>
</plist>
EOF
}

rm -rf "$app"
player="$app/Contents/Helpers/Bloom Player.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources" "$player/Contents/MacOS" "$player/Contents/Resources"
cp "$work/Bloom" "$app/Contents/MacOS/Bloom"
plist Bloom Bloom app.bloom.Bloom "<key>CFBundleDocumentTypes</key><array><dict>
    <key>CFBundleTypeName</key><string>Game ROM</string>
    <key>CFBundleTypeRole</key><string>Viewer</string>
    <key>LSHandlerRank</key><string>Alternate</string>
    <key>CFBundleTypeExtensions</key><array><string>gb</string><string>gbc</string><string>gba</string><string>nds</string></array>
  </dict></array>" > "$app/Contents/Info.plist"

cp "$work/Bloom Player" "$player/Contents/MacOS/Bloom Player"
plist "Bloom Player" "Bloom Player" app.bloom.Bloom.Player "" > "$player/Contents/Info.plist"
cp "$src/LICENSE" "$app/Contents/Resources/LICENSE.txt"
cp "$src/NOTICE" "$app/Contents/Resources/NOTICE.txt"

codesign --force --sign - "$player"
codesign --force --sign - "$app"
echo "built $app"
