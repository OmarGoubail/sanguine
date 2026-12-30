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

rootProject.name = "Sanguine"
include(":app")
include(":engine")
// The engine module lives in engine/. A build can point at another checkout of it with -Psanguine.engineDir=PATH.
providers.gradleProperty("sanguine.engineDir").orNull?.let { project(":engine").projectDir = file(it) }
