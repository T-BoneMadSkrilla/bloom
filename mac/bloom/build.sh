#!/bin/bash
# Builds Bloom.app: the SwiftUI library (Bloom) and, inside it, the player
# (Contents/Helpers/Bloom Player.app: Swift + Metal + AVAudioEngine over
# PokeDaisy's engine, mGBA and melonDS, built for arm64 by core/build_core.sh,
# and Azahar for 3DS games, libpk_n3ds.dylib from n3ds/, drawing through MoltenVK).
#
#   mac/bloom/build.sh [out dir]      default: <repo>/build/bloom
#
# Needs Xcode, CMake, Ninja and JDK 17 for the companion (brew install cmake ninja openjdk@17).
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

n3ds="$out/n3ds"

git -C "$src" submodule update --init third_party/mgba third_party/melonds
# Azahar (3DS): its git-lfs test data isn't needed.
git -C "$src" -c filter.lfs.smudge= -c filter.lfs.process= -c filter.lfs.required=false \
  submodule update --init --recursive third_party/azahar

mkdir -p "$work"
"$here/core/build_core.sh" "$core"

cmake -S "$here/n3ds" -B "$n3ds" -G Ninja -DCMAKE_BUILD_TYPE=Release -DCMAKE_OSX_ARCHITECTURES=arm64 \
  -DCMAKE_OSX_DEPLOYMENT_TARGET=14.0 >/dev/null
cmake --build "$n3ds" --target pk_n3ds
moltenvk="$n3ds/externals/MoltenVK/MoltenVK/dynamic/dylib/macOS/libMoltenVK.dylib"

# The companion's game logic: the app's shared/ module as a static Kotlin/Native framework.
if [ -z "${JAVA_HOME:-}" ] && [ -d /opt/homebrew/opt/openjdk@17 ]; then
  export JAVA_HOME=/opt/homebrew/opt/openjdk@17/libexec/openjdk.jdk/Contents/Home
fi
(cd "$src" && ./gradlew --configure-on-demand -q :shared:linkReleaseFrameworkMacosArm64)
kotlin="$src/shared/build/bin/macosArm64/releaseFramework"

# DS LAYOUT's decisions and ONE SCREEN's battle buttons: the Linux DS core's layout.cpp and battle strip behind a small C
# bridge, with what they draw with (3ds/core, the DS companion's readers and its data, generated from the Kotlin).
ds="$work/ds"
rm -rf "$ds"
mkdir -p "$ds"
python3 "$src/linux/dsperate/gen_data.py" --output "$ds/data_gen.h"
inc=(-I "$ds" -I "$src/linux/libretro-ds" -I "$src/linux/dsperate" -I "$src/shared/src/commonMain/cpp/nds" -I "$src/3ds/core"
  -I "$core/include")
for f in "$here/Player/DsLayout.cpp" "$src"/linux/libretro-ds/{layout,battle_strip,battle_style}.cpp \
  "$src"/linux/dsperate/{companion,map_art}.cpp; do
  clang++ -std=c++17 -O2 -target arm64-apple-macos14 -Wno-deprecated-declarations -c "$f" "${inc[@]}" \
    -o "$ds/$(basename "$f" .cpp).o"
done
for f in "$src"/3ds/core/*.c; do
  clang -O2 -target arm64-apple-macos14 -c "$f" -I "$src/3ds/core" -o "$ds/pd_$(basename "$f" .c).o"
done
rm -f "$work/libbloomds.a"
ar rcs "$work/libbloomds.a" "$ds"/*.o

swiftc -O -target arm64-apple-macos14 -import-objc-header "$here/Player/Bridging.h" -I "$core/include" \
  -L "$work" -lbloomds \
  -I "$here/n3ds" -F "$kotlin" "$here"/Player/*.swift "$here/Sources/Bloom/Bindings.swift" -L "$core" -lpkcore -lc++ -lz -L "$n3ds" -lpk_n3ds \
  -framework BloomShared \
  -Xlinker -rpath -Xlinker @executable_path/../Frameworks -o "$work/Bloom Player"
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
  <key>CFBundleIconFile</key><string>AppIcon</string>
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
    <key>CFBundleTypeExtensions</key><array><string>gb</string><string>gbc</string><string>gba</string><string>nds</string><string>3ds</string><string>cci</string></array>
  </dict></array>" > "$app/Contents/Info.plist"

cp "$work/Bloom Player" "$player/Contents/MacOS/Bloom Player"
mkdir -p "$player/Contents/Frameworks"
cp "$n3ds/libpk_n3ds.dylib" "$moltenvk" "$player/Contents/Frameworks/"
plist "Bloom Player" "Bloom Player" app.bloom.Bloom.Player "" > "$player/Contents/Info.plist"

iconset="$work/AppIcon.iconset"
rm -rf "$iconset" && mkdir -p "$iconset"
for s in 16 32 128 256 512; do
  sips -z $s $s "$here/Resources/AppIcon.png" --out "$iconset/icon_${s}x${s}.png" >/dev/null
  sips -z $((s * 2)) $((s * 2)) "$here/Resources/AppIcon.png" --out "$iconset/icon_${s}x${s}@2x.png" >/dev/null
done
iconutil -c icns "$iconset" -o "$work/AppIcon.icns"
cp "$work/AppIcon.icns" "$app/Contents/Resources/"
cp "$work/AppIcon.icns" "$player/Contents/Resources/"

cp "$src/LICENSE" "$app/Contents/Resources/LICENSE.txt"
cp "$src/NOTICE" "$app/Contents/Resources/NOTICE.txt"

codesign --force --sign - "$player/Contents/Frameworks/"*.dylib
codesign --force --sign - "$player"
codesign --force --sign - "$app"
echo "built $app"
