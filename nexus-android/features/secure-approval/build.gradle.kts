plugins {
    id("com.android.library")
}

android {
    namespace = "nexus.android.approval"
    compileSdk = 37
    defaultConfig { minSdk = 26 }
    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
}

kotlin {
    compilerOptions {
        jvmTarget.set(org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17)
    }
}

dependencies {
    implementation(project(":core"))
    api("androidx.biometric:biometric:1.1.0")
    testImplementation("junit:junit:4.13.2")
}
