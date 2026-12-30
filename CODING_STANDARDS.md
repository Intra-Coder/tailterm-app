# Coding standards

Review-time rules that need judgement. Apply every rule to the diff under
review and report each violation with its file and line. Vocabulary comes from
`GLOSSARY.md`; library and platform facts from `docs/agents/libraries.md`.

## Enforced by checks

These checks hold their own rules; a review only confirms they ran.

- `:core` API level: Animal Sniffer in `core/build.gradle.kts`.
- `:app` lint: the `lint` block in `app/build.gradle.kts`, step "Run Android
  lint against the baseline" in `.github/workflows/ci.yml`.
- Test location: step "Tests live in :core, not in the app", job `guardrails`,
  `.github/workflows/ci.yml`.
- Commit authorship: step "Commits carry the owner as sole author", job
  `guardrails`, `.github/workflows/ci.yml`.

## Tests

- Tests exercise behaviour through the seams in `:core`: the Machine directory,
  the Session connector, Remote files and the File browser. Tests of the Session
  connector, Remote files and the File browser run against `:fake-tailscale-ssh`.
  A test that calls an internal class, or asserts how
  something is done instead of what the owner or the Machine observes, is a
  finding.
- One exception: `termlib/src/test` tests the patches in `termlib/patches/`
  against termlib's internal classes, because no seam in `:core` reaches them
  (`docs/adr/0004-patch-termlib-sources.md`). Only patched behaviour is tested
  there.
- Every behaviour a ticket item names has a test that fails without the change.
  Device-only behaviour (rendering, gestures, VPN callbacks, the foreground
  service, persistence across restarts) is a plain implementation plus an
  on-device acceptance item. Remote screen pure state, port and input logic run
  in `:core` against fake VNC sessions/connectors; the Android route/dialer,
  Compose/IME and background lifecycle stay on-device acceptance.
- A security or protocol rule gets a test per edge case, not just the happy
  path: a second Approval URL, a banner after Approval, a key change on rekey, a
  drop with no banner.

## Names and types

- Domain names in code are the glossary's: Machine, Seed, Session, Approval,
  Login user, and close reasons in Session terms (`Dropped`, not
  `ConnectionLost`).
- Names say what code does: a function that checks a key against pins is
  `matches`, not `pins`.
- Parameters that travel together form one small type (`SshTarget`); a value
  with an encoding owns it (`PinnedKey` encodes and decodes OpenSSH lines).
- One rule lives in one place. A second copy of a rule, such as a re-check of
  the Approval URL before the browser intent, calls the first (`isApprovalUrl`)
  instead of restating it.

## Security

- Nothing stored holds a password, private key or token; stores hold public
  data only, and `allowBackup` stays `false`. The one exception, decided by the
  owner, is the editor's unsaved drafts (ADR 0003): file content, kept only in
  the app's no-backup folder until it is saved or discarded, and never logged.
- Every host key presented is verified, re-exchanges included; a key matching no
  pin ends the Session as HostKeyMismatch with the warning, never a silent
  accept or a generic drop.
- A Machine name is resolved once and only tailnet addresses are dialled.
  Fallback stops at TCP: no retry on another address after a host-key mismatch,
  a refused login or an Approval outcome.
- Bytes from a Machine reach the terminal emulator only through the Session
  connector's output filter. A parser that guards the emulator models
  libvterm's actual parser (its source), over the byte order the emulator
  receives.
- Untrusted input with a fixed form (an Approval URL, a status JSON field) is
  validated by its structure, not by matching prose that the server does not fix.
- A Remote screen is not a Session: it dials only a resolved tailnet literal after
  the Android dialer confirms a non-default unicast VPN route covering that exact
  peer and a tailnet link address on that same VPN network, then requires the
  socket's local address to be one of those link addresses; absent or unconfirmed
  routes refuse before any RFB byte, route loss ends the screen, and route
  evidence never claims to identify the VPN provider.
- VNC credentials are transient: the password is asked only in `PasswordRequired`,
  masked, never stored or logged, and cleared on submit, cancel, retry, rotation
  and leave. A Remote screen has no clipboard sync and no foreground service.

## Android app

- Every user-visible string is Brazilian Portuguese and comes from a string
  resource, Compose code included.
- Each persisted concern has its own store: an interface in `:core` with an
  in-memory fake, and one Android implementation in `app/.../storage/` with its
  own DataStore file. Every per-Machine store is keyed by `Machine.name`.
- Platform restrictions are handled where they apply, by waiting or degrading,
  never by crashing: a foreground service starts only while the app is visible,
  and a launch of another app handles its absence or disablement.
- Each Session end shows its reason; only a normal end (the owner's Desconectar,
  disconnect-all, or a remote exit with status 0) closes the tab by itself.

## Decided, not findings

- The default Login users `alex` and `macuser` are the glossary's definition.
- `values-pt/terminal_selection.xml` repeats strings on purpose (termlib's
  selection labels, in `docs/agents/libraries.md`).
