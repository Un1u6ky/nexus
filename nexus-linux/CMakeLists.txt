cmake_minimum_required(VERSION 3.16)
project(Nexus VERSION 2.0 LANGUAGES C CXX)

set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)

set(NEXUS_FFI "${CMAKE_SOURCE_DIR}/../target/release/libnexus_ffi.a")
enable_testing()

# NEXUS_SANITIZE: every target with AddressSanitizer and UndefinedBehaviorSanitizer; a report stops the test.
# NEXUS_FUZZ: the packet fuzzers with libFuzzer (clang only). Without it they build with fuzz/FuzzDriver.cpp and
# CTest runs them on seeded random input.
# NEXUS_FEATURES_ONLY: the feature libraries and their tests, no window, so CI needs neither Qt nor the media packages.
option(NEXUS_SANITIZE "Build with ASan and UBSan" OFF)
option(NEXUS_FUZZ "Build the packet fuzzers with libFuzzer" OFF)
option(NEXUS_FEATURES_ONLY "Build only the feature libraries and tests" OFF)
if(NEXUS_SANITIZE)
    add_compile_options(-fsanitize=address,undefined -fno-sanitize-recover=all -fno-omit-frame-pointer -g)
    add_link_options(-fsanitize=address,undefined)
endif()
if(NEXUS_FUZZ)
    # Coverage for libFuzzer in the code the fuzzers reach, not only in the fuzzer itself.
    add_compile_options(-fsanitize=fuzzer-no-link)
endif()

# Each feature keeps its Qt-free logic in a small library with its own test,
# so ctest runs without a screen, Qt, or the core.
function(nexus_feature name dir)
    cmake_parse_arguments(FEATURE "" "" "SOURCES;TESTS;LINKS" ${ARGN})
    add_library(${name} STATIC ${FEATURE_SOURCES})
    target_include_directories(${name} PUBLIC ${dir})
    if(FEATURE_LINKS)
        target_link_libraries(${name} PUBLIC ${FEATURE_LINKS})
    endif()
    if(FEATURE_TESTS)
        add_executable(${name}_tests ${FEATURE_TESTS})
        target_link_libraries(${name}_tests PRIVATE ${name})
        add_test(NAME ${dir} COMMAND ${name}_tests)
    endif()
endfunction()

nexus_feature(nexus_file_transfer features/file-transfer
    SOURCES features/file-transfer/DeviceList.cpp features/file-transfer/ByteFormat.cpp features/file-transfer/OfferLine.cpp
    TESTS features/file-transfer/Tests/main.cpp)
nexus_feature(nexus_confirm_devices features/confirm-devices
    SOURCES features/confirm-devices/TrustSections.cpp
    TESTS features/confirm-devices/Tests/main.cpp
    LINKS nexus_file_transfer)
nexus_feature(nexus_device_context features/device-context
    SOURCES features/device-context/DeviceFacts.cpp
    TESTS features/device-context/Tests/main.cpp)
nexus_feature(nexus_clipboard_sync features/clipboard-sync
    SOURCES features/clipboard-sync/ClipboardBoard.cpp
    TESTS features/clipboard-sync/Tests/main.cpp)
nexus_feature(nexus_direct features/direct
    SOURCES features/direct/DirectPolicy.cpp
    TESTS features/direct/Tests/main.cpp)
nexus_feature(nexus_find_device features/find-device
    SOURCES features/find-device/FindTone.cpp features/find-device/Presence.cpp features/find-device/LeAtt.cpp
    TESTS features/find-device/Tests/main.cpp)
nexus_feature(nexus_remote_camera features/remote-camera
    SOURCES features/remote-camera/AnnexB.cpp
    TESTS features/remote-camera/Tests/main.cpp)
nexus_feature(nexus_remote_audio features/remote-audio
    SOURCES features/remote-audio/MicrophoneLevel.cpp
    TESTS features/remote-audio/Tests/main.cpp)
