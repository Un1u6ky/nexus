cmake_minimum_required(VERSION 3.22.1)
project(nexus_jni C)

if(NOT NEXUS_INCLUDE)
    message(FATAL_ERROR "NEXUS_INCLUDE is not set")
endif()

set(NEXUS_FFI "${CMAKE_CURRENT_SOURCE_DIR}/../jniLibs/${ANDROID_ABI}/libnexus_ffi.so")
if(NOT EXISTS "${NEXUS_FFI}")
    message(FATAL_ERROR "libnexus_ffi.so is missing for ${ANDROID_ABI}. Install Rust and the Android NDK, then rebuild.")
endif()

add_library(nexus_ffi SHARED IMPORTED)
set_target_properties(nexus_ffi PROPERTIES IMPORTED_LOCATION "${NEXUS_FFI}")

add_library(nexus_jni SHARED nexus_jni.c)
target_include_directories(nexus_jni PRIVATE "${NEXUS_INCLUDE}")
target_link_libraries(nexus_jni nexus_ffi)
