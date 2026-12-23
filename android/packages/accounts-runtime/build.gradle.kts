import org.jetbrains.kotlin.gradle.dsl.JvmTarget

plugins {
    id("com.android.library")
    id("org.jetbrains.kotlin.android")
}

kotlin { compilerOptions { jvmTarget.set(JvmTarget.JVM_17) } }

android {
    namespace = "io.ente.accounts"
    compileSdk = 36
    defaultConfig { minSdk = 26 }
    sourceSets["main"].java.srcDir("generated")
    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
}

val bindings = file("generated/io/ente/accounts/bindings/accounts.kt")

tasks.named("preBuild") {
    doFirst {
        check(bindings.isFile) {
            "Missing Accounts bindings. Run 'cargo codegen native accounts' from rust/."
        }
    }
}

dependencies {
    implementation(project(":keychain"))
    implementation("net.java.dev.jna:jna:5.18.1@aar")
    implementation("org.jetbrains.kotlinx:kotlinx-coroutines-core:1.8.0")
}