find_package(OpenSSL REQUIRED)
nexus_feature(nexus_remote_desktop features/remote-desktop
    SOURCES features/remote-desktop/Packet.cpp features/remote-desktop/MacKeys.cpp features/remote-desktop/Seal.cpp features/remote-desktop/CaptureFormat.cpp features/remote-desktop/HostHandshake.cpp
    TESTS features/remote-desktop/Tests/main.cpp
    LINKS OpenSSL::Crypto)
nexus_feature(nexus_secure_approval features/secure-approval
    SOURCES features/secure-approval/ApprovalResult.cpp
    TESTS features/secure-approval/Tests/main.cpp)
nexus_feature(nexus_activity_handoff features/activity-handoff
    SOURCES features/activity-handoff/HandoffLink.cpp
    TESTS features/activity-handoff/Tests/main.cpp)
nexus_feature(nexus_device_control features/device-control
    SOURCES features/device-control/VolumeStep.cpp
    TESTS features/device-control/Tests/main.cpp)
nexus_feature(nexus_remote_input features/remote-input
    SOURCES features/remote-input/TrackpadGesture.cpp
    TESTS features/remote-input/Tests/main.cpp)
nexus_feature(nexus_media_control features/media-control
    SOURCES features/media-control/MediaKeys.cpp
    TESTS features/media-control/Tests/main.cpp)
nexus_feature(nexus_virtual_display features/virtual-display
    SOURCES features/virtual-display/DisplaySize.cpp features/virtual-display/WaylandSession.cpp
    TESTS features/virtual-display/Tests/main.cpp)
nexus_feature(nexus_media_streaming features/media-streaming
    SOURCES features/media-streaming/SoundBuffer.cpp features/media-streaming/StreamMute.cpp
    TESTS features/media-streaming/Tests/main.cpp)
nexus_feature(nexus_photo_library features/photo-library
    SOURCES features/photo-library/ThumbQueue.cpp
    TESTS features/photo-library/Tests/main.cpp)
nexus_feature(nexus_contacts features/contacts
    SOURCES features/contacts/ContactSearch.cpp
    TESTS features/contacts/Tests/main.cpp)
nexus_feature(nexus_calendar features/calendar
    SOURCES features/calendar/CalendarDays.cpp
    TESTS features/calendar/Tests/main.cpp)
nexus_feature(nexus_calls features/calls
    SOURCES features/calls/PhoneNumber.cpp features/calls/CallRules.cpp features/calls/HeadsetRules.cpp
    TESTS features/calls/Tests/main.cpp)
nexus_feature(nexus_messages features/messages
    SOURCES features/messages/MessageDraft.cpp features/messages/SmsRules.cpp
    TESTS features/messages/Tests/main.cpp
    LINKS nexus_calls)
nexus_feature(nexus_notifications features/notifications
    SOURCES features/notifications/NotificationList.cpp features/notifications/Ancs.cpp
    TESTS features/notifications/Tests/main.cpp)
nexus_feature(nexus_presence features/presence
    SOURCES features/presence/PresenceRule.cpp
    TESTS features/presence/Tests/main.cpp)
nexus_feature(nexus_app_update features/app-update
    SOURCES features/app-update/UpdatePlan.cpp
    TESTS features/app-update/Tests/main.cpp)
nexus_feature(nexus_uninstall features/uninstall
    SOURCES features/uninstall/UninstallPlan.cpp
    TESTS features/uninstall/Tests/main.cpp)
if(TARGET nexus_uninstall_tests)
    target_compile_definitions(nexus_uninstall_tests PRIVATE NEXUS_SOURCE_DIR="${CMAKE_SOURCE_DIR}")
endif()
nexus_feature(nexus_quiet_mode features/quiet-mode
    SOURCES features/quiet-mode/QuietRules.cpp features/quiet-mode/QuietBluetooth.cpp
    TESTS features/quiet-mode/Tests/main.cpp
    LINKS OpenSSL::Crypto)
nexus_feature(nexus_web features/web
    SOURCES features/web/WebRules.cpp features/web/WebStatus.cpp
    TESTS features/web/Tests/main.cpp)
