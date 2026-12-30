plugins { id("com.android.library") }

val engine = layout.projectDirectory.dir("../../engine")
val generated = layout.buildDirectory.dir("generated/reader")
val libs = generated.map { it.dir("jniLibs/arm64-v8a") }
val assetsDir = generated.map { it.dir("assets") }

android {
    namespace = "io.sanguine.engine"
    compileSdk = 35
    buildToolsVersion = "35.0.0"
    ndkVersion = "28.2.13676358"
    defaultConfig {
        minSdk = 28
        ndk { abiFilters += "arm64-v8a" }
    }
    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
    sourceSets["main"].apply {
        jniLibs.srcDir(generated.map { it.dir("jniLibs") })
        assets.srcDir(assetsDir)
    }
}

val ndkHome = androidComponents.sdkComponents.sdkDirectory.map { it.dir("ndk/${android.ndkVersion}") }
val buildReader by tasks.registering(Exec::class) {
    inputs.files(engine.asFileTree.matching {
        include("workspace.blood", "package.lock", "pkg/**/*.blood", "tools/desk/*.blood")
    })
    inputs.file(ndkHome.map { it.file("source.properties") })
    outputs.file(libs.map { it.file("libsanguine.so") })
    outputs.file(generated.map { it.file("sanguine.h") })
    workingDir(engine)
    doFirst { environment("ANDROID_NDK_HOME", ndkHome.get().asFile) }
    commandLine("blood", "build", "desk", "--target", "android-arm64", "--emit", "cdylib", "--opt", "1",
        "--emit-header", generated.get().file("sanguine.h"), "-o", libs.get().file("libsanguine.so"))
}

val linkReader by tasks.registering(Exec::class) {
    inputs.files(buildReader)
    inputs.file("src/main/c/reader.c")
    outputs.file(libs.map { it.file("libsanguine_jni.so") })
    doFirst {
        executable(ndkHome.get().asFileTree.matching {
            include("toolchains/llvm/prebuilt/*/bin/aarch64-linux-android28-clang")
        }.singleFile)
    }
    args("-shared", "-fPIC", "-O2", "-Wall", "-Werror", "-I${generated.get()}", "src/main/c/reader.c",
        "-L${libs.get()}", "-lsanguine", "-Wl,-z,defs,-soname,libsanguine_jni.so",
        "-o", libs.get().file("libsanguine_jni.so"))
}

val readerAssets by tasks.registering(Sync::class) {
    from(engine.dir("assets/fonts")) { include("Literata-*.ttf"); into("fonts") }
    from(engine.dir("licenses")) { include("*.txt"); into("licenses") }
    from(engine.file("pkg/bloodbuzz/LICENSE")) { into("licenses"); rename { "bloodbuzz-MIT.txt" } }
    into(assetsDir)
}

tasks.named("preBuild") { dependsOn(linkReader, readerAssets) }
