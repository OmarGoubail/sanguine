plugins {
    id("com.android.application")
    id("org.jetbrains.kotlin.android")
}

android {
    namespace = "io.sanguine.reader"
    compileSdk = 35
    buildToolsVersion = "35.0.0"
    // The NDK that strips the engine libraries when they are packaged; the engine module builds with the same one.
    ndkVersion = "28.2.13676358"

    defaultConfig {
        applicationId = "io.sanguine.reader"
        minSdk = 28
        targetSdk = 35
        versionCode = 1
        versionName = "0.1"
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
    kotlinOptions { jvmTarget = "17" }

    testOptions {
        unitTests.isIncludeAndroidResources = true
        unitTests.all { it.maxHeapSize = "1g" }
    }
}

dependencies {
    implementation(project(":engine"))

    testImplementation("junit:junit:4.13.2")
    // Real org.json for plain JVM tests; android.jar only has stubs.
    testImplementation("org.json:json:20240303")
    testImplementation("org.robolectric:robolectric:4.14.1")
}
