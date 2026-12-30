import java.io.ByteArrayOutputStream
import java.security.MessageDigest
import javax.inject.Inject
import org.gradle.process.ExecOperations

// termlib's published Kotlin sources plus patches/, with the .so files and the resources taken
// unchanged from the published AAR, so no NDK or CMake is needed. consumer-rules.pro is a copy of
// the AAR's. Why, how to upgrade and how to leave: docs/adr/0004-patch-termlib-sources.md.
plugins {
    alias(libs.plugins.android.library)
    alias(libs.plugins.kotlin.compose)
}

val termlibVersion = libs.versions.termlib.get()

// Neither artifact reaches a classpath: they are only unpacked.
val upstreamAar = configurations.create("upstreamAar") { isTransitive = false; isCanBeConsumed = false }
val upstreamSources = configurations.create("upstreamSources") { isTransitive = false; isCanBeConsumed = false }

dependencies {
    upstreamAar("org.connectbot:termlib:$termlibVersion@aar")
    upstreamSources("org.connectbot:termlib:$termlibVersion:sources@jar")

    // As in the published POM; the app's BOM decides the Compose versions.
    implementation(platform(libs.compose.bom))
    implementation("androidx.compose.ui:ui")
    implementation("androidx.compose.ui:ui-graphics")
    implementation("androidx.compose.ui:ui-tooling-preview")
    implementation("androidx.compose.foundation:foundation")
    implementation("androidx.compose.runtime:runtime")
    implementation("androidx.compose.material3:material3")
    implementation("androidx.core:core-ktx:1.20.0")
    implementation("androidx.appcompat:appcompat:1.8.0")
    implementation("com.google.android.material:material:1.14.0")
    implementation("org.slf4j:slf4j-api:2.0.20")
    runtimeOnly("org.jetbrains.kotlin:kotlin-parcelize-runtime:${libs.versions.kotlin.get()}")

    testImplementation(libs.junit)
}

android {
    namespace = "org.connectbot.terminal"
    compileSdk {
        version = release(37) { minorApiLevel = 1 }
    }
    defaultConfig {
        minSdk = 31
        consumerProguardFiles("consumer-rules.pro")
    }
    buildFeatures {
        compose = true
    }
}

/** Unpacks one part of a published artifact, after checking the artifact's SHA-256. */
abstract class UnpackPublished : DefaultTask() {
    @get:InputFiles @get:PathSensitive(PathSensitivity.NONE) abstract val artifact: ConfigurableFileCollection
    @get:Input abstract val sha256: Property<String>
    @get:Input abstract val part: Property<String>
    @get:OutputDirectory abstract val output: DirectoryProperty
    @get:Inject abstract val archives: ArchiveOperations
    @get:Inject abstract val files: FileSystemOperations

    @TaskAction
    open fun unpack() {
        val file = artifact.singleFile
        val actual = MessageDigest.getInstance("SHA-256").digest(file.readBytes()).joinToString("") { "%02x".format(it) }
        if (actual != sha256.get()) {
            throw GradleException(
                "${file.name} is not the file this build expects.\n" +
                    "  expected SHA-256 ${sha256.get()}\n  found SHA-256    $actual\n" +
                    "After an intended termlib upgrade, update the checksums in termlib/build.gradle.kts " +
                    "(docs/adr/0004-patch-termlib-sources.md). Otherwise do not use this file.",
            )
        }
        val prefix = part.get()
        files.sync {
            from(archives.zipTree(file)) {
                include("$prefix/**")
                eachFile { path = path.removePrefix("$prefix/") }
                includeEmptyDirs = false
            }
            into(output)
        }
    }
}

/** The published Kotlin sources with every patch in patches/ applied, in name order and without fuzz. */
abstract class PatchSources : UnpackPublished() {
    @get:InputFiles @get:PathSensitive(PathSensitivity.NAME_ONLY) abstract val patches: ConfigurableFileCollection
    @get:Inject abstract val processes: ExecOperations

    @TaskAction
    override fun unpack() {
        super.unpack()
        patches.files.sortedBy { it.name }.forEach { patch ->
            val log = ByteArrayOutputStream()
            val result = try {
                processes.exec {
                    workingDir(output)
                    // The same paths as a diff of termlib itself: a/lib/src/main/java/org/…
                    commandLine("patch", "-p6", "-F0", "-N", "-i", patch.absolutePath)
                    standardOutput = log
                    errorOutput = log
                    isIgnoreExitValue = true
                }
            } catch (e: Exception) {
                throw GradleException("Building termlib needs the `patch` program, which did not start: ${e.message}", e)
            }
            if (result.exitValue != 0) {
                throw GradleException(
                    "termlib/patches/${patch.name} does not apply to ${artifact.singleFile.name}:\n" +
                        log.toString().trim().prependIndent("  ") + "\n" +
                        "Regenerate the patch, or delete it if this termlib already has the change " +
                        "(docs/adr/0004-patch-termlib-sources.md).",
                )
            }
        }
    }
}

val aarSha256 = "1db56c7a3030164029271688b2947b0fb58a56dad165fd78dc7f3d1b00c94835"
val sourcesSha256 = "9dcb508f5edb8309babe3d8378bebf258c69423409c86628aa50326559650e7c"

val patchSources = tasks.register<PatchSources>("patchTermlibSources") {
    artifact.from(upstreamSources)
    sha256.set(sourcesSha256)
    part.set("org")
    patches.from(fileTree("patches") { include("*.patch") })
}
val unpackResources = tasks.register<UnpackPublished>("unpackTermlibResources") {
    artifact.from(upstreamAar)
    sha256.set(aarSha256)
    part.set("res")
}
val unpackNative = tasks.register<UnpackPublished>("unpackTermlibNative") {
    artifact.from(upstreamAar)
    sha256.set(aarSha256)
    part.set("jni")
}

androidComponents {
    onVariants { variant ->
        variant.sources.kotlin!!.addGeneratedSourceDirectory(patchSources, PatchSources::output)
        variant.sources.res!!.addGeneratedSourceDirectory(unpackResources, UnpackPublished::output)
        variant.sources.jniLibs!!.addGeneratedSourceDirectory(unpackNative, UnpackPublished::output)
    }
}
