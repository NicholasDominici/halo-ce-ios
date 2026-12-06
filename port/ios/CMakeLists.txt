# Build the iPhone/iPad host and SDL around the statically compiled guest image.
cmake_minimum_required(VERSION 3.24)
project(HaloCE LANGUAGES C CXX OBJC ASM)
set(HALO_BUNDLE_IDENTIFIER "org.haloce.ios" CACHE STRING "App bundle identifier")
get_filename_component(ROOT "${CMAKE_CURRENT_SOURCE_DIR}/../.." ABSOLUTE)
set(SDL_SHARED OFF CACHE BOOL "" FORCE)
set(SDL_STATIC ON CACHE BOOL "" FORCE)
set(SDL_TEST_LIBRARY OFF CACHE BOOL "" FORCE)
set(SDL_TESTS OFF CACHE BOOL "" FORCE)
set(SDL_EXAMPLES OFF CACHE BOOL "" FORCE)
add_subdirectory("${ROOT}/build/third_party/SDL3" sdl3 EXCLUDE_FROM_ALL)
if(CMAKE_SYSTEM_NAME STREQUAL "tvOS")
    target_compile_definitions(SDL3-static PRIVATE SDL_VIDEO_OPENGL_ES=1 SDL_VIDEO_OPENGL_ES2=1)
endif()
if(CMAKE_SYSTEM_NAME STREQUAL "tvOS")
    set(HALO_TVOS ON)
    set(HALO_RENDER_HEIGHT 1080 CACHE STRING "Internal render height (display.render_height)")
    set(HALO_PLATFORM_SOURCES Assets-tvOS.xcassets host/host_tv.m host/host_tv_import.m)
    set(HALO_INFO_PLIST Info-tvOS.plist)
    set(HALO_DEVICE_FAMILY 3)
else()
    set(HALO_PLATFORM_SOURCES Assets.xcassets host/host_import.m host/host_orientation.m host/host_touch.m host/HaloDSSkin.m)
    set(HALO_INFO_PLIST Info.plist)
    set(HALO_DEVICE_FAMILY "1,2")
endif()

# Third-party networking libraries compiled on the host (same as Android/Linux ports)
file(GLOB HALO_MINIUPNPC_SOURCES "${ROOT}/port/third_party/miniupnpc/src/*.c")
file(GLOB HALO_MBEDTLS_SOURCES "${ROOT}/port/third_party/mbedtls/library/*.c")

add_library(halo_miniupnpc STATIC ${HALO_MINIUPNPC_SOURCES})
target_include_directories(halo_miniupnpc PUBLIC
    "${ROOT}/port/third_party/miniupnpc/include"
    "${ROOT}/port/third_party/miniupnpc/src")
target_compile_definitions(halo_miniupnpc PUBLIC
    MINIUPNP_STATICLIB MINIUPNPC_SET_SOCKET_TIMEOUT MINIUPNPC_GET_SRC_ADDR _BSD_SOURCE _DEFAULT_SOURCE)
target_compile_options(halo_miniupnpc PRIVATE -w)

add_library(halo_mbedtls STATIC ${HALO_MBEDTLS_SOURCES})
target_include_directories(halo_mbedtls PUBLIC
    "${ROOT}/port/third_party/mbedtls/include"
    "${ROOT}/port/third_party/mbedtls/library")
target_compile_definitions(halo_mbedtls PUBLIC MBEDTLS_THREADING_C MBEDTLS_THREADING_PTHREAD)
target_compile_options(halo_mbedtls PRIVATE -w)

