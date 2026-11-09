import java.util.Properties

plugins {
    id("com.android.library")
}

android {
    namespace = "nexus.android.core"
    compileSdk = 37

    defaultConfig {
        minSdk = 26
        externalNativeBuild {
            cmake {
                abiFilters += listOf("arm64-v8a", "x86_64")
                val include = rootProject.projectDir.parentFile.resolve("nexus-core/include").absolutePath.replace("\\", "/")
                arguments += "-DNEXUS_INCLUDE=$include"
            }
        }
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    externalNativeBuild {
        cmake {
            path = file("src/main/cpp/CMakeLists.txt")
        }
    }
}

kotlin {
    compilerOptions {
        jvmTarget.set(org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17)
    }
}

dependencies {
    testImplementation("junit:junit:4.13.2")
    testImplementation("org.json:json:20240303")
}

val buildNexusCore = tasks.register<Exec>("buildNexusCore") {
    group = "build"
    description = "Build libnexus_ffi.so for arm64-v8a and x86_64"
    val repo = rootProject.projectDir.parentFile
    val dest = layout.projectDirectory.dir("src/main/jniLibs").asFile
    val windows = System.getProperty("os.name").lowercase().contains("windows")
    inputs.dir(repo.resolve("nexus-core"))
    outputs.file(dest.resolve("arm64-v8a/libnexus_ffi.so"))
    outputs.file(dest.resolve("x86_64/libnexus_ffi.so"))
    doFirst {
        val sdk = localProperties("sdk.dir")
            ?: System.getenv("ANDROID_HOME")
            ?: System.getenv("ANDROID_SDK_ROOT")
            ?: throw GradleException("Android SDK not found. Install it from the Android SDK Manager.")
        val ndk = file(sdk).resolve("ndk").listFiles()
            ?.filter { it.isDirectory }
            ?.maxByOrNull { it.name }
            ?: throw GradleException("Install NDK (Side by side) from the Android SDK Manager. Rust with the aarch64-linux-android and x86_64-linux-android targets is required.")
        if (windows) {
            commandLine(
                "powershell",
                "-NoProfile",
                "-ExecutionPolicy",
                "Bypass",
                "-File",
                rootProject.file("Scripts/build-core.ps1").absolutePath,
                "-Ndk",
                ndk.absolutePath,
                "-Repo",
                repo.absolutePath,
                "-Dest",
                dest.absolutePath,
            )
        } else {
            commandLine(
                "sh",
                rootProject.file("Scripts/build-core.sh").absolutePath,
                ndk.absolutePath,
                repo.absolutePath,
                dest.absolutePath,
            )
        }
    }
}

tasks.configureEach {
    if (name.contains("CMake") || name.contains("externalNativeBuild") || name == "preBuild") {
        dependsOn(buildNexusCore)
    }
}

fun localProperties(key: String): String? {
    val propertiesFile = rootProject.file("local.properties")
    if (!propertiesFile.exists()) return null
    val properties = Properties()
    propertiesFile.inputStream().use { properties.load(it) }
    return properties.getProperty(key)
}
