#!/bin/bash
# Builds Bloom.app: the SwiftUI library (Bloom) and, inside it, the player
# (Contents/Helpers/Bloom Player.app: PokeDaisy's SDL host, linux/main.c) with
# its libretro cores beside it.
#
#   mac/bloom/build.sh [out dir]      default: <repo>/build/bloom
#
# Needs CMake, the Xcode command line tools and SDL2 (brew install sdl2 cmake).
# armGBA doesn't load a ROM on Apple silicon (linux/README.md), so GBA games run
# on the mGBA core too: it's copied in under both core names.
set -euo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
src="$(cd "$here/../.." && pwd)"
out="${1:-$src/build/bloom}"
work="$out/work"
app="$out/Bloom.app"
version="0.1.0"
jobs="$(sysctl -n hw.ncpu)"

sdl="$(brew --prefix sdl2 2>/dev/null || true)"
if [ -z "$sdl" ] || [ ! -d "$sdl/include/SDL2" ]; then
  echo "SDL2 is missing: brew install sdl2" >&2
  exit 1
fi

git -C "$src" submodule update --init third_party/mgba third_party/zlib third_party/rcheevos

mkdir -p "$work"
cmake -S "$src/libretro" -B "$work/gbc" -DCMAKE_BUILD_TYPE=Release -DCMAKE_POLICY_VERSION_MINIMUM=3.5
cmake --build "$work/gbc" --target pokedaisy_gbc_libretro --parallel "$jobs"
cmake -S "$src/linux" -B "$work/host" -DCMAKE_BUILD_TYPE=Release -DCMAKE_POLICY_VERSION_MINIMUM=3.5 \
  -DCMAKE_PREFIX_PATH="$sdl"
cmake --build "$work/host" --target pokedaisy-linux --parallel "$jobs"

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

cp "$work/host/pokedaisy-linux" "$player/Contents/MacOS/Bloom Player"
core="$work/gbc/pokedaisy_gbc_libretro.dylib"
cp "$core" "$player/Contents/MacOS/pokedaisy_gbc_libretro.so"
cp "$core" "$player/Contents/MacOS/pokedaisy_gba_libretro.so"
plist "Bloom Player" "Bloom Player" app.bloom.Bloom.Player "" > "$player/Contents/Info.plist"
cp "$src/LICENSE" "$app/Contents/Resources/LICENSE.txt"
cp "$src/NOTICE" "$app/Contents/Resources/NOTICE.txt"

codesign --force --sign - "$player/Contents/MacOS/"*.so
codesign --force --sign - "$player"
codesign --force --sign - "$app"
echo "built $app"
