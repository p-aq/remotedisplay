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