# The window's frame without Qt: section tabs, the device each section shows, kept between runs.
add_library(nexus_window_state STATIC nexus-app/SectionState.cpp nexus-app/DevicePermissions.cpp nexus-app/LaunchSplash.cpp)
target_include_directories(nexus_window_state PUBLIC nexus-app)
add_executable(nexus_window_state_tests nexus-app/Tests/SectionStateTests.cpp)
target_link_libraries(nexus_window_state_tests PRIVATE nexus_window_state)
add_test(NAME nexus-app/sections COMMAND nexus_window_state_tests)
add_executable(nexus_device_permissions_tests nexus-app/Tests/DevicePermissionsTests.cpp)
target_link_libraries(nexus_device_permissions_tests PRIVATE nexus_window_state)
add_test(NAME nexus-app/permissions COMMAND nexus_device_permissions_tests)
add_executable(nexus_launch_splash_tests nexus-app/Tests/LaunchSplashTests.cpp)
target_link_libraries(nexus_launch_splash_tests PRIVATE nexus_window_state)
add_test(NAME nexus-app/splash COMMAND nexus_launch_splash_tests)

# Packet fuzzers: bytes anyone on the LAN can send to the screen (47623) and pointer (47621) ports.
function(nexus_fuzzer name source)
    add_executable(${name} ${source})
    target_link_libraries(${name} PRIVATE ${ARGN})
    if(NEXUS_FUZZ)
        target_compile_options(${name} PRIVATE -fsanitize=fuzzer)
        target_link_options(${name} PRIVATE -fsanitize=fuzzer)
    else()
        target_sources(${name} PRIVATE fuzz/FuzzDriver.cpp)
        add_test(NAME fuzz/${name} COMMAND ${name})
    endif()
endfunction()
nexus_fuzzer(nexus_fuzz_desktop features/remote-desktop/Tests/FuzzPacket.cpp nexus_remote_desktop)
add_library(nexus_pointer_wire STATIC features/shared-pointer/PointerWire.cpp)
target_include_directories(nexus_pointer_wire PUBLIC features/shared-pointer)
target_link_libraries(nexus_pointer_wire PUBLIC nexus_remote_desktop)
nexus_fuzzer(nexus_fuzz_pointer features/shared-pointer/Tests/FuzzPointer.cpp nexus_pointer_wire)

# The shared-pointer test also checks the core's pointer step and packet, so it needs the core.
if(EXISTS "${NEXUS_FFI}")
    add_executable(nexus_shared_pointer_tests features/shared-pointer/Tests/main.cpp features/shared-pointer/DropPlan.cpp features/shared-pointer/PointerSide.cpp)
    target_include_directories(nexus_shared_pointer_tests PRIVATE "${CMAKE_SOURCE_DIR}/../nexus-core/include")
    target_link_libraries(nexus_shared_pointer_tests PRIVATE nexus_pointer_wire "${NEXUS_FFI}" pthread dl m gcc_s)
    add_test(NAME features/shared-pointer COMMAND nexus_shared_pointer_tests)

    # /usr/lib/nexus/install-update: the root helper of Update for the .deb, .rpm, and Arch package. It checks
    # the signed list itself with the core, so it links the core but not Qt.
    add_executable(nexus-install-update features/app-update/InstallUpdate.cpp)
    target_compile_definitions(nexus-install-update PRIVATE NEXUS_VERSION="${PROJECT_VERSION}")
    target_include_directories(nexus-install-update PRIVATE "${CMAKE_SOURCE_DIR}/../nexus-core/include")
    target_link_libraries(nexus-install-update PRIVATE nexus_app_update "${NEXUS_FFI}" pthread dl m gcc_s)
endif()

if(NEXUS_FEATURES_ONLY)
    return()
endif()

if(NOT EXISTS "${NEXUS_FFI}")
    add_custom_target(Nexus ALL
        COMMAND ${CMAKE_COMMAND} -E echo "Build the core first: cargo build -p nexus-ffi --release"
        COMMAND ${CMAKE_COMMAND} -E false
        VERBATIM
    )
    return()
endif()

