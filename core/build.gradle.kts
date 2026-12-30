plugins {
    alias(libs.plugins.kotlin.jvm)
    alias(libs.plugins.kotlin.serialization)
    alias(libs.plugins.animalsniffer)
}

kotlin {
    jvmToolchain(21)
}

dependencies {
    api(libs.kotlinx.coroutines.core)
    implementation(libs.sshlib)
    // The listing's pt-BR collator, pinned so the JVM and every phone read names alike.
    implementation(libs.icu4j)
    implementation(libs.kotlinx.serialization.json)
    // The Markdown preview's HTML entity names, decoded with its link destinations.
    implementation(libs.jsoup)
    testImplementation(libs.junit)
    testImplementation(project(":fake-tailscale-ssh"))
    // The app runs :core on Android 12 (minSdk 31); `check` fails on any JDK API missing there.
    signature(variantOf(libs.android.api31.signature) { artifactType("signature") })
}

// Every build that packages :core, the app's assembleDebug included, runs the API check first.
tasks.jar {
    dependsOn("animalsnifferMain")
}

tasks.test {
    testLogging {
        events("failed")
        exceptionFormat = org.gradle.api.tasks.testing.logging.TestExceptionFormat.FULL
    }
}
