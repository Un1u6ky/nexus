plugins {
    id("com.android.application")
    id("org.jetbrains.kotlin.plugin.compose")
}

// Every release raises versionName. versionCode follows from it, so Android always sees a newer number:
// 1.2.3 is 10203. Minor and patch stay below 100.
val nexusVersionName = "1.3"
fun versionCodeOf(name: String): Int {
    val parts = name.split('.').map { it.toInt() } + listOf(0, 0, 0)
    require(parts[1] < 100 && parts[2] < 100) { "versionName $name: minor and patch must stay below 100" }
    return parts[0] * 10_000 + parts[1] * 100 + parts[2]
}

// The release key from Scripts/make-release-key.sh, named in ~/.gradle/gradle.properties. Without it the release
// APK stays unsigned, as before.
val releaseStore = providers.gradleProperty("nexusReleaseStoreFile").orNull

android {
    namespace = "nexus.android"
    compileSdk = 37

    defaultConfig {
        applicationId = "nexus.android"
        minSdk = 26
        targetSdk = 35
        versionCode = versionCodeOf(nexusVersionName)
        versionName = nexusVersionName
        // A Google Play build sets this to false: Play takes tips only through Play Billing.
        buildConfigField("boolean", "SHOW_DONATE", "true")
        // Update from Settings › About. A store build (Google Play, F-Droid) sets this to false: the store updates.
        buildConfigField("boolean", "SELF_UPDATE", "true")
    }

    signingConfigs {
        if (releaseStore != null) {
            create("release") {
                storeFile = file(releaseStore)
                storePassword = providers.gradleProperty("nexusReleaseStorePassword").get()
                keyAlias = providers.gradleProperty("nexusReleaseKeyAlias").getOrElse("nexus-release")
                keyPassword = providers.gradleProperty("nexusReleaseKeyPassword").orNull ?: storePassword
            }
        }
    }

    buildTypes {
        release {
            signingConfig = signingConfigs.findByName("release")
            // R8 shrinks and optimizes the release build. What the JNI bridge calls by name is kept by
            // core/consumer-rules.pro; the rest of the app needs no reflection rules.
            isMinifyEnabled = true
            isShrinkResources = true
            proguardFiles(getDefaultProguardFile("proguard-android-optimize.txt"), "proguard-rules.pro")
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
    implementation(project(":app-update"))
    implementation(project(":file-transfer"))
    implementation(project(":clipboard-sync"))
    implementation(project(":remote-camera"))
    implementation(project(":remote-audio"))
    implementation(project(":find-device"))
    implementation(project(":direct"))
    implementation(project(":device"))
    implementation(project(":secure-approval"))
    implementation(project(":ui"))
    implementation(project(":activity-handoff"))
    implementation(project(":notifications"))
    implementation(project(":calls"))
    implementation(project(":messages"))
    implementation(project(":device-control"))
    implementation(project(":remote-input"))
    implementation(project(":media-control"))
    implementation(project(":presence"))
    implementation(project(":photo-library"))
    implementation(project(":contacts"))
    implementation(project(":calendar"))
    implementation(project(":media-streaming"))
    implementation(project(":quiet-mode"))
    implementation(project(":virtual-display"))
    val composeBom = platform("androidx.compose:compose-bom:2026.09.00")
    implementation(composeBom)
    implementation("androidx.activity:activity-compose:1.13.0")
    implementation("androidx.window:window:1.5.0")
    implementation("androidx.compose.material3:material3:1.5.0")
    implementation("androidx.compose.material:material-icons-extended")
    implementation("androidx.compose.ui:ui")
    implementation("androidx.compose.foundation:foundation")
    implementation("androidx.documentfile:documentfile:1.1.0")
    // Something pulls in Fragment 1.2.5, whose activity results lint refuses in a release build.
    implementation("androidx.fragment:fragment:1.9.2")
    implementation("androidx.lifecycle:lifecycle-viewmodel-compose:2.11.1")
    implementation("androidx.lifecycle:lifecycle-viewmodel-ktx:2.11.1")
    implementation("androidx.core:core-ktx:1.20.0")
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
