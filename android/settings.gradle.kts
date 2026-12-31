pluginManagement {
    repositories {
        google()
        gradlePluginPortal()
        mavenCentral()
    }
}

dependencyResolutionManagement {
    repositoriesMode.set(RepositoriesMode.FAIL_ON_PROJECT_REPOS)
    repositories {
        google()
        mavenCentral()
        maven { url = uri("https://jitpack.io") }
        // Ente's custom prebuilt ONNX Runtime AAR is resolved straight from
        // its GitHub release; its SHA-256 is pinned in
        // android/gradle/verification-metadata.xml.
        exclusiveContent {
            forRepository {
                ivy {
                    name = "enteOnnxRuntimePackaging"
                    url = uri("https://github.com/ente/ort-packaging/releases/download")
                    patternLayout { artifact("ort-[revision]/[artifact]-[revision].[ext]") }
                    metadataSources { artifact() }
                }
            }
            filter { includeGroup("io.ente.onnxruntime") }
        }
    }
}

rootProject.name = "android"

include(":accounts", ":accounts-runtime")

project(":accounts").projectDir = file("packages/accounts")

project(":accounts-runtime").projectDir = file("packages/accounts-runtime")

include(":components")

project(":components").projectDir = file("packages/components")

include(":device-media")

project(":device-media").projectDir = file("packages/device-media")

include(":ensu")

project(":ensu").projectDir = file("apps/ensu")

include(":ensu:app", ":ensu:rust")

include(":fonts")

project(":fonts").projectDir = file("packages/fonts")

include(":keychain", ":local-media-unstable", ":photos-lab", ":space", ":widgets")

project(":keychain").projectDir = file("packages/keychain")

project(":local-media-unstable").projectDir = file("packages/local-media-unstable")

project(":photos-lab").projectDir = file("apps/photos-lab")

project(":space").projectDir = file("apps/space")

project(":widgets").projectDir = file("packages/widgets")
