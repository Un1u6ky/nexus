plugins {
    id("com.android.application")
    id("org.jetbrains.kotlin.plugin.compose")
}

android {
    namespace = "nexus.android"
    compileSdk = 37

    defaultConfig {
        applicationId = "nexus.android"
        minSdk = 26
        targetSdk = 35
        versionCode = 1
        versionName = "1.0"
        // A Google Play build sets this to false: Play takes tips only through Play Billing.
        buildConfigField("boolean", "SHOW_DONATE", "true")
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
        buildConfig = true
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
    testImplementation("junit:junit:4.13.2")
    implementation(project(":core"))
    implementation(project(":file-transfer"))
    implementation(project(":clipboard-sync"))
    implementation(project(":remote-camera"))
    implementation(project(":remote-audio"))
    implementation(project(":find-device"))
    implementation(project(":device"))
    implementation(project(":secure-approval"))
    implementation(project(":ui"))
    implementation(project(":activity-handoff"))
    implementation(project(":notifications"))
    implementation(project(":calls"))
    implementation(project(":messages"))
    implementation(project(":device-control"))
    implementation(project(":media-control"))
    implementation(project(":presence"))
    implementation(project(":photo-library"))
    implementation(project(":contacts"))
    implementation(project(":calendar"))
    implementation(project(":media-streaming"))
    implementation(project(":quiet-mode"))
    val composeBom = platform("androidx.compose:compose-bom:2025.12.01")
    implementation(composeBom)
    implementation("androidx.activity:activity-compose:1.10.1")
    implementation("androidx.compose.material3:material3:1.5.0-beta02")
    implementation("androidx.compose.material:material-icons-extended")
    implementation("androidx.compose.ui:ui")
    implementation("androidx.compose.foundation:foundation")
    implementation("androidx.documentfile:documentfile:1.1.0")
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
