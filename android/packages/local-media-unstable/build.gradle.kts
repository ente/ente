import org.jetbrains.kotlin.gradle.dsl.JvmTarget

plugins {
    id("com.android.library")
    id("org.jetbrains.kotlin.android")
}

kotlin { compilerOptions { jvmTarget.set(JvmTarget.JVM_17) } }

android {
    namespace = "io.ente.localmedia"
    compileSdk = 36
    defaultConfig { minSdk = 30 }
    sourceSets["main"].java.srcDir("generated")
    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
}

val bindings = file("generated/io/ente/localmedia/bindings/local_media_unstable.kt")

tasks.named("preBuild") {
    doFirst {
        check(bindings.isFile) {
            "Missing local media bindings. Run 'cargo codegen native local-media' from rust/."
        }
    }
}

dependencies {
    implementation("androidx.annotation:annotation:1.7.1")
    implementation("net.java.dev.jna:jna:5.18.1@aar")
}
