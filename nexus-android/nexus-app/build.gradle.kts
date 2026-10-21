plugins {
    id("com.android.application")
    id("org.jetbrains.kotlin.plugin.compose")
}

android {
    namespace = "nexus.android"
    compileSdk = 35

    defaultConfig {
        applicationId = "nexus.android"
        minSdk = 26
        targetSdk = 35
        versionCode = 1
        versionName = "0.1"
    }

    buildTypes {
        release {
            isMinifyEnabled = false
        }
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    buildFeatures {
        compose = true
    }

    packaging {
        jniLibs {
            useLegacyPackaging = true
        }
    }
}

kotlin {
    compilerOptions {
        jvmTarget.set(org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17)
    }
}

dependencies {
    implementation(project(":core"))
    implementation(project(":file-transfer"))
    implementation(project(":clipboard-sync"))
    implementation(project(":remote-camera"))
    implementation(project(":remote-audio"))
    implementation(project(":find-device"))
    implementation(project(":device"))
    val composeBom = platform("androidx.compose:compose-bom:2024.10.01")
    implementation(composeBom)
    implementation("androidx.activity:activity-compose:1.9.3")
    implementation("androidx.compose.material3:material3")
    implementation("androidx.compose.ui:ui")
    implementation("androidx.compose.foundation:foundation")
    implementation("androidx.lifecycle:lifecycle-viewmodel-compose:2.8.7")
    implementation("androidx.lifecycle:lifecycle-viewmodel-ktx:2.8.7")
    implementation("androidx.core:core-ktx:1.15.0")
}

tasks.configureEach {
    if (name == "assembleDebug" || name == "assembleRelease") {
        doLast {
            val variant = if (name.contains("Release")) "release" else "debug"
            val apkDir = layout.buildDirectory.dir("outputs/apk/$variant").get().asFile
            val dest = rootProject.layout.projectDirectory.dir("app").asFile
            dest.mkdirs()
            apkDir.listFiles()?.filter { it.extension == "apk" }?.forEach { apk ->
                apk.copyTo(dest.resolve("Nexus.apk"), overwrite = true)
            }
            dest.resolve("Nexus-debug.apk").delete()
            dest.resolve("Nexus-release.apk").delete()
        }
    }
}
