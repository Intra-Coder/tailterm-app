plugins {
    alias(libs.plugins.android.application)
    alias(libs.plugins.kotlin.compose)
}

android {
    namespace = "tech.intrador.tailterm"
    compileSdk {
        version = release(37) { minorApiLevel = 1 }
    }

    defaultConfig {
        applicationId = "tech.intrador.tailterm"
        minSdk = 31
        targetSdk = 37
        versionCode = 1
        versionName = "0.1.0"
    }

    buildTypes {
        // The debug build under its own application ID and name (src/trial), so it installs beside
        // the owner's app: `./gradlew assembleTrial`. Its source set can't
        // be named "teste": CI rejects app/src/test*.
        create("trial") {
            initWith(getByName("debug"))
            applicationIdSuffix = ".teste"
            // :termlib has no trial build of its own.
            matchingFallbacks += "debug"
        }
    }

    buildFeatures {
        compose = true
    }

    androidResources {
        localeFilters += listOf("pt-rBR")
    }

    // https://developer.android.com/studio/write/lint#snapshot
    lint {
        // Fails lintDebug on any error not in the baseline (NewApi included).
        abortOnError = true
        // Regenerate with `./gradlew :app:updateLintBaseline` only to drop fixed entries.
        baseline = file("lint-baseline.xml")
        // values/ is already pt-BR; values-pt/ only overrides termlib's selection labels.
        disable += "MissingTranslation"
    }
}

androidComponents {
    // Keeps `./gradlew test` from compiling the trial copy.
    beforeVariants(selector().withBuildType("trial")) { variant ->
        variant.hostTests.values.forEach { it.enable = false }
    }
}

dependencies {
    implementation(project(":core"))
    implementation(libs.androidx.datastore.preferences)
    implementation(platform(libs.compose.bom))
    implementation(libs.compose.material3)
    implementation(libs.activity.compose)
    implementation(libs.navigationevent.compose)
    implementation(libs.lifecycle.viewmodel.compose)
    implementation(libs.kotlinx.coroutines.android)
    implementation(project(":termlib"))
    implementation(libs.coil.compose)
    implementation(libs.coil.gif)
    implementation(libs.telephoto.zoomable.image.coil3)
    implementation(libs.markdown.renderer.m3)
    implementation(libs.markdown.renderer.coil3)
}
