cmake_minimum_required(VERSION 3.16)
project(Nexus LANGUAGES CXX)

set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)

set(NEXUS_FFI "${CMAKE_SOURCE_DIR}/../target/release/libnexus_ffi.a")

add_library(nexus_file_transfer STATIC
    features/file-transfer/DeviceList.cpp
    features/file-transfer/ByteFormat.cpp
)
target_include_directories(nexus_file_transfer PUBLIC features/file-transfer)

add_executable(NexusFileTransferTests
    features/file-transfer/Tests/main.cpp
)
target_link_libraries(NexusFileTransferTests PRIVATE nexus_file_transfer)

if(NOT EXISTS "${NEXUS_FFI}")
    add_custom_target(Nexus ALL
        COMMAND ${CMAKE_COMMAND} -E echo "Build the core first: cargo build -p nexus-ffi --release"
        COMMAND ${CMAKE_COMMAND} -E false
        VERBATIM
    )
else()
find_package(Qt6 REQUIRED COMPONENTS Widgets)
set(CMAKE_AUTOMOC ON)
add_executable(Nexus
    nexus-app/main.cpp
    nexus-app/MainWindow.cpp
    nexus-app/Session.cpp
    nexus-app/Core.cpp
    nexus-app/Uuid.cpp
    features/file-transfer/FilePage.cpp
    features/remote-desktop/Page.cpp
    features/clipboard-sync/Page.cpp
    features/shared-pointer/Page.cpp
    features/remote-camera/Page.cpp
    features/remote-audio/Page.cpp
    features/device-context/Page.cpp
    features/find-device/Page.cpp
)
target_include_directories(Nexus PRIVATE
    nexus-app
    features/file-transfer
    "${CMAKE_SOURCE_DIR}/../nexus-core/include"
)
target_link_libraries(Nexus PRIVATE
    Qt6::Widgets
    nexus_file_transfer
    "${NEXUS_FFI}"
    pthread
    dl
    m
    gcc_s
)
set_target_properties(Nexus PROPERTIES
    RUNTIME_OUTPUT_DIRECTORY "${CMAKE_SOURCE_DIR}/app"
)
endif()

enable_testing()
add_test(NAME file-transfer COMMAND NexusFileTransferTests)
