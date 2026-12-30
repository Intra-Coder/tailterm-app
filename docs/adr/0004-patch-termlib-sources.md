# termlib built from its published sources plus our patches

Status: accepted

When Tailterm used termlib 0.4.0, it patched four problems in the terminal component: copied text loses spaces and gains line breaks, only typing returns to the end of the output, a program that opens a full screen can leave the view stuck in the history, and the history stops at 1,000 lines and slips under the reader once full. The module `:termlib` therefore compiles termlib's published Kotlin sources with the patches in `termlib/patches/`, and takes the native libraries and the resources unchanged from the published AAR. Both files come from Maven Central and are checked against the SHA-256 in `termlib/build.gradle.kts`.

Tailterm builds against termlib 0.5.2. The app supplies the 10,000-line
limit through `TerminalEmulatorFactory.create`. The history patch retains
the eviction count used to anchor the view when history is full.

## What is changed

Each patch is one subject. They apply in name order, so the ones after a dropped patch may need regenerating.

| Patch | Change | Origin |
|---|---|---|
| `0001-copied-text.patch` | Copy keeps the space at a soft wrap and the first line's indentation | ours |
| `0002-wrap-in-parts.patch` | A line that arrives in parts copies as one line | [PR #393](https://github.com/connectbot/termlib/pull/393) by Zoltán Boncz, commit `c8ac43d88adac805b795cbc950f562bbb5c8be09`, reapplied to 0.5.2 |
| `0003-scroll-controller.patch` | Public `ScrollController`; the alternate screen has no history to scroll; a drag or fling is not moved by arriving output | ours |
| `0004-long-history.patch` | The reading position survives a full history | ours, after the idea of [PR #381](https://github.com/connectbot/termlib/pull/381) by GlassOnTin |

## Considered Options

- **Wait for upstream.** Rejected for now: the changes were not in a release on 2026-12-24.
- **Fork termlib and build it whole.** Rejected: it needs the NDK and CMake on every machine and in CI, and replaces native libraries nobody here changes.
- **Copy the changed files into the repository.** Rejected: an upgrade would silently keep old copies, whereas a patch that no longer applies stops the build.

## Consequences

- The build needs the `patch` program, which macOS has and Debian's `dpkg-dev` pulls in. The build stops with the name of the patch, or of the file and both checksums, when a patch does not apply or a checksum differs.
- The patches must keep the Kotlin side of the native interface as published: `TerminalNative`, `TerminalCallbacks`, `CellData`, `ScreenTransfer`, and how `PackedCells` reads. The native library looks them up by name, so a mismatch fails only when the app runs.
- `termlib/check-apk.sh` compares the debug APK, or the trial copy given as an argument, with the published AAR: the native libraries, one copy of each class, and the classes and functions the native side uses. Run it after changing a patch or the version.
- The native library reports a column left empty by a wide character that did not fit as a space. Copy drops one blank last column before such a character, so a real space in exactly that column is lost, as before the patch.
- `termlib/src/test` runs without the native library. It cannot cover lines that arrive in parts, a drag or fling under arriving output, or the count of dropped lines inside the emulator; these were checked with the native library on a Mac and need a try on the phone after each change.
- termlib's own tests are not run by our build. Its `TerminalAccessibleOutputTest` uses the upstream factory default of 1,000 lines. Tailterm sets 10,000 at the app's factory call.
- Tailterm leaves inline images off. In 0.5.2 the image store also uses the configured history limit. With images on, updates can copy the whole history, so measure before enabling them.

Measured on 2026-12-25 on a Mac JVM with the real native library, 50 columns, 10 lines per update, history full:

| | 1,000 lines | 10,000 lines |
|---|---|---|
| Median time per update | 30–33 µs | 30–38 µs |
| Memory allocated per update | 33 KB | 34 KB |
| Memory kept per tab | 1.2 MB | 11.8 MB |

An update shares the unchanged pages of the history instead of copying them. The memory per tab grows with the number of columns.

## How to upgrade

1. Change `termlib` in `gradle/libs.versions.toml` and both checksums in `termlib/build.gradle.kts`, computed from the files on Maven Central.
2. Compare the dependencies with the new POM and `consumer-rules.pro` with `proguard.txt` in the new AAR.
3. Delete each patch the new version already contains; check #393 and #381 first. Regenerate the others from a checkout of the new tag: `git diff` there gives the paths the build expects. Check that `0004` still tracks evictions from the published history.
4. Update the source pin in `termlib/check-session.sh` and run the reconnect and history checks. Run `./gradlew test assembleDebug lintDebug` and `termlib/check-apk.sh`, then try on the phone: copying a long command as it is typed, dragging the history while output arrives, reading with more than 10,000 lines of output, and opening a full-screen program from the history.
5. Update the modification notice in `app/src/main/assets/licenses/termlib_apache_2_0.txt` and the termlib section of `docs/agents/libraries.md`.

## How to leave

When upstream has the changes, or they are no longer worth their upkeep: replace `project(":termlib")` in `app/build.gradle.kts` with `org.connectbot:termlib:<version>`, remove `:termlib` from `settings.gradle.kts`, delete `termlib/`, and remove the modification notice and the test exception in `CODING_STANDARDS.md`. Without `0003`, also remove `BackToEndButton.kt`, its two strings and icon, and the `onScrollControllerAvailable` use in `ReadingTerminal.kt` and `TerminalWithExtraKeys.kt`.
