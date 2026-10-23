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
project(":file-transfer").projectDir = file("features/file-transfer")
project(":clipboard-sync").projectDir = file("features/clipboard-sync")
project(":remote-camera").projectDir = file("features/remote-camera")
project(":remote-audio").projectDir = file("features/remote-audio")
project(":find-device").projectDir = file("features/find-device")
project(":device").projectDir = file("features/device")
project(":secure-approval").projectDir = file("features/secure-approval")
