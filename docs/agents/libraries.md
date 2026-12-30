# Libraries and platform: gotchas

Facts that cost review rounds in the MVP and that neither the code nor
the build output tells you. Each bullet names the behaviour, where Tailterm
handles it, and its source. When a version changes, re-check the bullets of
that section against the new source.

## sshlib 0.6.11 (`org.connectbot.sshlib:sshlib`)

- **Auth is `none` only.** After `none` fails, sshlib falls back to
  `keyboard-interactive` even when every handler callback returns null; only
  throwing a sentinel from `onAuthMethodsAvailable` stops it, and the sentinel
  comes back as `AuthResult.Error(cause = sentinel)`. Source:
  [AuthHandler.kt](https://github.com/connectbot/sshlib/blob/v0.6.11/sshlib/src/main/kotlin/org/connectbot/sshlib/AuthHandler.kt),
  [SshConnection.kt](https://github.com/connectbot/sshlib/blob/v0.6.11/sshlib/src/main/kotlin/org/connectbot/sshlib/client/SshConnection.kt).
- **No auth timeout** exists in `SshClientConfig`; bound auth with `withTimeout`
  and race it against `disconnectedFlow`, because teardown does not complete the
  generic auth wait. Source:
  [SshClientConfig.kt](https://github.com/connectbot/sshlib/blob/v0.6.11/sshlib/src/main/kotlin/org/connectbot/sshlib/SshClientConfig.kt),
  [SshConnection.kt](https://github.com/connectbot/sshlib/blob/v0.6.11/sshlib/src/main/kotlin/org/connectbot/sshlib/client/SshConnection.kt).
- **`handshakeTimeoutMs` covers the whole key exchange**, a suspended
  `HostKeyVerifier.verify` included. A verifier that waits for the owner needs
  `handshakeTimeoutMs = 0`; `SshTerminalSession` bounds only the time until the
  host key arrives. Source:
  [SshConnection.kt](https://github.com/connectbot/sshlib/blob/v0.6.11/sshlib/src/main/kotlin/org/connectbot/sshlib/client/SshConnection.kt).
- **Host keys.** `PublicKey.encoded` is the SSH wire blob, not X.509; the
  OpenSSH fingerprint is SHA-256 over it, Base64 without padding. `verify` runs
  on every key exchange, but on a re-exchange sshlib itself throws
  `SshException("Host key changed during re-key")` before the verifier sees a
  different key; `SshTerminalSession.keyChangedOnRekey` maps that message to
  HostKeyMismatch. `addKeys`/`removeKeys` (OpenSSH `hostkeys-00`) stay no-ops so
  a Machine cannot extend its own pins. The default `hostKeyAlgorithms` may
  negotiate an unpinned key type, so `preferPinnedAlgorithms` (`HostKeyPins.kt`)
  moves pinned types first. Source:
  [HostKeyVerifier.kt](https://github.com/connectbot/sshlib/blob/v0.6.11/sshlib/src/main/kotlin/org/connectbot/sshlib/HostKeyVerifier.kt),
  [SshConnection.kt](https://github.com/connectbot/sshlib/blob/v0.6.11/sshlib/src/main/kotlin/org/connectbot/sshlib/client/SshConnection.kt),
  [OpenSSH sshkey.c](https://github.com/openssh/openssh-portable/blob/master/sshkey.c).
- **stdout and stderr are separate queues.** stdout EOF does not mean stderr is
  drained, and Tailscale SSH writes its termination reason on stderr; keep
  draining stderr until it closes before emitting Closed. After an abrupt TCP
  close `exitInfo` completes with null, never a status. Source:
  [SshSession.kt](https://github.com/connectbot/sshlib/blob/v0.6.11/sshlib/src/main/kotlin/org/connectbot/sshlib/SshSession.kt),
  [SessionChannel.kt](https://github.com/connectbot/sshlib/blob/v0.6.11/sshlib/src/main/kotlin/org/connectbot/sshlib/client/SessionChannel.kt),
  [tailssh.go](https://github.com/tailscale/tailscale/blob/v1.106.4/ssh/tailssh/tailssh.go#L1385-L1410),
- **Disconnects have no single exception type**: packet-loop faults arrive as a
  `Throwable` on `disconnectedFlow`, an SSH disconnect as null. Source:
  [SshConnection.kt](https://github.com/connectbot/sshlib/blob/v0.6.11/sshlib/src/main/kotlin/org/connectbot/sshlib/client/SshConnection.kt).
- **The default TCP transport falls back across every resolved address**, but
  Tailterm dials literal tailnet addresses only (`MachineAddressResolver.kt`),
  so it races them itself (`Dial.connectFirst`, Happy Eyeballs, 250 ms) and
  never falls back after the first SSH byte. Source:
  [KtorTcpTransport.kt](https://github.com/connectbot/sshlib/blob/v0.6.11/sshlib/src/main/kotlin/org/connectbot/sshlib/transport/KtorTcpTransport.kt),
- **SFTP reads on one handle can overlap.** `read` sends an explicit offset;
  `SftpDispatcher.request` locks only admission and framing, then awaits the reply
  outside the lock. The receive loop matches replies by ID to a pending request,
  so reply order need not match offset order. Cancellation removes the pending
  waiter; it does not recall a request already sent. `SftpRemoteFiles` keeps a
  bounded window and writes in offset order. Source:
  [SftpClientImpl.kt](https://github.com/connectbot/cbssh/blob/v0.6.11/sshlib/src/main/kotlin/org/connectbot/sshlib/client/sftp/SftpClientImpl.kt#L98-L126),
  [SftpDispatcher.kt](https://github.com/connectbot/cbssh/blob/v0.6.11/sshlib/src/main/kotlin/org/connectbot/sshlib/client/sftp/SftpDispatcher.kt#L79-L229).
- **Every SFTP request has its own 30 s to be answered**
  (`sftpRequestTimeoutMs`), counted from when it was sent, and an expired one
  returns an `IoError` with a `TimeoutException`, which reads as a disconnect.
  Replies share the network, so 16 chunks of 32 KiB asked for together expire
  below about 17 KB/s. `SftpRemoteFiles.copyContent` sizes its window by how long
  each reply took. Source:
  [SftpDispatcher.kt](https://github.com/connectbot/cbssh/blob/v0.6.11/sshlib/src/main/kotlin/org/connectbot/sshlib/client/sftp/SftpDispatcher.kt#L79-L170),
  [SshClientConfig.kt](https://github.com/connectbot/cbssh/blob/v0.6.11/sshlib/src/main/kotlin/org/connectbot/sshlib/SshClientConfig.kt).
- **SFTP calls can throw on a lost connection**, although `SftpClient` documents
  results only: a request caught while the queue closes gets an `SshException`
  (`TransportException` is one kind) or the queue's `CancellationException`,
  about 1 in 4,000 random drops. `mappingTransportFailures` reads both as a
  disconnect. Source:
  [SftpPacketIO.kt](https://github.com/connectbot/cbssh/blob/v0.6.11/sshlib/src/main/kotlin/org/connectbot/sshlib/client/sftp/SftpPacketIO.kt),
  [SessionChannel.kt](https://github.com/connectbot/cbssh/blob/v0.6.11/sshlib/src/main/kotlin/org/connectbot/sshlib/client/SessionChannel.kt#L367-L389).

## termlib 0.5.2 (`org.connectbot:termlib`) and its libvterm

- **Keyboard output is asynchronous.** `onKeyboardInput` never runs on the
  caller's thread: IME text, `dispatchKey`/`dispatchCharacter` and `pasteText`
  all post through one `Handler`, IME text and paste as one batch. State set at
  key time cannot be paired with its bytes; decide from the bytes
  (`KeyboardBytes.kt`). Source:
  [TerminalEmulator.kt](https://github.com/connectbot/termlib/blob/0.5.2/lib/src/main/java/org/connectbot/terminal/TerminalEmulator.kt),
- **`Terminal` needs the concrete `TerminalEmulatorImpl`** (sealed interface), so
  the emulator cannot be wrapped; filter bytes before `writeInput`. Source:
  [TerminalEmulator.kt](https://github.com/connectbot/termlib/blob/0.5.2/lib/src/main/java/org/connectbot/terminal/TerminalEmulator.kt),
  [api.txt](https://github.com/connectbot/termlib/blob/0.5.2/lib/api.txt).
- **Native memory-safety fixes shipped in 0.5.0.** The 0.5.2 AAR carries
  those fixes, including keeping restored cursor positions and scroll regions
  within the screen after resize. `Osc52Filter` still isolates clipboard
  operations and retains its write-boundary safeguard for the string-fragment
  bug in 0.4.0. Source:
  [changelog](https://github.com/connectbot/termlib/blob/0.5.2/CHANGELOG.md),
  [vendoring notes](https://github.com/connectbot/termlib/blob/0.5.2/lib/src/main/cpp/libvterm/README.termlib).
- **OSC 52 is parsed by libvterm's rules, not the spec's**: the command number is
  numeric (`052` is 52), NUL and DEL inside it are skipped, CAN/SUB cancel, and
  stdout and stderr reach the emulator as one ordered stream. `Osc52Filter`
  models that parser over the combined stream. Source:
  [parser.c](https://github.com/connectbot/termlib/blob/0.5.2/lib/src/main/cpp/libvterm/src/parser.c),
  [OscParser.kt](https://github.com/connectbot/termlib/blob/0.5.2/lib/src/main/java/org/connectbot/terminal/OscParser.kt),
- **Paste is unfiltered**: native `pasteText` passes control bytes through and
  brackets only when the remote enabled bracketed paste. Tailterm replaces NUL,
  EOT, ENQ, BS, ESC and DEL with spaces (xterm's default) and turns line breaks
  into CR, both in `Session.requestPaste`. Source:
  [Terminal.cpp](https://github.com/connectbot/termlib/blob/0.5.2/lib/src/main/cpp/Terminal.cpp),
  [keyboard.c](https://github.com/connectbot/termlib/blob/0.5.2/lib/src/main/cpp/libvterm/src/keyboard.c),
- **One-finger drags only move local scrollback**: nothing reaches the program,
  except the PageUp/PageDown of `onPageGesture` (left third only), and no public API tells alternate screen or mouse mode. Tailterm reads the
  modes from the output (`TerminalModes`) and `ReadingTerminal` consumes the
  drag in the Initial pass, which makes termlib abandon its gesture.
  Upstream [PR](https://github.com/connectbot/termlib/pull/259) and
  [PR](https://github.com/connectbot/termlib/pull/448) are absent from 0.5.2.
- **Copy, jump to the end and reading position** still use patches in
  `termlib/patches/`. The app requests 10,000 rows via the upstream
  `maxScrollbackLines` parameter. The bundled Kotlin sources and the AAR's
  resources and native libraries are pinned to 0.5.2. See
  [ADR 0004](../adr/0004-patch-termlib-sources.md).
- **Input, cursor and links.** The IME and accessibility review follow the
  displayed emulator. In compose mode, Gboard can dictate and defaults to
  skipping autocorrection. Keyboards decide whether to learn from input.
  The default cursor still uses inversion. Applications can set a fixed cursor
  colour via OSC 12. OSC 8 links retain their targets across wrapped rows,
  newlines and movement within panes. Source:
  [changelog](https://github.com/connectbot/termlib/blob/0.5.2/CHANGELOG.md),
  [release diff](https://github.com/connectbot/termlib/compare/0.4.0...0.5.2).
- **The visible text** comes from the selection controller: `selectAllVisible()`,
  then `copySelection()`. On an empty screen `copySelection()` leaves the
  selection open, so call `clearSelection()` (`TerminalWithExtraKeys.kt`). Source:
  [SelectionManager.kt](https://github.com/connectbot/termlib/blob/0.5.2/lib/src/main/java/org/connectbot/terminal/SelectionManager.kt).
- **Reconnect into the same emulator** must reset modes a dropped program left
  on. It first sends CAN to discard any pending control string without
  processing its contents, then sends `CSI ?1047l`, `CSI !p` and `CSI ?1000l`
  without clearing scrollback
  (`SessionViewModel.kt`). It also resets the cursor colour with OSC 112 and
  closes any open OSC 8 hyperlink span so new output does not inherit it.
  The alternate screen has no scrollback; primary
  scrollback is 10,000 lines. RIS and DECSTR clear libvterm's
  alternate-screen flag but leave the alternate buffer on screen.
  `TerminalModes` counts the screen as left only after RIS, so that a drag
  after `reset` sends nothing to the shell. Source:
  [state.c](https://github.com/connectbot/termlib/blob/0.5.2/lib/src/main/cpp/libvterm/src/state.c),
- **Pinch zoom is visual only** and resets on gesture end; PTY size uses unzoomed
  cells, and no zoom callback exists. Source:
  [Terminal.kt](https://github.com/connectbot/termlib/blob/0.5.2/lib/src/main/java/org/connectbot/terminal/Terminal.kt).
- **termlib ships translated selection labels** that override the app's strings
  on matching locales. The app redefines them in `values/` and, because
  `localeFilters += "pt-rBR"` keeps the `pt` fallback, in `values-pt/`. Source:
  [termlib res](https://github.com/connectbot/termlib/tree/0.5.2/lib/src/main/res),
- **Compose UI and Material 3 label the modal bottom sheet themselves**: the
  scrim's `close_sheet` ("Close sheet", "Fechar planilha" in pt and pt-BR) and
  the `m3c_bottom_sheet_*` pane title, drag handle and dismiss/expand/collapse
  actions, with no parameter to replace them. Both libraries ship `values-pt`
  and `values-pt-rBR`, which outrank the app's `values/` on those locales, so
  `bottom_sheet.xml` overrides the six names in `values/`, `values-pt/` and
  `values-pt-rBR/`. Check with `aapt2 dump resources` on the APK. Source:
  the `ui-android` 1.13.1 and `material3-android` 1.5.0 AARs' `res/`.
- **Font and colours are split across composable and emulator.** `Terminal` takes
  an `android.graphics.Typeface` (`Typeface.MONOSPACE` by default) and
  `backgroundColor`/`foregroundColor` that cover only the canvas underlay, the
  magnifier and the preview: cells draw the emulator's own per-cell colours. The
  default foreground/background belong to the emulator: pass them to
  `TerminalEmulatorFactory.create` (Compose `Color`) or change them later with
  `setDefaultColors`/`applyColorScheme` (ARGB ints), and pass the 16 ANSI colours
  once to `setAnsiPalette` (IntArray of 16 ARGB, palette order; throws if shorter).
  `Terminal` and the emulator must agree on the background or cells read against
  a mismatched underlay. Source:
  [Terminal.kt](https://github.com/connectbot/termlib/blob/0.5.2/lib/src/main/java/org/connectbot/terminal/Terminal.kt),
  [TerminalEmulator.kt](https://github.com/connectbot/termlib/blob/0.5.2/lib/src/main/java/org/connectbot/terminal/TerminalEmulator.kt),
  [CellData.kt](https://github.com/connectbot/termlib/blob/0.5.2/lib/src/main/java/org/connectbot/terminal/CellData.kt).
- **Bold is synthetic emboldening of the regular face, on every API level; no
  termlib API selects the family's real bold font.** termlib sets
  `Paint.setFakeBoldText` per bold cell and never calls
  `Typeface.create(typeface, Typeface.BOLD)`. On the platform side,
  `Paint.setFakeBoldText` is only `SkFont.setEmbolden`, a render-time stroke:
  `MinikinUtils::prepareMinikinPaint` builds `MinikinPaint.fontStyle` from the
  typeface's own style alone, so Minikin's family selection (weight 400 in a
  `CustomFallbackBuilder` family) is unaffected, and the `FontFakery` fake-bold
  of `FontFamily::computeFakery` only appears when the *typeface's style*
  already asks for weight 600+ — which never happens here. The API 35+
  `PositionedGlyphs.getFakeBold`/`getWeightOverride` report that style-match
  fakery or a variable font's `wght` override, neither of which a paint-level
  embolden produces. The consequence for the terminal: bold output is the
  regular weight with a stroke (the actual visual bold), while the bundled
  JetBrains Mono Bold sits statically in the family, never selected by the
  renderer (the ticket mandates bundling both weights; making them render is a
  termlib change, not an app one). The family construction itself —
  `Font.Builder` per weight into `FontFamily.Builder`, wrapped in
  `Typeface.CustomFallbackBuilder` — is what termlib's own rendering
  documentation recommends for asset-backed fonts, and it costs nothing: if a
  future termlib ever derives a bold typeface, the 700 face is already there.
  Source:
  [TerminalShaping.kt](https://github.com/connectbot/termlib/blob/0.5.2/lib/src/main/java/org/connectbot/terminal/TerminalShaping.kt),
  [TerminalTextPaint.kt](https://github.com/connectbot/termlib/blob/0.5.2/lib/src/main/java/org/connectbot/terminal/TerminalTextPaint.kt),
  [rendering.md](https://github.com/connectbot/termlib/blob/0.5.2/docs/rendering.md),
  [MinikinUtils.cpp (android-15.0.0_r1)](https://android.googlesource.com/platform/frameworks/base/+/refs/tags/android-15.0.0_r1/libs/hwui/hwui/MinikinUtils.cpp),
  [Paint.cpp (android-15.0.0_r1)](https://android.googlesource.com/platform/frameworks/base/+/refs/tags/android-15.0.0_r1/libs/hwui/jni/Paint.cpp),
  [FontFamily.cpp computeFakery (android-15.0.0_r1)](https://android.googlesource.com/platform/frameworks/minikin/+/refs/tags/android-15.0.0_r1/libs/minikin/FontFamily.cpp),
  [PositionedGlyphs.java (android-15.0.0_r1)](https://android.googlesource.com/platform/frameworks/base/+/refs/tags/android-15.0.0_r1/graphics/java/android/graphics/text/PositionedGlyphs.java).
- **`res/font` rejects everything but fonts**: aapt2 fails the build on a licence
  `.txt` there ("The file name must end with .xml, .ttf, .ttc or .otf"), so a font
  whose licence must ship next to it lives in `assets/` instead. The weights then
  load by hand: `Font.Builder(assets, path)` per file with `setWeight`, combined
  into one family with `FontFamily.Builder` and wrapped with
  `Typeface.CustomFallbackBuilder` (`setSystemFallback("monospace")`), all API 29;
  the family carries both weights for anything that styles bold by typeface,
  though termlib's renderer never does (see the bold bullet above). Source:
  aapt2 merge error in this repository's build,
  [FontFamily.Builder](https://developer.android.com/reference/android/graphics/fonts/FontFamily.Builder),
  [Typeface.CustomFallbackBuilder](https://developer.android.com/reference/android/graphics/Typeface.CustomFallbackBuilder).

## Apache MINA sshd 2.20.1 (the fake Tailscale SSH server)

- **Extend `:fake-tailscale-ssh`; never write a second server.** It offers
  `FakeTailscaleSshServer` (host-key change, rekey, check-mode banners with
  `HeldLogin.grant`/`deny`, canned exec output) and `FakeShell` (`send`,
  `sendError`, `exit`, `dropConnection`); read their KDoc before adding. Source:
  fake-tailscale-ssh.
- **Per-user `none` auth** needs a custom factory named `none` whose
  `UserAuthNone.doAuth` checks the username; the stock factory accepts everyone.
  Source:
  [UserAuthNoneFactory.java](https://github.com/apache/mina-sshd/blob/sshd-2.20.1/sshd-core/src/main/java/org/apache/sshd/server/auth/UserAuthNoneFactory.java).
- **Holding a login** (check mode): `doAuth` returns null and completion goes
  through a `ServerUserAuthService` subclass; `AsyncAuthException` works only for
  password and keyboard-interactive. Source:
  [ServerUserAuthService.java](https://github.com/apache/mina-sshd/blob/sshd-2.20.1/sshd-core/src/main/java/org/apache/sshd/server/session/ServerUserAuthService.java).
- **Abrupt transport loss** is `channel.session.ioSession.close(true)`, not the
  exit callback. Source:
  [AbstractSession.java](https://github.com/apache/mina-sshd/blob/sshd-2.20.1/sshd-core/src/main/java/org/apache/sshd/common/session/helpers/AbstractSession.java).

## Tailscale SSH and `tailscale status --json`

- **Check-mode banners come verbatim from the control plane**; the open-source
  daemon fixes no sentence or URL path. Extract any `https://login.tailscale.com`
  URL (`isApprovalUrl` in `:core`) instead of matching text. A delegated fetch
  times out after 30 minutes and the login grace is 35 (the app waits 36). Source:
  [tailssh.go](https://github.com/tailscale/tailscale/blob/main/ssh/tailssh/tailssh.go),
  [check mode docs](https://tailscale.com/docs/features/tailscale-ssh#configure-tailscale-ssh-with-check-mode).
- **Refusals are banners, then transport close**, with no auth-failure packet
  guaranteed: `tailscale: tailnet policy does not permit you to SSH as user %q\n`,
  `… to SSH to this node\n`, `tailscale: failed to look up local user %q \n`
  (space before the newline), and `tailscale: access denied` (no newline) for an
  empty Reject. Source:
  [tailssh.go](https://github.com/tailscale/tailscale/blob/main/ssh/tailssh/tailssh.go).
- **Status JSON field names are irregular**: `sshHostKeys` (lowercase initial,
  omitted when empty), `Tags`, `DNSName` (FQDN with a trailing dot), `Peer`
  keyed by node public key, `Self` separate. Funnel nodes have `OS: ""` and no
  `DNSName` (real capture, Tailscale 1.106.4). Source:
  [ipnstate.go](https://github.com/tailscale/tailscale/blob/main/ipn/ipnstate/ipnstate.go),
  tailscale-status.json.
- **Tailnet addresses** are 100.64.0.0/10 and fd7a:115c:a1e0::/48; Tailterm
  dials only those, resolved once, so a network outside the tailnet cannot
  impersonate a Seed. Source:
  [IP and DNS addresses](https://tailscale.com/kb/1033/ip-and-dns-addresses),

## Tailscale Android app

- **Turning the VPN on**: package `com.tailscale.ipn`, explicit
  `Intent("com.tailscale.ipn.CONNECT_VPN")` to `com.tailscale.ipn.AutomationActivity`,
  which wakes a stopped app and asks for VPN consent. Source:
  [AndroidManifest.xml](https://github.com/tailscale/tailscale-android/blob/main/android/src/main/AndroidManifest.xml),
  [AutomationActivity.kt](https://github.com/tailscale/tailscale-android/blob/main/android/src/main/java/com/tailscale/ipn/AutomationActivity.kt).
- **An explicit launch needs no `<queries>`**, and `ActivityNotFoundException`
  does not prove the app is missing (the activity may be disabled); the manifest
  keeps `<queries>` only to check installation. Source:
  [package visibility use cases](https://developer.android.com/training/package-visibility/use-cases#start-an-activity),

## Android platform (minSdk 31, targetSdk 37)

- **The listing collator is pinned ICU4J 79.1, not the platform's.** On a plain OpenJDK JRE
  `java.text.Collator` is a pre-CLDR `RuleBasedCollator` — the CLDR locale-service adapter ships
  only in the full JDK — and on Android the same call delegates to `android.icu`, whose ICU, CLDR
  and Unicode versions follow the device (Android 12: ICU 68.2, CLDR 38.1, Unicode 13; Android 15:
  ICU 75.1, CLDR 45), so neither orders names the same on the JVM and on every phone
  ([version table](https://developer.android.com/guide/topics/resources/internationalization)).
  `:core` therefore depends on `com.ibm.icu:icu4j:79.1` (CLDR 48, Unicode 17), whose classes and
  collation data travel inside the APK under `com.ibm.icu`, the namespace Android's documentation
  keeps apart from `android.icu`; `ListingOrder.kt` uses only `Collator.getInstance`,
  `setStrength(PRIMARY)`, `setNumericCollation(true)` and `freeze()` (a frozen collator is
  thread-safe), all stable API
  ([RuleBasedCollator](https://unicode-org.github.io/icu-docs/apidoc/released/icu4j/com/ibm/icu/text/RuleBasedCollator.html)).
  pt-BR primary collation *is* the CLDR root collation: CLDR's `pt.xml` holds no rules ("The root
  collation order is valid for this language"), and numeric ordering sorts runs of `gc=Nd` digits
  of any script by value
  ([CLDR 48 pt.xml](https://github.com/unicode-org/cldr/blob/release-48/common/collation/pt.xml),
  [ICU collation customization](https://unicode-org.github.io/icu/userguide/collation/customization/)).
  - **Sort keys, not `compare`.** ICU 79.1's `RuleBasedCollator.compare` skips the names'
    shared prefix and restarts its numeric reading in the middle of a digit run that holds a
    supplementary digit, so it is not transitive: `1𝟎` < `1e` < `9` < `1𝟎` (𝟎 is U+1D7CE, a
    decimal zero), and a sort over such names can depend on arrival order or break the
    comparator contract. `inListingOrder` therefore gives
    each entry its `getCollationKey` once and sorts by the keys, which read every name whole.
  - **Long digit runs.** ICU weighs at most 254 digits per value and skips leading zeros again at
    every segment, so longer runs do not compare by value
    ([collationiterator.cpp, ICU 79.1](https://github.com/unicode-org/icu/blob/release-79.1/icu4c/source/i18n/collationiterator.cpp),
    `appendNumericCEs`). A 255-byte name (Linux's `NAME_MAX`) holds a 255-digit run, so
    a listing with a longer run keys every name with its digit runs re-encoded into segments
    ICU orders by value; any other listing is keyed by ICU unchanged. Which code
    points form a run is ICU's own rule, `[:Nd:]` valued by `u_charDigitValue`
    ([collationdatabuilder.cpp](https://github.com/unicode-org/icu/blob/release-79.1/icu4c/source/i18n/collationdatabuilder.cpp),
    `setDigitTags`). A scratch check of the keys on JDK 21 found
    the re-encoded keys ordering 298,808 random name pairs with shorter runs exactly as plain
    keys, each of the 770 `Nd` code points (400 supplementary) keyed as ICU reads it, 20,000
    long-run pairs (up to 600 digits, half of their digits supplementary, varied padding) in exact
    value order, and one arrangement from 20 shuffles of each of 300 name sets, half of them
    mixed with long runs.
  - **Cost.** The unsigned release APK grows from 58.41 MB to 72.91 MB (+14.51 MB, measured on
    this tree without R8); the owner accepted it over maintaining a partial or bespoke collation.
  - **Licence.** The ICU4J jar carries no licence text; its POM declares Unicode-3.0, whose notice
    ships as `app/src/main/assets/licenses/icu4j_unicode_3_0.txt`, ICU 79.1's own `LICENSE`.
  - **Android.** The same pinned jar and data run on the phone as in the tests, independent of
    the device's ICU; the app's lint (minSdk 31) passes with it. No API 31 device or emulator ran
    the order here; that confirmation belongs to a test device acceptance ticket.
  Primary-equal names fall to exact text, so the order is total and stable.
- **The MINA SFTP test server masks permission failures in attributes.** Its
  `resolveMissingFileAttributes` logs and drops an `IOException` per attribute, so `lstat` on
  an unreadable file answers success with empty attributes where OpenSSH answers
  `SSH_FX_PERMISSION_DENIED`. A permission test cannot rely on `chmod` alone against the fake:
  `FakeTailscaleSshServer`'s `sftpStatDenied` throws `AccessDeniedException` in `doStat` and
  `doLStat`, which MINA maps to `SSH_FX_PERMISSION_DENIED` exactly as a real server does.
  `sftpFollowingStatDenied` refuses STAT alone, for a Machine that names a target but will not
  follow to it; `sftpLinkStatDenied` refuses LSTAT alone, the opposite split.
- **A link target's trailing slash means "must be a folder", and the JDK erases it.** POSIX: a
  pathname ending in slashes "shall not be resolved successfully unless the last pathname
  component before the trailing <slash> characters resolves (with symbolic links followed) to an
  existing directory", so a link to `file.txt/` is broken (ENOTDIR) when `file.txt` is a file.
  `SftpRemoteFiles.pushTarget` queues the slash as a final `.`, and the walk refuses any
  component, `.` included, after a non-folder. `Path.of("file.txt/")` and MINA's READLINK
  (`Files.readSymbolicLink`) both drop the slash, so the fake server can neither store nor answer
  one; tests inject the READLINK answer through `RemoteFilesConnector`'s `wrapSftp`. Source:
  [POSIX pathname resolution](https://pubs.opengroup.org/onlinepubs/9799919799/basedefs/V1_chap04.html#tag_04_16).
  Source: [MINA sshd-sftp](https://github.com/apache/mina-sshd/blob/sshd-2.20.1/sshd-sftp/src/main/java/org/apache/sshd/sftp/common/SftpHelper.java)
  (`resolveSubstatus`).
- **A VPN transport does not identify the provider**, and `getOwnerUid()` is not
  returned to other apps. Tailterm decides VpnOff from routes: no network
  carries a tailnet route. Observe every network
  (`registerNetworkCallback` with `clearCapabilities()`), not just the default
  one, which can be another VPN. Source:
  [NetworkCapabilities](https://developer.android.com/reference/android/net/NetworkCapabilities#getOwnerUid()),
  [RouteInfo.matches](https://developer.android.com/reference/android/net/RouteInfo#matches(java.net.InetAddress)),
- **A route's type is readable only from API 33** (`RouteInfo.getType()`,
  `RTN_UNICAST`), while `getRoutes()` returns every type to an app targeting
  API 33+. `TailnetRouteObserver.isUnicast` checks the type on 33+ and counts
  every route as unicast on 31–32, where a VpnService app can add only unicast
  routes (`VpnService.Builder.excludeRoute` is API 33). Source:
  [RouteInfo.getType](https://developer.android.com/reference/android/net/RouteInfo#getType()),
  [LinkProperties.getRoutes](https://developer.android.com/reference/android/net/LinkProperties#getRoutes()),
  [VpnService.Builder.excludeRoute](https://developer.android.com/reference/android/net/VpnService.Builder#excludeRoute(android.net.IpPrefix)),
  [Android 12L Vpn.java](https://android.googlesource.com/platform/frameworks/base/+/refs/heads/android12L-release/services/core/java/com/android/server/connectivity/Vpn.java).
- **No foreground-service start from the background** (API 31+):
  `startForegroundService` throws `ForegroundServiceStartNotAllowedException`.
  `SessionService` starts only while the app is visible and retries from
  `SessionRegistry.onForeground`. Source:
  [background start restrictions](https://developer.android.com/develop/background-work/services/fgs/restrictions-bg-start),
- **Service type `connectedDevice`** with `FOREGROUND_SERVICE_CONNECTED_DEVICE`;
  API 34+ requires a declared type. Source:
  [service types](https://developer.android.com/develop/background-work/services/fgs/service-types#connected-device),
  AndroidManifest.xml.
- **JDK members missing on Android crash with an `Error`.** `:core` compiles
  against JDK 21, so Kotlin can pick a member Android lacks at minSdk, such as
  `ByteArrayOutputStream.toString(Charset)` (API 33); the `NoSuchMethodError`
  escapes `catch (e: Exception)`. Source:
  [ByteArrayOutputStream](https://developer.android.com/reference/java/io/ByteArrayOutputStream#toString(java.nio.charset.Charset)),
- **A dynamic shortcut may launch an unexported activity**: the system starts it
  as the publishing app. The launcher shortcuts to recent Machines target the
  non-exported alias `.OpenMachineShortcut`, and `MachineShortcuts.machineName`
  reads a Machine only from an intent addressed to it, so no other app can make
  MainActivity open a Session. Dynamic shortcut intents keep their own flags
  (static ones always get `NEW_TASK | CLEAR_TASK`); `CLEAR_TOP | SINGLE_TOP`
  reaches the running MainActivity through `onNewIntent`. In a background app
  `setDynamicShortcuts` is rate-limited and returns false; coming to the
  foreground resets the limit (`adb shell cmd shortcut reset-throttling`).
  Source:
  [ShortcutInfo.Builder.setIntent](https://developer.android.com/reference/android/content/pm/ShortcutInfo.Builder#setIntent(android.content.Intent)),
  [Manage shortcuts](https://developer.android.com/develop/ui/views/launch/shortcuts/managing-shortcuts).

## Predictive back and screen transitions (activity-compose 1.12.0, navigationevent 1.1.0, Compose animation 1.13.1)

- **Opt-in differs by Android version.** On Android 16+ an app targeting API 36+
  gets predictive back by default; on 13–15 `android:enableOnBackInvokedCallback`
  defaults to off, so the manifest sets it to `true` on `<application>` (the
  attribute is API 33; 12 ignores it). Back progress (`OnBackAnimationCallback`)
  exists only on Android 14+; on 12 and 13 `PredictiveBackHandler` gets no
  progress events and runs on release, so `ScreenTransitions` plays its normal
  return transition there. Source:
  [Android 16 behavior changes](https://developer.android.com/about/versions/16/behavior-changes-16#predictive-back),
  [predictive back gesture](https://developer.android.com/guide/navigation/custom-back/predictive-back-gesture),
  [R.attr.enableOnBackInvokedCallback](https://developer.android.com/reference/android/R.attr#enableOnBackInvokedCallback),
  [Android 14 predictive back](https://developer.android.com/about/versions/14/features/predictive-back).
- **An enabled handler suppresses the preview.** Any enabled `BackHandler` or
  `PredictiveBackHandler` owns the gesture, and only the most recently *added*
  enabled one runs (Activity 1.12 adds each once, on first composition, to one
  LIFO list shared by parent and child dispatchers). So a screen enables its own
  handler only while Back stays on it (`SettingsScreen` while dirty or saving,
  `FilesScreen` while `FileBrowserState.backLeavesVisit` is false), and the
  root, the Machine list, enables none, which leaves Back to the system's
  back-to-home animation. The handler that owns a gesture is fixed when it
  starts, but a screen's state can change before release (a listing lands, a
  download starts), so screens declare those handlers with `ScreenBackHandler`
  and `ScreenTransitions` runs, at commit, the one a plain Back would pick then.
  The File browser's is also a commit fallback, since its `goBack()` decides from
  the browser's live state, which composition can trail by a frame; a gesture
  whose screen is no longer shown does nothing. Source:
  [PredictiveBackHandler](https://developer.android.com/reference/kotlin/androidx/activity/compose/PredictiveBackHandler.composable),
  [callback guidelines](https://developer.android.com/guide/navigation/custom-back/predictive-back-gesture#callback-guidelines),
  [NavigationEventProcessor.kt](https://github.com/androidx/androidx/blob/androidx-main/navigationevent/navigationevent/src/commonMain/kotlin/androidx/navigationevent/NavigationEventProcessor.kt),
  checked against the `navigationevent-android` 1.1.0 and `activity-compose`
  1.12.0 AARs' classes (`javap -c`).
- **A screen leaving or entering keeps its handlers composed.** `AnimatedContent`
  composes both screens during a transition, so `ScreenTransitions` gives each
  its own child dispatcher (`rememberNavigationEventDispatcherOwner`), enabled
  only while that screen is settled; a disabled dispatcher disables every
  handler in it. Source:
  [RememberNavigationEventDispatcherOwner.kt](https://github.com/androidx/androidx/blob/androidx-main/navigationevent/navigationevent-compose/src/commonMain/kotlin/androidx/navigationevent/compose/RememberNavigationEventDispatcherOwner.kt).
- **Seeking ignores the animation scale.** Compose scales animation durations by
  the system's animator duration scale (0 with "Remover animações", which ends
  them at once), but `SeekableTransitionState.seekTo` sets a fraction directly
  and would still draw the gesture's progress. `ScreenTransitions` checks
  `ValueAnimator.areAnimatorsEnabled()` at each gesture and navigation, then
  neither seeks nor animates (`snapTo`). The seek, commit and cancel sequence
  follows Navigation Compose's `NavHost`. Source:
  [Transition.kt](https://github.com/androidx/androidx/blob/androidx-main/compose/animation/animation-core/src/commonMain/kotlin/androidx/compose/animation/core/Transition.kt),
  [NavHost.kt](https://github.com/androidx/androidx/blob/androidx-main/navigation/navigation-compose/src/commonMain/kotlin/androidx/navigation/compose/NavHost.kt),
  [ValueAnimator.areAnimatorsEnabled](https://developer.android.com/reference/android/animation/ValueAnimator#areAnimatorsEnabled()).

## VNC over RFB and the private route

- **Subset and versions.** `:core`'s `tech.intrador.tailterm.vnc` implements the needed subset of
  RFC 6143 itself: RFB 3.3, 3.7 and 3.8, Raw (0) and CopyRect (1) only, true-colour 32 bpp
  little-endian requested (shifts R=16, G=8, B=0, maxima 255) and converted to `0xFFRRGGBB`
  ARGB_8888. No clipboard, colour-map, cursor, DesktopSize, ZRLE, Hextile, Tight or zlib encoding
  is used; a server rectangle with any other encoding closes with `UnsupportedEncoding`.
  `ServerCutText` is discarded (maximum 65,536 bytes) and nothing from it reaches the app. Source:
  [RFC 6143](https://www.rfc-editor.org/rfc/rfc6143.html) §6, §7.1–7.8 and Appendix A.
- **Apple Screen Sharing `003.889` is a hypothesis.** Apple documents only its password-controlled
  Screen Sharing option, not the RFB minor version or encodings. Community measurements report
  `RFB 003.889`, a security-type list containing VNC Authentication (2), and RFB behaviour when
  the client answers `003.008`; the core answers `003.008` and selects 2. Whether an authorized Mac
  accepts Raw+CopyRect remains open, with ZRLE/Hextile a follow-up if it does not. Source:
  [Apple Screen Sharing](https://support.apple.com/guide/mac-help/turn-screen-sharing-on-or-off-mh11848/mac).
  Other unknown `3.x` minors negotiate as 3.3; a major other than 3 closes `UnsupportedVersion`.
- **VNC Authentication (type 2) only, never None.** Security types 3.7/3.8/Apple are read as a
  bounded byte list; type 2 is chosen even when 1 is also offered, only None closes
  `UnauthenticatedRefused`, and other lists close `UnsupportedAuthentication` without choosing or
  logging the server's reason. RFB 3.3 reads `U32`: 2 proceeds, 1 closes `UnauthenticatedRefused`,
  anything else closes `UnsupportedAuthentication`. The password uses the first eight Latin-1
  characters, NUL-padded/truncated, with each byte's bits reversed as the DES key; the 16-byte
  challenge is encrypted in two blocks with the platform provider's `DES/ECB/NoPadding`.
  `providePassword` always clears its `CharArray`, and key, challenge and response buffers are
  cleared. A failed `SecurityResult` closes `AuthenticationFailed` without reading the 3.8 reason
  string and without sending ClientInit or input. Source: RFC 6143 §7.1–7.2.2; bit reversal in
  [LibVNCServer crypto_openssl.c](https://github.com/LibVNC/libvncserver/blob/master/src/common/crypto_openssl.c);
  [Android `Cipher`](https://developer.android.com/reference/javax/crypto/Cipher) documents
  `DES/ECB/NoPadding` from API 1. Known test vector: password `password`, challenge
  `000102030405060708090a0b0c0d0e0f` → response `b866924125c8eebb9debc1db61c538e2` (checked with
  OpenSSL `enc -des-ecb -provider legacy -nopad` and the JVM provider in `:core` tests; Android
  provider and a real server remain to confirm on the device).
- **Route proof has a documented limit.** `VncSessionConnector` checks `routeObservation` only as
  a fail-closed pre-check (`Absent` → `RouteUnavailable`, `Unknown` → `RouteUnverified`) before
  resolving once and filtering to `100.64.0.0/10` or `fd7a:115c:a1e0::/48`, deduplicated in order.
  It sends no RFB byte until the Android `VncDialer` returns a `VncLink`; the dialer owns the
  operational proof for the literal peer address (a non-default unicast route on a `TRANSPORT_VPN`
  network covering the peer, a tailnet link address on that network, and after `connect` a socket
  `localAddress` matching a link address of the same VPN in the tailnet). As the
  “A VPN transport does not identify the provider” bullet above records, Android exposes neither
  the VPN's owner identity to other apps nor whether the path is direct or DERP, and split
  tunnelling can leave an excluded app seeing the VPN route while its socket uses the underlying
  network. `Network.bindSocket` is not required as proof. Route loss calls `routeLost()` and ends
  the session `RouteLost`; the dialer closes its socket when verification fails. Sources:
  [RFC 6143](https://www.rfc-editor.org/rfc/rfc6143.html),
  [Tailscale connection types](https://tailscale.com/docs/reference/connection-types),
  [Tailscale IPs](https://tailscale.com/kb/1033/ip-and-dns-addresses) and
  [Tailscale Android split tunnelling](https://tailscale.com/docs/features/client/android-app-split-tunneling).
- **One network budget, deadline cleanup and cancellation.** `handshakeTimeout` is one total
  network budget for the attempt: resolution, every address dial and the RFB handshake share it,
  and it is not reset when a second address is tried; only failures before the first RFB byte
  that leave budget can retry. Waiting in `PasswordRequired` pauses the budget, which resumes for
  the post-password `SecurityResult`/`ServerInit` and setup writes; the deadline closes the link
  and unblocks its I/O even after RFB has started, closing the session with `Unreachable` when
  it expires before `Connected`. A `CancellationException` thrown by the resolver, dialer or a
  link stream closes the session exactly once (`Unreachable` before RFB, `Dropped` after RFB has
  started or after `Connected`), closes the link and ends the coroutine; when the cancellation
  came from `close()` or `routeLost()`, that first reason remains the only `Closed`. No `Error`
  is caught as a memory fallback.
- **Bounded parser and frames.** `ServerInit` limits each framebuffer side to 8,192 and the total
  to 8,388,608 pixels (~32 MiB ARGB), rejects non-true-colour or invalid colour formats and caps
  the discarded server name at 4,096 bytes. Each update may write at most
  `min(4 × framebuffer pixels, 33,554,432)` pixels, every Raw/CopyRect source is range-checked
  (including overflow), and the framebuffer is updated in place before a full immutable snapshot
  is published. A malformed/truncated update never publishes a partial frame. Only one frame is
  pending for a slow collector: a new complete update reuses and replaces the pending snapshot in
  place, so the core owns at most two frame arrays (internal framebuffer plus one pending
  snapshot, 64 MiB at the 8,388,608-pixel cap); a previously delivered `Frame` is owned by the
  collector and may add one more 32 MiB array. In a controlled JVM probe at 8192×1024
  (`VncMemoryProbeTest`), deltas over baseline were about +66.8 MiB with one delivered frame and
  the internal buffer, +99.8 MiB with one more pending frame, and +33.8 MiB after owner close
  while the collector still held its delivered frame (standalone probe baseline 6.3 MiB; the
  full `:core:test` run measured +66.1, +99.1 and +33.0 MiB). `finish` clears the internal framebuffer
  reference and releases link, input and credential references; an owner/route-loss close drops
  an undelivered pending frame, while a connection drop or protocol error still delivers an
  already complete pending frame before `Closed`. Already delivered `Frame` arrays never change.
  The resolution limits stay 8,192 per side and 8,388,608 pixels; device heap headroom, GC pauses
  and bitmap/frame hand-off on Android remain to be verified on a test device. Replay the probe
  with `./gradlew --max-workers=2 :core:test --tests 'tech.intrador.tailterm.vnc.VncMemoryProbeTest'`
  and read its `MEMORY_PROBE` line in the test XML. Input is accepted only in `Connected`,
  coordinates are bounds-checked, button masks keep 8 bits, and one writer serialises RFB client
  messages. The bounded 256-entry non-blocking input queue coalesces only consecutive pointer
  movements with the same button mask, never a press/release transition or key event: press and
  release (tap), quick clicks, scroll press/release cycles and drag press/moves/release stay in
  order while held-button moves keep the latest position. When the queue is full, a new
  disposable movement is dropped, while an essential button transition or key event evicts the
  oldest disposable movement if one is queued, preserving the order of remaining transitions and
  keys. If the full queue holds no disposable movement, the session closes with the existing
  actionable `Dropped` reason instead of silently dropping an essential transition/key and
  diverging from the server's held button/key state; cleanup runs outside the queue lock, closes
  the link/socket without waiting for the writer and leaves authentication and the Android
  contract unchanged.
- **Dependency and licence decision.** The implementation is repository-owned code in `:core`
  with no new runtime dependency, using only JDK/Android APIs (Animal Sniffer checks API 31):
  `java.net`, `java.io`, `javax.crypto` and kotlinx-coroutines. No GPL/MPL/LGPL library (Vernacular,
  TigerVNC, sshlib-rfb, LibVNCServer, noVNC) is bundled or linked; the repository declares no
  license, so third-party copyleft code is not incorporated. Source decision and comparison:
  RFC 6143 and Android `Cipher`.
- **Pending device verification.** Tests here run against loopback fixtures with fixed DES
  vectors and synthetic RFB scripts; no real Machine, phone or Mac was contacted. Android's
  `DES/ECB/NoPadding` provider, Tailscale's VPN route/local-address check and macOS Screen Sharing
  interoperability are still to be verified on a test device and an authorized Mac.

## Toolchain

- **compileSdk is 37.1** (`release(37) { minorApiLevel = 1 }`) because Compose
  BOM 2026.12.00 requires it; targetSdk stays 37. Source:
   platform decisions,
  app/build.gradle.kts.
- **mise sets JDK 21 and `ANDROID_HOME`** only inside `mise x --`; a bare
  `./gradlew` finds no SDK. Worktrees share Gradle daemons: never
  `./gradlew --stop`. mise installs no SDK packages. Source:
  mise.toml,
  [mise exec](https://mise.jdx.dev/cli/exec.html).
- **CI runs without mise**: `setup-java` provides JDK 21 and `sdkmanager`
  installs `platforms;android-37.1` and `build-tools;37.0.0` explicitly, so the
  build does not depend on the runner image's package list. A compileSdk or
  build-tools bump also changes that step. Source:
  ci.yml,
  [Ubuntu 24.04 runner image](https://github.com/actions/runner-images/blob/main/images/ubuntu/Ubuntu2404-Readme.md).
- **Animal Sniffer 2.0.1** checks `:core` against `gummy-bears-api-31` before
  `:core:jar`, so `assembleDebug` fails on a JDK API missing at API 31. It uses
  Gradle APIs removed in Gradle 10 (`ReportingExtension.file`) and 11
  (`Configuration.setVisible`); a Gradle major upgrade needs a newer plugin or a
  replacement check first. Source:
  core/build.gradle.kts,
  [gradle-animalsniffer-plugin](https://github.com/xvik/gradle-animalsniffer-plugin),
  [gummy-bears](https://github.com/open-toast/gummy-bears),
  [Gradle 9 upgrade guide](https://docs.gradle.org/9.9.3/userguide/upgrading_version_9.html#reporting_extension_file),
  [visible property](https://docs.gradle.org/9.9.3/userguide/upgrading_version_9.html#deprecate-visible-property).
- **Android lint covers `:app` only**; `:core` relies on Animal Sniffer above.
  `MissingTranslation` is off because `values/` is already pt-BR and
  `values-pt/` holds only termlib overrides, so every new string would fail it.
  Source:
  app/build.gradle.kts,
  [lint baseline](https://developer.android.com/studio/write/lint#snapshot),
  [Lint DSL](https://developer.android.com/reference/tools/gradle-api/9.5/com/android/build/api/dsl/Lint).

## Tela remota (VNC) over the tailnet route

- **A VPN transport is route evidence, not provider identity.** `TailnetRouteObserver` reads
  `NetworkCapabilities.TRANSPORT_VPN`, `LinkProperties.routes` (unicast only, API 33+ type check)
  and `LinkProperties.linkAddresses`; `NetworkCapabilities.getOwnerUid()` is not returned to other
  apps, and Tailscale Android's per-app split tunneling can leave a VPN route visible while an
  excluded app's sockets use the underlying network. `AndroidVncDialer` therefore requires a
  non-default unicast VPN route covering the exact resolved `VncPeer.address` plus a link address
  in the tailnet (`100.64.0.0/10` or `fd7a:115c:a1e0::/48`), connects a `Socket` to that literal
  `InetAddress` without a second DNS lookup, and after `connect` requires `socket.localAddress` to
  be one of that same VPN interface's tailnet link addresses. It does not use `Network.bindSocket`
  as the proof (blocked in some VPN setups without `allowBypass`). This proves a route and socket
  origin, never that the VPN is Tailscale, nor whether the path is direct or DERP/relay. Sources:
  [NetworkCapabilities](https://developer.android.com/reference/android/net/NetworkCapabilities#getOwnerUid()),
  [LinkProperties](https://developer.android.com/reference/android/net/LinkProperties),
  [VpnService.Builder.addDisallowedApplication](https://developer.android.com/reference/android/net/VpnService.Builder#addDisallowedApplication(java.lang.String)),
  [Tailscale split tunneling](https://tailscale.com/docs/features/client/android-app-split-tunneling),
  [Tailscale connection types](https://tailscale.com/docs/reference/connection-types).
- **The dialer fails closed before RFB.** Absent VPN/route refuses with
  `VncRouteRefusal.Unavailable`; unobservable networks/fields, a covering route without a tailnet
  link address, or a post-connect local address mismatch refuses with
  `VncRouteRefusal.Unverified`. TCP failures are left as `IOException` so the core classifies them
  as unreachable instead of a route refusal. The eligibility rules (non-default unicast VPN route
  covering the exact peer, tailnet link address on that same VPN network, and the socket local
  address in that link set) are one `RouteEligibility` rule set in `AndroidVncDialer.kt`; its port
  guard reuses `RemotePort.isValid`. The core only starts RFB after receiving the `VncLink`, so no
  client byte reaches the server before these checks. The dialer's watcher observes the shared
  route-change flow and calls the attempt's route-loss callback once when the chosen network loses
  the route, VPN transport, or matching tailnet local address; `routeLost()` closes the session,
  and `VncLink.close()` stops the watcher.
- **Effective cancellation during `Socket.connect`.** Android cancels a connect by cancelling the
  coroutine; a job-completion hook only runs after the blocked call returns, so it does not help.
  `connectSocket` in `core/.../remote/RemoteSocket.kt` runs the blocking `Socket.connect` on a
  daemon worker thread inside `suspendCancellableCoroutine` and closes the socket from
  `invokeOnCancellation`, so teardown closes the socket immediately and does not wait for connect
  to return (connect timeout 15 s; the late worker result is ignored once cancelled). JVM tests use
  a controlled blocking `Socket` to prove close happens before the connect is released.
- **One pure input/geometry seam in `:core`.** `tech.intrador.tailterm.remoteinput` owns
  `RemoteViewport` (fit, clamped zoom up to 8×, pan, resize preserving the centre and relative
  zoom), `RemoteGestureMapper` (tap click, one-finger drag, two-finger local pinch/pan, wheel
  buttons 4/5 at the mapped pixel), `RemoteKeyboard` (Latin-1 keysyms directly, otherwise
  `0x01000000 or codePoint`; special keys and Return/Tab/Backspace/Escape; `Delete` is XK_Delete
  `0xFFFF`, not XK_KP_Delete `0xFF9F`, per
  [keysymdef.h](https://gitlab.freedesktop.org/xorg/proto/xorgproto/-/raw/master/include/X11/keysymdef.h))
  and `RemotePort` (default 5900, validated 1..65535). `RemoteInsets.imeNeedsPadding` decides
  whether the window still overlays the keyboard or already shrank for it: on edge-to-edge
  Android 15+ `adjustResize` leaves the window full
  height and reports the keyboard through `WindowInsets.ime`, so `RemoteViewer` applies
  `imePadding()` once after `RemoteScreen` consumes the Scaffold padding; a window that already
  resized skips it to avoid the double padding. The fitted viewport then resizes to the space
  above the keyboard, keeping the whole image and the explicit keys reachable.
- **Native IME capture in `RemoteImeView.kt` + pure `RemoteImeRouter`.** A 1 dp native
  `EditText` (with a one-character anchor and an `InputConnectionWrapper`) intercepts every
  modifying IME call and never lets the base field mutate a hidden buffer. The wrapper dispatches
  the base API 9/24 methods plus the API 33 `TextAttribute` variants of `commitText`,
  `setComposingText` and `setComposingRegion` and the API 34 `replaceText`, through version-gated
  subclasses (`Build.VERSION.SDK_INT` checks keep minSdk 31 valid; lint/NewApi covers it).
  `RemoteImeRouter` in `:core` classifies committed text, composing text/regions, editor actions
  (the Samsung/Android OK key), key events (Enter/Backspace/Delete), surrounding deletes (UTF-16
  and code-point variants) and text replacement: composition is held until committed, finished or
  replaced; CRLF and CR become one Return; deleting composition removes whole code points and
  never splits surrogate pairs; remote delete repetitions are capped at 64 per callback;
  `setComposingRegion` finishes pending composition once and marks already-sent text without
  resending it, and a later replacement deletes the old range before the new text so nothing is
  duplicated; a second IME path for the same special key within 50 ms is deduplicated (same-path
  repeats preserved). Visible Enter/Backspace/Delete controls go through the same router semantics
  (`pressControlKey`) instead of bypassing composition. The special-keys row keeps explicit Enter
  and Backspace fixed at the right, outside the horizontal scroll, while the IME is visible. The
  initial VNC password dialog is a separate Compose field and is not this remote login field.
  (The AOSP API 36 emulator used earlier was removed after the previous acceptance run; the new
  API 33/34 forwarding and router cases are covered by compilation/lint and JVM tests, while the
  Samsung keyboard paths still need physical acceptance.)
- **Pointer coalescing preserves button transitions (integrated fix).** The viewer's tap
  emits RFB `Pointer(buttons=1, x, y)` then `Pointer(buttons=0, x, y)` at one pixel (drag and
  wheel likewise change the mask). The core fix now integrated makes `VncSessionEngine.offerInputLocked`
  coalesce only consecutive pointer movements with the same button mask; press/release
  transitions and key events stay ordered, and a saturated queue drops disposable moves, evicts
  one for an essential transition/key, or closes `Dropped` when none can be evicted. That closes
  the coalescing root cause reproduced on the Android-only branch against `FakeVncServer`
  (previously only `Pointer(buttons=0, ...)` reached the server); `VncInputCoalescingTest` covers
  the transitions, saturation and close paths. Android's Compose down/up, drag and coordinate
  mapping were verified in the API 36 emulator with a fake session logging press/release; the
  end-to-end tap/scroll still needs acceptance on a test device with the integrated APK.
- **Pure remote attempt state in `:core`.** `RemoteSessionController` owns the visit's states,
  port override validation, stale session/event filtering, close-before-reopen (waiting for the
  core's `Closed` before another attempt opens), input gating to `Active` only, password transfer
  with array zeroing, and the route-loss handshake under one lock: a loss before session assignment
  is retained and delivered on attach, a loss for an old token is ignored, and an attempt
  invalidated while opening closes the returned session instead of adopting it. JVM tests in
  `:core` drive it with fake `VncConnector`/`VncSession` sessions; the Android `RemoteViewModel`
  only collects `VncSession.events` in the visit's lifecycle and exposes the state flow.
- **Lifecycle and secrets on Android.** Each remote visit owns a `ViewModelStore` in
  `RemoteNavigationViewModel` (same pattern as `FilesVisit`), so rotation and theme changes keep
  the attempt; the Activity lifecycle observer closes the session on `ON_STOP` only when
  `isChangingConfigurations` is false (a real background stop). No foreground service or
  notification is added for VNC. The password dialog uses non-saveable `remember` state and the
  controller passes a temporary `CharArray` to the core, zeroing it in `finally`; no credential is
  stored, logged, or placed in saved state. Frames are immutable `IntArray` snapshots converted to
  a fresh `Bitmap` for drawing, so a later frame cannot mutate what is on screen.
