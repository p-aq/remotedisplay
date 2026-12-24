# remotedisplay: vcpkg's own arm64-osx triplet plus the macOS the codec libraries are built
# for. Without it CMake and the configure scripts pass no minimum, so clang takes the SDK's
# version (15.0 or 27.2, whichever SDK built them), and the engine can't run on an older Mac.
# 12.0 is the controller's minimum, the lowest of the two apps (decision 0039).
set(VCPKG_TARGET_ARCHITECTURE arm64)
set(VCPKG_CRT_LINKAGE dynamic)
set(VCPKG_LIBRARY_LINKAGE static)

set(VCPKG_CMAKE_SYSTEM_NAME Darwin)
set(VCPKG_OSX_ARCHITECTURES arm64)
set(VCPKG_OSX_DEPLOYMENT_TARGET 12.0)

# No path of the build Mac in the libraries (#109, decision 0040). The asserts keep __FILE__,
# and the debug libraries' debug info names every source file: all under vcpkg's own folders.
# -ffile-prefix-map writes those as /vcpkg. vcpkg also reads this file when no port is
# building, without VCPKG_ROOT_DIR: then there's nothing to map.
if(DEFINED VCPKG_ROOT_DIR AND NOT VCPKG_ROOT_DIR STREQUAL "")
    set(VCPKG_C_FLAGS "-ffile-prefix-map=${VCPKG_ROOT_DIR}=/vcpkg")
    file(REAL_PATH "${VCPKG_ROOT_DIR}" z_rd_vcpkg_root_real)
    if(NOT z_rd_vcpkg_root_real STREQUAL VCPKG_ROOT_DIR)
        string(APPEND VCPKG_C_FLAGS " -ffile-prefix-map=${z_rd_vcpkg_root_real}=/vcpkg")
    endif()
    set(VCPKG_CXX_FLAGS "${VCPKG_C_FLAGS}")
endif()