find_package(Qt6 REQUIRED COMPONENTS Widgets DBus Network)
find_package(PkgConfig REQUIRED)
pkg_check_modules(MEDIA REQUIRED IMPORTED_TARGET libavdevice libavformat libavcodec libavutil libswscale libpipewire-0.3 avahi-client libei-1.0 libsecret-1 x11 xkbcommon)
set(CMAKE_AUTOMOC ON)
set(CMAKE_AUTORCC ON)
# The icons and the Russian table make rcc emit a multi-megabyte C++ array; compiling it takes
# about a minute and a half and a lot of memory. Big resources embed the same data after compiling
# the generated placeholder with the qt_add_big_resources pass 1/pass 2 rcc step instead.
function(nexus_add_resources out)
    # Qt compiles the placeholder in a separate object library. It needs PIC to reference
    # protected symbols in QtCore, such as qt_resourceFeatureZstd, without copy relocations.
    set(CMAKE_POSITION_INDEPENDENT_CODE ON)
    qt_add_big_resources(resources nexus-app/nexus.qrc)
    set(${out} ${resources} PARENT_SCOPE)
endfunction()
nexus_add_resources(NEXUS_RESOURCES)

add_executable(Nexus
    nexus-app/main.cpp
    nexus-app/MainWindow.cpp
    nexus-app/DeviceMenu.cpp
    nexus-app/DevicesPage.cpp
    nexus-app/SplashView.cpp
    nexus-app/SystemTheme.cpp
    nexus-app/Sidebar.cpp
    nexus-app/L.cpp
    nexus-app/DesktopEntry.cpp
    nexus-app/ExtraPackages.cpp
    nexus-app/DesktopNotify.cpp
    nexus-app/SendDialog.cpp
    nexus-app/Page.hpp
    nexus-app/Session.cpp
    nexus-app/Core.cpp
    nexus-app/KeyStore.cpp
    nexus-app/XBridge.cpp
    nexus-app/SystemClipboard.cpp
    nexus-app/PrimaryScreen.cpp
    nexus-app/Uuid.cpp
    nexus-app/ui/Icons.cpp
    nexus-app/ui/Ui.cpp
    nexus-app/ui/WindowChrome.cpp
    ${NEXUS_RESOURCES}
    features/file-transfer/FilePage.cpp
    features/file-transfer/TransferChime.cpp
    features/device-context/DevicePage.cpp
    features/clipboard-sync/ClipboardPage.cpp
    features/direct/Direct.cpp
    features/direct/DirectNetwork.cpp
    features/find-device/FindPage.cpp
    features/find-device/BluetoothNearby.cpp
    nexus-app/PhoneMedia.cpp
    nexus-app/WebRuntime.hpp
    nexus-app/WebRuntime.cpp
    features/remote-camera/LocalCameraCapture.cpp
    features/remote-camera/CameraDecoder.cpp
    features/remote-camera/CameraPage.cpp
    features/remote-audio/PipeWireMicrophone.cpp
    features/remote-audio/AudioPage.cpp
    nexus-app/DesktopPortal.cpp
    nexus-app/Mdns.cpp
    features/remote-desktop/ScreenStream.cpp
    features/remote-desktop/GpuFrames.cpp
    features/remote-desktop/HevcEncoder.cpp
    features/remote-desktop/DesktopHost.cpp
    features/remote-desktop/DesktopViewer.cpp
    features/remote-desktop/DesktopPage.cpp
    features/remote-desktop/DesktopProbe.cpp
    features/shared-pointer/PointerWire.cpp
    features/shared-pointer/DropPlan.cpp
    features/shared-pointer/PointerSide.cpp
    features/shared-pointer/PointerDrag.cpp
    features/shared-pointer/InputCapture.cpp
    features/shared-pointer/PointerEngine.cpp
    features/shared-pointer/PointerPage.cpp
    features/secure-approval/DeviceApproval.cpp
    features/activity-handoff/HandoffPage.cpp
    features/device-control/SystemControl.cpp
    features/device-control/RemotePage.cpp
    features/remote-input/PhoneTrackpad.cpp
    features/remote-input/SyntheticTouchpad.cpp
    features/virtual-display/VirtualDisplayPage.cpp
    features/virtual-display/MonitorModes.cpp
    features/media-streaming/PipeWireSound.cpp
    features/media-streaming/SoundPage.cpp
    features/photo-library/PhotosPage.cpp
    features/contacts/ContactsPage.cpp
    features/calendar/CalendarPage.cpp
    features/calls/CallsPage.cpp
    features/calls/CallWindow.cpp
    features/calls/CallWindowHost.cpp
    features/calls/PhoneSync.cpp
    features/calls/PhoneHeadset.cpp
    features/calls/PhoneHeadsetPanel.cpp
    features/calls/HeadsetAudio.cpp
    features/notifications/AncsClient.cpp
    features/notifications/NotificationsPage.cpp
    features/notifications/CodeClipboard.cpp
    features/quiet-mode/QuietPage.cpp
    features/web/WebPage.cpp
    features/presence/PresenceCenter.cpp
    features/app-update/AppUpdater.cpp
    features/uninstall/UninstallDialog.cpp
)
target_compile_definitions(Nexus PRIVATE NEXUS_VERSION="${PROJECT_VERSION}")
target_include_directories(Nexus PRIVATE
    nexus-app
    features/shared-pointer
    features/device-control
    features/web
    features/remote-desktop
    features/remote-camera
    features/remote-audio
    features/media-streaming
    "${CMAKE_SOURCE_DIR}/../nexus-core/include"
)
target_link_libraries(Nexus PRIVATE
    Qt6::Widgets
    Qt6::DBus
    Qt6::Network
    nexus_window_state
    nexus_file_transfer
    nexus_confirm_devices
    nexus_secure_approval
    nexus_activity_handoff
    nexus_device_control
    nexus_remote_input
    nexus_media_control
    nexus_virtual_display
    nexus_media_streaming
    nexus_photo_library
    nexus_contacts
    nexus_calendar
    nexus_calls
    nexus_messages
    nexus_notifications
    nexus_quiet_mode
    nexus_web
    nexus_app_update
    nexus_uninstall
    nexus_presence
    nexus_device_context
    nexus_clipboard_sync
    nexus_direct
    nexus_find_device
    nexus_remote_camera
    nexus_remote_audio
    nexus_remote_desktop
    PkgConfig::MEDIA
    "${NEXUS_FFI}"
    pthread
    dl
    m
    gcc_s
)

