import org.jetbrains.kotlin.gradle.dsl.JvmTarget

plugins {
    id("com.android.application")
    id("org.jetbrains.kotlin.android")
    id("org.jetbrains.kotlin.plugin.compose")
}

kotlin { compilerOptions { jvmTarget.set(JvmTarget.JVM_17) } }

val abi =
    providers
        .gradleProperty("abi")
        .getOrElse(if (System.getProperty("os.arch") == "aarch64") "arm64-v8a" else "x86_64")
val rustLibraries = layout.buildDirectory.dir("rust")

android {
    namespace = "io.ente.space"
    compileSdk = 36
    ndkVersion = "27.3.13750724"

    defaultConfig {
        applicationId = "io.ente.space.demo"
        minSdk = 26
        targetSdk = 36
        versionCode = 1
        versionName = "0.1.0"
        testInstrumentationRunner = "androidx.test.runner.AndroidJUnitRunner"
        ndk.abiFilters += abi
    }

    sourceSets["main"].apply {
        java.srcDir("generated")
        jniLibs.srcDir(rustLibraries)
    }

    buildFeatures {
        compose = true
        buildConfig = true
    }
    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
}

val bindings = file("generated/io/ente/space/bindings/space_unstable.kt")

tasks.named("preBuild") {
    doFirst {
        check(bindings.isFile) {
            "Missing Space bindings. Run 'cargo codegen native space' from rust/."
        }
    }
}

val buildRust by
    tasks.registering(Exec::class) {
        commandLine("bash", "build-rust.sh", abi, rustLibraries.get().asFile)
        doFirst { environment("ANDROID_NDK_HOME", android.ndkDirectory) }
    }

tasks
    .matching { it.name.startsWith("merge") && it.name.endsWith("JniLibFolders") }
    .configureEach { dependsOn(buildRust) }

dependencies {
    implementation(project(":accounts"))
    implementation(project(":accounts-runtime"))
    implementation(project(":widgets"))
    implementation("androidx.activity:activity-compose:1.8.2")
    implementation("androidx.compose.animation:animation")
    implementation("androidx.compose.material3:material3")
    implementation("androidx.compose.material:material-icons-core")
    implementation("androidx.compose.ui:ui")
    implementation(platform("androidx.compose:compose-bom:2025.02.00"))
    implementation("androidx.exifinterface:exifinterface:1.4.2")
    implementation("androidx.media3:media3-transformer:1.10.1")
    implementation("net.java.dev.jna:jna:5.18.1@aar")
    testImplementation("junit:junit:4.13.2")
    androidTestImplementation("androidx.test:runner:1.7.0")
}
