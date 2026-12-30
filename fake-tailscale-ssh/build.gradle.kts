// Test-only support: an in-process SSH server that behaves like Tailscale SSH.
// Other modules depend on it with testImplementation; the app never ships it.
plugins {
    alias(libs.plugins.kotlin.jvm)
}

kotlin {
    jvmToolchain(21)
}

dependencies {
    api(libs.sshd.core)
    api(libs.sshd.sftp)
    testImplementation(libs.junit)
}