# Scripts/build-package.sh builds into a folder of its own, so app/Nexus and a Nexus running from it stay.
set(NEXUS_APP_DIR "${CMAKE_SOURCE_DIR}/app" CACHE PATH "Folder the Nexus binary is written to")
set_target_properties(Nexus PROPERTIES
    RUNTIME_OUTPUT_DIRECTORY "${NEXUS_APP_DIR}"
)
# A Nexus running from this checkout is closed before app/Nexus is replaced, as the Windows build does;
# a Nexus started from another folder is left alone.
add_custom_command(TARGET Nexus PRE_LINK
    COMMAND sh "${CMAKE_SOURCE_DIR}/Scripts/close-running.sh" "${NEXUS_APP_DIR}/Nexus"
    VERBATIM
)

# The Session closing while a thread still sends (needs Qt and the core).
add_executable(nexus_session_tests
    nexus-app/Tests/SessionTests.cpp
    nexus-app/Session.cpp
    features/file-transfer/TransferChime.cpp
    nexus-app/Core.cpp
    nexus-app/KeyStore.cpp
    nexus-app/Uuid.cpp
)
target_include_directories(nexus_session_tests PRIVATE nexus-app "${CMAKE_SOURCE_DIR}/../nexus-core/include")
target_link_libraries(nexus_session_tests PRIVATE Qt6::Widgets Qt6::DBus nexus_window_state nexus_file_transfer PkgConfig::MEDIA "${NEXUS_FFI}" pthread dl m gcc_s)
add_test(NAME nexus-app/session COMMAND nexus_session_tests)
