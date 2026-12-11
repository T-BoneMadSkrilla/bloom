# Bloom's emulator core for Apple silicon Macs: pk_api (mGBA + PokeDaisy's portable pk_*.c) and pk_nds (melonDS +
# pk_nds*.cpp), the same sources the Android app runs, built for macOS arm64. build_core.sh packs them into one archive.
cmake_minimum_required(VERSION 3.22.1)
project(bloom_core C CXX)
set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(PK_NDS_ENABLE_JIT OFF)
set(PK_NDS_GL OFF)
set(PK_NDS_MULTI_CORE OFF)
set(PK_SHARED_CPP "${CMAKE_CURRENT_SOURCE_DIR}/../../../shared/src/commonMain/cpp")
include("${PK_SHARED_CPP}/pk_api.cmake")
include("${PK_SHARED_CPP}/pk_nds.cmake")
