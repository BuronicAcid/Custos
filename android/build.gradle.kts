plugins {
    id("com.android.application") version "8.13.2"
    id("org.jetbrains.kotlin.android") version "2.2.21"
    id("org.jetbrains.kotlin.plugin.compose") version "2.2.21"
}

val runtime = file(providers.gradleProperty("custosRuntime").getOrElse("../.build/portable/android"))

android {
    namespace = "com.bernic.custos"
    compileSdk = 36
    buildToolsVersion = "36.0.0"
    defaultConfig {
        applicationId = "com.bernic.custos"
        minSdk = 26
        targetSdk = 36
        versionCode = 7
        versionName = "0.5.0"
        ndk { abiFilters += "arm64-v8a" }
        testInstrumentationRunner = "androidx.test.runner.AndroidJUnitRunner"
    }
    sourceSets["main"].apply {
        java.srcDir(runtime.resolve("java"))
        jniLibs.srcDir(runtime.resolve("jniLibs"))
        assets.srcDir(runtime.resolve("Assets"))
        res.srcDir(runtime.resolve("res"))
    }
    // LÖVE loads the bundled Lovely module by its private native library path.
    packaging.jniLibs.useLegacyPackaging = true
    buildFeatures { compose = true }
    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
    buildTypes {
        debug { applicationIdSuffix = ".debug" }
        release {
            isMinifyEnabled = false
        }
    }
}

kotlin { jvmToolchain(17) }

dependencies {
    val compose = platform("androidx.compose:compose-bom:2025.10.01")
    implementation(compose)
    implementation("androidx.activity:activity-compose:1.11.0")
    implementation("androidx.lifecycle:lifecycle-viewmodel-compose:2.9.4")
    implementation("androidx.lifecycle:lifecycle-runtime-compose:2.9.4")
    implementation("androidx.navigation:navigation-compose:2.9.5")
    implementation("androidx.compose.material3:material3")
    implementation("androidx.compose.material:material-icons-extended")
    implementation("androidx.compose.ui:ui-tooling-preview")
    implementation("androidx.documentfile:documentfile:1.1.0")
    implementation("com.google.zxing:core:3.5.3")
    debugImplementation("androidx.compose.ui:ui-tooling")
    androidTestImplementation(compose)
    androidTestImplementation("androidx.compose.ui:ui-test-junit4")
    androidTestImplementation("androidx.test.ext:junit:1.3.0")
    debugImplementation("androidx.compose.ui:ui-test-manifest")
}

tasks.register("checkCustosRuntime") {
    inputs.dir(runtime)
    doLast {
        listOf("Assets/custos.love", "Assets/Presets/Steamodded.zip",
               "jniLibs/arm64-v8a/liblove.so", "jniLibs/arm64-v8a/libcustos_jni.so",
               "jniLibs/arm64-v8a/libcustos_lovely.so", "jniLibs/arm64-v8a/libcustos_core.so")
            .forEach { check(runtime.resolve(it).isFile) { "Missing $it. Run scripts/portable.py android" } }
    }
}

tasks.matching { it.name == "assembleRelease" || it.name == "assembleDebug" }.configureEach {
    dependsOn("checkCustosRuntime")
}
