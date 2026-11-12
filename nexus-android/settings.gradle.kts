pluginManagement {
    repositories {
        google()
        mavenCentral()
        gradlePluginPortal()
    }
}

dependencyResolutionManagement {
    repositoriesMode.set(RepositoriesMode.FAIL_ON_PROJECT_REPOS)
    repositories {
        google()
        mavenCentral()
    }
}

rootProject.name = "Nexus"
include(":core")
include(":nexus-app")
include(":file-transfer")
include(":clipboard-sync")
include(":remote-camera")
include(":remote-audio")
include(":find-device")
include(":device")
include(":secure-approval")
include(":ui")
include(":activity-handoff")
include(":notifications")
include(":calls")
include(":messages")
include(":device-control")
include(":media-control")
include(":presence")
include(":photo-library")
include(":contacts")
include(":calendar")
include(":media-streaming")
include(":quiet-mode")
project(":file-transfer").projectDir = file("features/file-transfer")
project(":clipboard-sync").projectDir = file("features/clipboard-sync")
project(":remote-camera").projectDir = file("features/remote-camera")
project(":remote-audio").projectDir = file("features/remote-audio")
project(":find-device").projectDir = file("features/find-device")
project(":device").projectDir = file("features/device")
project(":secure-approval").projectDir = file("features/secure-approval")
project(":ui").projectDir = file("ui")
project(":activity-handoff").projectDir = file("features/activity-handoff")
project(":notifications").projectDir = file("features/notifications")
project(":calls").projectDir = file("features/calls")
project(":messages").projectDir = file("features/messages")
project(":device-control").projectDir = file("features/device-control")
project(":media-control").projectDir = file("features/media-control")
project(":presence").projectDir = file("features/presence")
project(":photo-library").projectDir = file("features/photo-library")
project(":contacts").projectDir = file("features/contacts")
project(":calendar").projectDir = file("features/calendar")
project(":media-streaming").projectDir = file("features/media-streaming")
project(":quiet-mode").projectDir = file("features/quiet-mode")
