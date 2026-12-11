#!/bin/sh
# Builds Bloom's emulator core (pk_api.h: mGBA, melonDS and PokeDaisy's portable C) for Apple silicon Macs:
#   <out>/libpkcore.a   one archive for the player to link
#   <out>/include/      pk_api.h, pk_nds.h
#
#   mac/bloom/core/build_core.sh [out dir]      default: <repo>/build/bloom/core
set -eu
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../../.." && pwd)
out=${1:-"$root/build/bloom/core"}
mkdir -p "$out"
out=$(cd "$out" && pwd)
jobs=$(sysctl -n hw.ncpu)

git -C "$root" submodule update --init third_party/mgba third_party/melonds

build="$out/cmake"
cmake -S "$here" -B "$build" -G "Unix Makefiles" \
    -DCMAKE_OSX_ARCHITECTURES=arm64 -DCMAKE_OSX_DEPLOYMENT_TARGET=14.0 \
    -DCMAKE_BUILD_TYPE=Release -DCMAKE_POLICY_VERSION_MINIMUM=3.5 >/dev/null
cmake --build "$build" --target pk_api mgba core pk_nds -j "$jobs"
libtool -static -o "$out/libpkcore.a" "$build/libpk_api.a" "$build/mgba/libmgba.a" \
    "$build/libpk_nds.a" "$build/melonds/src/libcore.a" "$build/melonds/src/teakra/src/libteakra.a"
mkdir -p "$out/include"
cp "$root/shared/src/commonMain/cpp/pk_api.h" "$root/shared/src/commonMain/cpp/nds/pk_nds.h" "$out/include/"
echo "core: $out/libpkcore.a"
