# 3DS games on the Mac: Azahar's core libraries (third_party/azahar + PokeDaisy's patch) and Bloom's front end,
# libpk_n3ds.dylib. Azahar's own Qt / SDL front ends are left out; Vulkan draws through MoltenVK (downloaded by
# Azahar's CMake, shipped beside the library).
cmake_minimum_required(VERSION 3.25)
project(pk_n3ds_mac C CXX OBJC OBJCXX)

get_filename_component(AZAHAR_DIR "${CMAKE_CURRENT_SOURCE_DIR}/../../../third_party/azahar" ABSOLUTE)
if(NOT EXISTS "${AZAHAR_DIR}/CMakeLists.txt" OR NOT EXISTS "${AZAHAR_DIR}/externals/dynarmic/CMakeLists.txt")
    message(FATAL_ERROR "Azahar submodule missing at ${AZAHAR_DIR} - run: git submodule update --init --recursive third_party/azahar")
endif()
include("${AZAHAR_DIR}/../patches/apply_azahar_patch.cmake")
execute_process(COMMAND git rev-parse HEAD WORKING_DIRECTORY "${AZAHAR_DIR}" OUTPUT_VARIABLE PK_AZAHAR_REV
    OUTPUT_STRIP_TRAILING_WHITESPACE RESULT_VARIABLE PK_AZAHAR_REV_RESULT)
if(NOT PK_AZAHAR_REV_RESULT EQUAL 0 OR NOT PK_AZAHAR_REV MATCHES "^[0-9a-f]+$")
    message(FATAL_ERROR "Can't read the Azahar submodule's commit (${AZAHAR_DIR})")
endif()

# Never the console's keys: only decrypted carts play.
set(ENABLE_BUILTIN_KEYBLOB OFF CACHE BOOL "" FORCE)

set(ENABLE_CUBEB ON CACHE BOOL "" FORCE)
foreach(off ENABLE_QT ENABLE_SDL2 ENABLE_SDL2_FRONTEND ENABLE_TESTS ENABLE_ROOM ENABLE_ROOM_STANDALONE
        ENABLE_WEB_SERVICE ENABLE_SCRIPTING ENABLE_GDBSTUB ENABLE_OPENAL ENABLE_LIBUSB ENABLE_DISCORD_RPC ENABLE_LIBRETRO
        CITRA_WARNINGS_AS_ERRORS)
    set(${off} OFF CACHE BOOL "" FORCE)
endforeach()
set(ENABLE_VULKAN ON CACHE BOOL "" FORCE)

add_subdirectory("${AZAHAR_DIR}" "${CMAKE_CURRENT_BINARY_DIR}/azahar" EXCLUDE_FROM_ALL)

if(ENABLE_BUILTIN_KEYBLOB)
    message(FATAL_ERROR "ENABLE_BUILTIN_KEYBLOB is on: Bloom never ships console keys")
endif()

add_library(pk_n3ds SHARED pk_n3ds_mac.cpp)
target_include_directories(pk_n3ds PRIVATE "${AZAHAR_DIR}/src")
target_link_libraries(pk_n3ds PRIVATE citra_core citra_common audio_core video_core input_common
    "-framework Cocoa" "-framework AVFoundation" "-framework IOSurface"
    "${CMAKE_BINARY_DIR}/externals/MoltenVK/MoltenVK/dynamic/dylib/macOS/libMoltenVK.dylib")
target_compile_definitions(pk_n3ds PRIVATE ENABLE_VULKAN)
set_target_properties(pk_n3ds PROPERTIES INSTALL_NAME_DIR "@rpath" BUILD_WITH_INSTALL_NAME_DIR ON)
