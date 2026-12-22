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
val jniLibs = layout.buildDirectory.dir("rust")

android {
    namespace = "io.ente.photos.lab"
    compileSdk = 36
    ndkVersion = "27.3.13750724"
    defaultConfig {
        applicationId = "io.ente.photos.lab"
        minSdk = 26
        targetSdk = 36
        versionCode = 1
        versionName = "0.1.0"
        testInstrumentationRunner = "androidx.test.runner.AndroidJUnitRunner"
        ndk.abiFilters += abi
    }
    buildFeatures {
        compose = true
        buildConfig = true
    }
    sourceSets["main"].jniLibs.srcDir(jniLibs)
    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
}

val buildRust by
    tasks.registering(Exec::class) {
        commandLine("bash", "build-rust.sh", abi, jniLibs.get().asFile)
        doFirst { environment("ANDROID_NDK_HOME", android.ndkDirectory) }
    }

tasks
    .matching { it.name.startsWith("merge") && it.name.endsWith("JniLibFolders") }
    .configureEach { dependsOn(buildRust) }

dependencies {
    implementation(project(":accounts"))
    implementation(project(":accounts-runtime"))
    implementation("androidx.activity:activity-compose:1.8.2")
    implementation("androidx.compose.material:material-icons-core")
    implementation("androidx.lifecycle:lifecycle-viewmodel-compose:2.7.0")
    androidTestImplementation("androidx.test:runner:1.7.0")
}
