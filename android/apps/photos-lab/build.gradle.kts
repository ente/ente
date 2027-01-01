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
val jniLibs = layout.buildDirectory.dir("rust")

android {
    namespace = "io.ente.photos.lab"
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
        applicationId = "io.ente.photos.lab"
        minSdk = 30
        targetSdk = 36
        versionCode = providers.gradleProperty("versionCode").orNull?.toInt() ?: 1
        versionName = "0.1.0"
        testInstrumentationRunner = "androidx.test.runner.AndroidJUnitRunner"
        ndk.abiFilters += abi
    }
    buildTypes {
        release {
            if (hasReleaseKeystore) {
                signingConfig = signingConfigs.getByName("release")
            }
        }
    }
    buildFeatures {
        compose = true
        buildConfig = true
    }
    sourceSets["main"].java.srcDir("generated")
    sourceSets["main"].jniLibs.srcDir(jniLibs)
    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
}

val bindings = file("generated/io/ente/photos/lab/bindings/photos_lab_unstable.kt")

tasks.named("preBuild") {
    doFirst {
        check(bindings.isFile) {
            "Missing Photos Lab bindings. Run 'cargo codegen native photos-lab' from rust/."
        }
    }
}

val buildRust by
    tasks.registering(Exec::class) {
        outputs.dir(jniLibs)
        outputs.upToDateWhen { false }
        commandLine("bash", "build-rust.sh", abi, jniLibs.get().asFile)
        doFirst { environment("ANDROID_NDK_HOME", android.ndkDirectory) }
    }

tasks
    .matching { it.name.startsWith("merge") && it.name.endsWith("JniLibFolders") }
    .configureEach { dependsOn(buildRust) }

dependencies {
    implementation(project(":accounts"))
    implementation(project(":accounts-runtime"))
    implementation(project(":device-media"))
    implementation(project(":local-media-unstable"))
    implementation("androidx.activity:activity-compose:1.8.2")
    implementation("androidx.compose.material:material-icons-core")
    implementation("androidx.lifecycle:lifecycle-viewmodel-compose:2.7.0")
    implementation("com.github.bumptech.glide:glide:5.0.7")
    implementation("net.java.dev.jna:jna:5.18.1@aar")
    annotationProcessor("com.github.bumptech.glide:compiler:5.0.7")
    annotationProcessor("com.google.guava:guava:33.8.0-jre")
    androidTestImplementation("androidx.test:runner:1.7.0")
}
