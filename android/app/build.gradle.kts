plugins {
    id("com.android.application")
    id("org.jetbrains.kotlin.plugin.compose")
}

// One version for every platform: the core's.
val fxmpVersion = Regex("^version = \"(.*)\"", RegexOption.MULTILINE)
    .find(rootDir.resolve("../crates/apple/Cargo.toml").readText())!!.groupValues[1]

android {
    namespace = "hr.pvt.fxmp"
    compileSdk = 37
    defaultConfig {
        applicationId = "hr.pvt.fxmp"
        minSdk = 26
        // 37 needs the ACCESS_LOCAL_NETWORK permission, asked at run time, to reach SMB servers.
        targetSdk = 36
        versionName = fxmpVersion
        // 0.2.1 is 2001, as the Tauri builds counted.
        versionCode = fxmpVersion.split(".").map { it.toInt() }.let { (a, b, c) -> a * 1_000_000 + b * 1000 + c }
        // JNA brings every processor; the core is built for these.
        ndk { abiFilters += listOf("arm64-v8a", "armeabi-v7a") }
        buildConfigField("String", "COMMIT", "\"${System.getenv("FXMP_COMMIT") ?: ""}\"")
        buildConfigField("String", "DATE", "\"${System.getenv("FXMP_DATE") ?: ""}\"")
    }
    buildTypes {
        debug {
            // Beside the installed app, with data of its own.
            applicationIdSuffix = ".dev"
        }
        release {
            isMinifyEnabled = true
            isShrinkResources = true
            proguardFiles(getDefaultProguardFile("proguard-android-optimize.txt"), "proguard-rules.pro")
        }
    }
    buildFeatures {
        buildConfig = true
        compose = true
    }
    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
    sourceSets["main"].apply {
        kotlin.directories.add("generated/kotlin")
        jniLibs.directories.add("generated/jniLibs")
        // locales/*.json and third-party-licenses.txt, copied by scripts/build-android.sh.
        assets.directories.add("generated/assets")
    }
    testOptions.unitTests.isReturnDefaultValues = true
}

dependencies {
    implementation(platform("androidx.compose:compose-bom:2026.09.00"))
    implementation("androidx.compose.material3:material3")
    implementation("androidx.activity:activity-compose:1.13.1")
    implementation("org.jetbrains.kotlinx:kotlinx-coroutines-android:1.10.2")
    implementation("net.java.dev.jna:jna:5.19.1@aar")
    testImplementation("junit:junit:4.13.2")
    testImplementation("org.json:json:20240303")
}