add_executable(HaloCE MACOSX_BUNDLE
    ${HALO_PLATFORM_SOURCES}
    "${ROOT}/port/runtime/xiso.c"
    host/host_main.m
    host/host_compat.m
    host/host_memory.c
    host/host_loader.c
    host/host_syscall.c
    host/host_gl.c
    host/guest_call.S
    host/host_thread.c
    host/host_sdl.c
    "${ROOT}/port/linux/src/posix_files.c"
    host/posix_net.c
    "${ROOT}/port/linux/src/posix_mcc_preview.c"
    "${ROOT}/port/linux/src/posix_mcc_share.c"
    "${ROOT}/port/linux/src/posix_upnp.c"
    "${ROOT}/port/linux/src/posix_dtls.c"
    "${ROOT}/build/ios/host/bridges.c"
    "${ROOT}/build/ios/embedded/guest_image.S")

target_include_directories(HaloCE PRIVATE
    host
    "${ROOT}/port/runtime"
    "${ROOT}/port/android/include"
    "${ROOT}/port/android/guest/runtime"
    "${ROOT}/port/linux/src"
    "${ROOT}/port/third_party/mbedtls/include"
    "${ROOT}/port/third_party/miniupnpc/include"
    "${ROOT}/build/ios/host"
    "${ROOT}/build/ios/gl_include"
    "${ROOT}/build/ios/embedded")

target_compile_definitions(HaloCE PRIVATE
    HALO_IOS=1
    MBEDTLS_THREADING_C
    MBEDTLS_THREADING_PTHREAD
    MINIUPNP_STATICLIB
    st_mtim=st_mtimespec
    st_atim=st_atimespec
    st_ctim=st_ctimespec)

target_compile_options(HaloCE PRIVATE -Wno-deprecated-declarations)
target_compile_options(HaloCE PRIVATE "$<$<COMPILE_LANGUAGE:OBJC>:-fobjc-arc>")

target_link_libraries(HaloCE PRIVATE
    SDL3::SDL3-static
    halo_miniupnpc
    halo_mbedtls
    "-framework Foundation"
    "-framework UIKit"
    "-framework OpenGLES"
    "-framework QuartzCore"
    "-framework CoreGraphics"
    "-framework CoreText")

if(HALO_TVOS)
    target_link_libraries(HaloCE PRIVATE "-framework Network" "-framework CoreImage")
    set_source_files_properties(Assets-tvOS.xcassets PROPERTIES MACOSX_PACKAGE_LOCATION Resources)
else()
    target_link_libraries(HaloCE PRIVATE "-framework UniformTypeIdentifiers")
    set_source_files_properties(Assets.xcassets PROPERTIES MACOSX_PACKAGE_LOCATION Resources)
endif()

set_target_properties(HaloCE PROPERTIES XCODE_ATTRIBUTE_ASSETCATALOG_COMPILER_APPICON_NAME "AppIcon")
file(GLOB HALO_LICENSES "${ROOT}/build/ios/licenses/*.txt")
target_sources(HaloCE PRIVATE ${HALO_LICENSES})
set_source_files_properties(${HALO_LICENSES} PROPERTIES MACOSX_PACKAGE_LOCATION Resources/Licenses)
set_target_properties(HaloCE PROPERTIES
    MACOSX_BUNDLE_INFO_PLIST "${CMAKE_CURRENT_SOURCE_DIR}/${HALO_INFO_PLIST}"
    XCODE_ATTRIBUTE_CLANG_ENABLE_OBJC_ARC YES
    XCODE_ATTRIBUTE_PRODUCT_BUNDLE_IDENTIFIER "${HALO_BUNDLE_IDENTIFIER}"
    XCODE_ATTRIBUTE_TARGETED_DEVICE_FAMILY "${HALO_DEVICE_FAMILY}"
    XCODE_ATTRIBUTE_CODE_SIGN_STYLE Automatic
    XCODE_ATTRIBUTE_HALO_RENDER_HEIGHT "${HALO_RENDER_HEIGHT}")
if(HALO_DEVELOPMENT_TEAM)
    set_target_properties(HaloCE PROPERTIES XCODE_ATTRIBUTE_DEVELOPMENT_TEAM "${HALO_DEVELOPMENT_TEAM}")
endif()
