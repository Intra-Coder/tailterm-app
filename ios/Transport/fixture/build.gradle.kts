plugins {
    alias(libs.plugins.kotlin.jvm)
    application
}

kotlin {
    jvmToolchain(21)
}

sourceSets.main {
    kotlin.srcDirs(".", "../../../fake-tailscale-ssh/src/main/kotlin")
    kotlin.exclude("build", "*.gradle.kts")
}

dependencies {
    implementation(libs.sshd.core)
    implementation(libs.sshd.sftp)
}

application {
    mainClass = "LauncherKt"
    applicationDefaultJvmArgs = listOf("-XX:ActiveProcessorCount=2", "-Xmx256m")
}
