plugins {
    alias(libs.plugins.android.application)
    alias(libs.plugins.kotlin.compose)
    alias(libs.plugins.kotlin.serialization)
}

val releaseSigning = listOf("MACDECK_KEYSTORE", "MACDECK_STORE_PASSWORD", "MACDECK_KEY_ALIAS", "MACDECK_KEY_PASSWORD")
    .associateWith { providers.environmentVariable(it).orNull }
require(releaseSigning.values.all { it.isNullOrBlank() } || releaseSigning.values.all { !it.isNullOrBlank() }) {
    "Set all four MACDECK signing environment variables, or none for an unsigned build."
}

abstract class BundleProjectLicense : DefaultTask() {
    @get:InputFile
    abstract val licenseFile: RegularFileProperty

    @get:OutputDirectory
    abstract val destination: DirectoryProperty

    @TaskAction
    fun includeLicense() {
        licenseFile.get().asFile.copyTo(destination.file("LICENSE").get().asFile, overwrite = true)
    }
}

val bundleProjectLicense by tasks.registering(BundleProjectLicense::class) {
    licenseFile.set(rootProject.file("../LICENSE"))
    destination.set(layout.buildDirectory.dir("generated/assets/license"))
}

android {
    namespace = "com.example.macdeck"
    sourceSets["main"].assets.directories.add(rootProject.file("../LICENSES").path)
    compileSdk = 36
    buildToolsVersion = "37.0.0"

    defaultConfig {
        applicationId = "com.example.macdeck"
        minSdk = 24
        targetSdk = 36
        versionCode = 25
        versionName = "1.4.7"

        testInstrumentationRunner = "androidx.test.runner.AndroidJUnitRunner"
    }

    signingConfigs {
        if (!releaseSigning["MACDECK_KEYSTORE"].isNullOrBlank()) {
            create("release") {
                storeFile = file(releaseSigning.getValue("MACDECK_KEYSTORE")!!)
                storePassword = releaseSigning.getValue("MACDECK_STORE_PASSWORD")
                keyAlias = releaseSigning.getValue("MACDECK_KEY_ALIAS")
                keyPassword = releaseSigning.getValue("MACDECK_KEY_PASSWORD")
            }
        }
    }
    buildTypes {
        release {
            signingConfig = signingConfigs.findByName("release")
            optimization {
                enable = true
            }
        }
        create("preview") {
            initWith(getByName("release"))
            // Preserve the installed identity for updates from MacDeck Preview.
            applicationIdSuffix = ".preview"
            signingConfig = null
            matchingFallbacks += "release"
        }
    }
    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_11
        targetCompatibility = JavaVersion.VERSION_11
    }
    buildFeatures {
        compose = true
    }
    packaging {
        jniLibs {
            useLegacyPackaging = true
        }
    }
}

androidComponents.onVariants { variant ->
    variant.sources.assets?.addGeneratedSourceDirectory(bundleProjectLicense, BundleProjectLicense::destination)
}

dependencies {
    implementation(libs.androidx.fragment)
    implementation(libs.zxing.embedded)
    implementation(platform(libs.androidx.compose.bom))
    implementation(libs.androidx.activity.compose)
    implementation(libs.androidx.compose.material3)
    implementation(libs.material.icons.extended)
    implementation(libs.androidx.compose.ui)
    implementation(libs.androidx.compose.ui.graphics)
    implementation(libs.androidx.compose.ui.tooling.preview)
    implementation(libs.androidx.core.ktx)
    implementation(libs.androidx.lifecycle.runtime.ktx)
    implementation(libs.okhttp)
    implementation(libs.jmdns)
    implementation(libs.kotlinx.serialization.json)
    implementation(libs.coil.compose)
    implementation(libs.coil.gif)
    implementation(libs.androidx.biometric)
    testImplementation(libs.junit)
    androidTestImplementation(platform(libs.androidx.compose.bom))
    androidTestImplementation(libs.androidx.compose.ui.test.junit4)
    androidTestImplementation(libs.androidx.espresso.core)
    androidTestImplementation(libs.androidx.junit)
    debugImplementation(libs.androidx.compose.ui.test.manifest)
    debugImplementation(libs.androidx.compose.ui.tooling)
}
