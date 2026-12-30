import java.util.Properties
import org.jetbrains.kotlin.gradle.dsl.JvmTarget

plugins {
    id("com.android.application")
    id("org.jetbrains.kotlin.android")
    id("org.jetbrains.kotlin.plugin.compose")
}

kotlin { compilerOptions { jvmTarget.set(JvmTarget.JVM_17) } }

val keystorePropsFile = file("key.properties")
val keystoreProps = Properties()
val hasReleaseKeystore = keystorePropsFile.exists()

if (hasReleaseKeystore) {
    keystorePropsFile.inputStream().use { keystoreProps.load(it) }
}

val abi =
    providers
        .gradleProperty("abi")
        .getOrElse(if (System.getProperty("os.arch") == "aarch64") "arm64-v8a" else "x86_64")
val rustLibraries = layout.buildDirectory.dir("rust")

android {
    namespace = "io.ente.space"
    compileSdk = 36
    ndkVersion = "27.3.13750724"

    signingConfigs {
        if (hasReleaseKeystore) {
            create("release") {
                storeFile = file(keystoreProps.getProperty("storeFile"))
                storePassword = keystoreProps.getProperty("storePassword")
                keyAlias = keystoreProps.getProperty("keyAlias")
                keyPassword = keystoreProps.getProperty("keyPassword")
            }
        }
    }

    defaultConfig {
        applicationId = "com.ente.space"
        minSdk = 26
        targetSdk = 36
        versionCode = providers.gradleProperty("versionCode").orNull?.toInt() ?: 1
        versionName = "0.1.0"
        ndk.abiFilters += abi
    }

    flavorDimensions += "distribution"

    productFlavors {
        create("play") { dimension = "distribution" }
        create("foss") { dimension = "distribution" }
    }

    buildTypes {
        release {
            if (hasReleaseKeystore) {
                signingConfig = signingConfigs.getByName("release")
            }
        }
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

val bindings = file("generated/io/ente/space/bindings/space.kt")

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
    implementation(project(":keychain"))
    implementation(project(":widgets"))
    implementation("androidx.activity:activity-compose:1.8.2")
    implementation("androidx.compose.animation:animation")
    implementation("androidx.compose.material3:material3")
    implementation("androidx.compose.material:material-icons-core")
    implementation("androidx.compose.ui:ui")
    implementation(platform("androidx.compose:compose-bom:2025.02.00"))
    implementation("androidx.emoji2:emoji2-emojipicker:1.7.0")
    implementation("androidx.exifinterface:exifinterface:1.4.2")
    implementation("androidx.media3:media3-transformer:1.10.1")
    implementation("net.java.dev.jna:jna:5.18.1@aar")
    "playImplementation"("com.google.firebase:firebase-messaging:24.1.1")
}
