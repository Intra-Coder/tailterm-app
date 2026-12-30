# Shell: terminal output and input

What goes in and out of the terminal of one Session, on Linux, without network, disk, clipboard,
UIKit or SwiftUI. No P-ID is ported yet: the Mac and device column is still open for each one.

```text
Access ── offer(.stdout/.stderr) ──▶ OutputFilter ──▶ bounded queue ──▶ next() ──▶ emulator view
                                          └── .copy(text), the only approved copy
Access ◀── transmitNext(send) ◀── one queue, one writer ◀── write, resize, paste, reply + current Lease
```

## Map

Tests are in [ShellTests](../../ios/Packages/Shell/Tests/ShellTests). Those marked with * exist only in
the differential run. Design criteria are the numbered ones of the iOS design plan.

| ID | Rule here | Design | Test | Only a Mac or a device proves |
| --- | --- | --- | --- | --- |
| P-083 | OSC 52 with an empty or `cpsq01234567` selector, valid Base64 and UTF-8, up to 100,000 payload bytes, ended by BEL, ST or 9C, gives one `.copy`, empty text included. A raw 9D in plain text starts no command, and so no copy | — | `everyBoundary`, `validationAndCancellation`, `payloadLimitIncludesSelectorAndSeparator`, `oversizedCommandNumber`, `reviewedCasesStayClosed`, `aRawIntroducerInTextOpensNothing` | Mac: T15 in the app. Device: T17, a copy only in the visible, active Session, and the late copy kept for an explicit action |
| P-084 | A clipboard read is removed and never answered. OSC 5522 is removed whole. Text, UTF-8 or not, and the commands that SwiftTerm runs stay, in delivery order | — | `reviewedCasesStayClosed`, `legacyTextIsUntouched`, `aLegacyTitleTakesNothingWithIt`, `aRawIntroducerInTextOpensNothing`, `everyListedCommandPasses`, `noScalarOpensACommand`, `scalarsInTextAndTitlesAreUntouched`, `programsPassUntouched`, `anUnfinishedCommandIsHeldWithinTheLimitAndDropped`, `droppedCommands`, `everyBoundary`, `seededCombinations`, `seededControlSoup`, `splitUTF8AndOrdinaryOutput`, `ignoredControlsAndSplicedCommands`, `emulatorStatesThatOutliveTheText`, `cancelledCommandDoesNotJoinTheNext`, `controlAfterControlDoesNotJoinTheNext`, `interruptedCommandsMatchTheRecord`, `theListMatchesTheTablesOfSwiftTerm`*, `whatARawIntroducerDoesInEachState`*, `knownCommandsLeaveTheEmulatorAlike`*, `everyQueryIsAnsweredAsWithoutTheFilter`*, `everyWellFormedSequencePasses`*, `interruptedCommandsInTheEmulator`*, `randomPiecesInTheEmulator`*, `visibleTextSurvivesARemovedCommand`*, `directQueryAndPositiveControls`*, `directKittyAndGraphics`* | Mac: T16, a sentinel in the real `UIPasteboard` |
| P-076 | Links are not opened; Sixel is removed; inline and Kitty images are disabled by the emulator options | — | `sixelAndOtherDeviceControls`, `directKittyAndGraphics`*, `sixelIsStoppedOnlyByTheFilter`* | Mac: the app opens no link and shows no image |
| P-080 | Empty text and a second paste during a question are ignored | B6 | `controlsAndCancellation`, `aNewPasteReplacesTheOneApproved` | Mac and device: T19, every paste origin, first textual item, system permission, releasing Ctrl and Alt |
| P-081 | Up to five lines go directly; six ask, with the count. One answer, one use, same Session and attempt | B6 | `pasteTable`, `controlsAndCancellation`, `staleAuthority` | Mac: the question on screen, and leaving the screen discards it |
| P-082 | CRLF and LF become CR; NUL, EOT, ENQ, BS, ESC and DEL become spaces; bracketed paste is applied last | B6 | `pasteTable`, `controlsAndCancellation` | Mac: the bracketed mode comes from the real emulator at the moment of sending |
| P-073 | A key and a paste are separate types. A key cannot carry a line break. Esc, Tab, Enter, Backspace and Ctrl are explicit cases | B1 | `typedInputAndLatestGrid` | Mac and device: UIKit keys and IME. TerminalInput selects cursor and keypad modes before creating a typed key |
| P-073, P-074 | Typed navigation, F1–F12, keypad, Shift, Ctrl and Alt with classic controls and CSI u fallback | B1, B5 | `specialKeyBytes`, `classicControls` | Physical layouts and Option mapping |
| P-071 | One typed wheel notch in X10, UTF-8, SGR or RXVT | C1 | `boundedWheelReports` | Pointer coordinates on a real grid |
| P-055 | Output is held back near 1 MiB while input still goes out. The last grid wins | — | `saturationAndFinalStderr`, `gridChangesDuringBackpressure`, `theWriterIsToldOfEveryInput` | Access: the real PTY, 80×24, truecolor, keepalive |
| P-058, P-059 | Final output comes before one typed end, which repeats for a late reader. `close` is idempotent and `hostKeyMismatch` stays distinct | S1, S4 | `saturationAndFinalStderr`, `aConnectionThatCannotSendKeepsWhatItDelivered`, `typedEndAndWaitingReader`, `anAbandonedReaderDoesNotEndTheSession`, `theNextReaderLosesNothing`, `aWokenReaderLeavesTheOutputItNoLongerOwns`, `manyReadersGetEverythingOnce`, `aFullQueueResumesWithTheNextReader`, `movingTheSessionKeepsItsReader` | Mac: the reason in pt-BR on screen |
| R08 | A stale Lease is refused on entry and again immediately before sending. The next window gets its Lease only after the write that the transport already has is over | E1 | `staleAuthority`, `recheckAtSendAndOneWriter`, `aKeyThatWaitedForRoomIsCheckedAgain`, `theNextWindowWaitsForTheWriteOnItsWay` | Mac and device: T14 with two windows, suspension and a real drop |

Kotlin counterparts are the `clipboard…`, `…Cancel…`, `oversized…`, `…Paste…` and `…HeldBack…` tests of
[SshSessionConnectorTest](../../core/src/test/kotlin/tech/intrador/tailterm/session/SshSessionConnectorTest.kt).

## Terminal inquiries

`Session.nextTerminalDelivery()` carries a typed inquiry in output order with the Lease
at the start of the command. Changing the Lease cannot revive the inquiry, including
when its last byte arrives in a different window. `Session.next()` still supplies the
filtered output stream to consumers that only read bytes and copy events.

The allowlist is DA (`CSI c`, `CSI 0 c`, and the corresponding secondary forms with
`>`), DSR (`CSI 5 n` and `CSI ? 5 n`), CPR (`CSI 6 n` and `CSI ? 6 n`), and
private DECRQM (`CSI ? Ps $ p`). For DECRQM the app converts decimal digits to a
mode number in 1…9999 and formats it anew. The answer for a mode outside the libvterm
mode list is `CSI ? Ps ; 0 $ y`. Mode state and cursor coordinates come from the
emulator. A reply is at most 15 bytes. Each is a typed key admitted and transmitted
under the same Lease and input period as typing.

The filter still supplies supported display commands. Neither a color query, a clipboard
read, a title query, DECRQSS nor XTGETTCAP can produce a typed inquiry. SwiftTerm's
unsolicited reply bytes never reach the keyboard writer. Tests cover each query and
refusal, including malformed mode numbers and payloads that contain report text.

## Suspension with the same Lease

TerminalInput scopes input admission to an `InputPeriod` using
`InputPeriod.$current.withValue`. A suspension expires the period without revoking the
Session owner's Lease. Shell discards expired input at admission, while draining queued
writes and after waiting for PTY capacity. Only the owner's keys and pastes count as
waiting or leaving for loss notices. Replies expire with the input period. Wheel
reports also carry `InputPeriod.$program` and expire with either period, including
while waiting for room (`theWheelThatWaitedForRoomIsCheckedAgain`). A period cannot grant ownership. Resizes remain
coalesced independently. Session adapters must forward calls in the same task so the
task-local period reaches Shell. Refusing an old paste question still uses its original Lease.

The [TerminalInput tests](../../ios/Packages/TerminalInput/Tests/TerminalInputTests/CommitTests.swift)
cover suspension before admission, inside Session calls and during backpressure with
`discardSuspendedKey`, `suspendDuringAdmission` and `suspendBeforeTransmission`.

## Where Access connects

Everything below is internal to the module. The public interface is `Session` and its value types.

[SessionOwner](../../ios/Packages/Shell/Sources/Shell/SessionOwner.swift) does all of this over a `PTY`, which the
app implements with the channel of Access. The steps, for whoever changes it:

- One reader per attempt calls `offer` with chunks of up to 4096 bytes, in arrival order for both
  channels. On `false` it stops reading both, waits for `readable`, and retries the same chunk.
- It calls `end(reason)` once, after stdout and stderr are drained. A changed host key is `.hostKeyMismatch`.
- A pump waits for `writable` and calls `transmitNext`. `whenReady` waits for transport capacity,
  `bracketed` reads the emulator mode, and `send` commits synchronously. `whenReady` returning
  `false` ends the Session as `.dropped`. What was already offered is still read, but later output and a later
  reason are refused. So return `false` only when the connection is gone. When the Machine only closed its
  input, or ended, wait until the reader of Access has drained both channels and called `end(reason)`.
- A new attempt is a new `TerminalSession` with the same `SessionID`, so an old Lease or paste never fits it.
- `SessionOwner` keeps one attempt running for the app, whatever its windows do, and only it calls `move` and
  `detach`. It has one write in flight. A write that fails never becomes the reason of the end: the terminal is
  ending, and the reader still has the last output and the reason (`aKeyLeftBehindKeepsTheReason`).
- Access takes the bytes first and waits for room afterwards, so that one write cannot be refused any more, and
  half a paste would be worse than a whole one. `move` revokes the old Lease at once and grants the new one when
  that write is over. Until then no window writes, and after it nothing of the old one leaves.
- `InputError.stale` means that the window lost the Session. `.spent` means only that this question or paste was
  already used, and the window keeps it.
- The emulator needs the options and the delegate of [The clipboard barrier](#the-clipboard-barrier).

## Reading a Session

- The newest `next()` replaces one still waiting. The older one returns `nil`, and so does a cancelled one.
  `nil` stops only that reading. The Session goes on, and undelivered events stay queued in order.
- An event that `next()` returned is the caller's to apply, even if it is cancelled right after.
- `.ended(reason)` comes after all output and repeats on every later call. Stop reading after it.
- The reader and the emulator belong to the Session, outside the view. A view that comes or goes, `move`
  and `detach` neither stop the reading nor drop output.
- Whoever replaces a reader waits for the old one to finish before applying what the new one received. The old one
  may still be applying its last event.
- `.copy` is the only legitimate write to the clipboard. The emulator's delegate denies its own reads and writes,
  with no answer, banner or alert. Whoever takes over a Session does not apply a late copy by itself.

## Conditions for the integration

| Condition | Where it is met | Proof |
| --- | --- | --- |
| Whoever replaces the reader cancels it, waits until it ends, having applied the output that it had already taken, and only then reads. Otherwise `TerminalInput.read` finds the old one still there and returns `nil`, and the Session is left with no reader | `LiveSession.read` in the app | `aSecondReadingNeverOvertakes` in TerminalInput, `replacementsKeepTheOrderAndTheInput` here with the global order and no sorting, `testReplacingTheReaderKeepsTheOrder` on the Mac |
| The view denies the emulator any direct access to the clipboard | The app draws by itself. The emulator is the core `Terminal`, with a delegate that answers nothing | T15 `testOnlyTheApprovedCopyReachesTheClipboard` and T16 `testTheMachineNeverReadsTheClipboard`, on the Mac with the real `UIPasteboard`. `testTheEmulatorItselfHasNoWayToTheClipboard` feeds the emulator without the filter |
| R09, T17: every `.copy` carries an opaque origin that Shell fixes when the filter produces it: Session, Lease, growing number, period of use and the clipboard's change count. It is written at once only if the Lease is the current one, the Session has been visible and active without interruption since, and nobody copied anything else. As in Android, there is no limit of time and no key has to come first. A copy of the Machine is not somebody else's, so two in a row are both written. Any other waits for a tap: the latest only, in memory, until the Session closes | [CopyRequests](../../ios/Packages/Shell/Sources/Shell/CopyRequests.swift), `CopyWatch` | `CopyTests` through the real filter, `testACopyInSightIsWrittenAtOnce`, `testALateCopyWaitsForATap` and `testWhatTheOwnerCopiedMeanwhileStays` on the Mac |
| A drop ends the Session with its reason, even if the input that waited has expired or lost its window, and without another key | `TerminalSession.transmitNext`. In the app the reason comes from the reader of the PTY | `aDropWithExpiredInputEndsAtOnce`, `theReasonDoesNotWaitForAnotherKey` |
| Keys keep working after a new reader (E3), and `move` and `detach` during a reading neither end it nor drop output (E7) | `TerminalSession` | `replacementsKeepTheOrderAndTheInput`, `windowsComeAndGoDuringTheReading` |

## The clipboard barrier

The app runs SwiftTerm 1.99.6 (`2ac12e98beadedc67cd56e622285a38f369075b8`) as a `Terminal` without a view and
draws the screen itself. **The delegate of that `Terminal` is the main barrier.** Every path to the clipboard
ends in it, so it denies with the filter on or off. The filter below is the second layer.
`Probe` in [SwiftTermTests](../../ios/Packages/Shell/Tests/ShellTests/SwiftTermTests.swift) has the same options and
the same delegate as the app, with a spy in place of the clipboard. It differs only in `scrollback` and `silentLog`,
which play no part in the barrier. Lines are of `Sources/SwiftTerm`.

| Path | Where it ends | What denies it |
| --- | --- | --- |
| OSC 52 write | `Terminal.swift:4143` | delegate: `clipboardCopy` does nothing |
| OSC 52 read, asynchronous | `Terminal.swift:4131` | delegate: `clipboardReadRequest` returns `false` |
| OSC 52 read | `Terminal.swift:4133` | delegate: `clipboardRead` returns `nil`, and nothing is answered |
| OSC 5522 and mode 5522 | `KittyClipboardProtocol.swift:924-949` | option `kittyClipboardPolicy = []`; delegate: `kittyClipboardCapabilities` returns `[]` |
| OSC 1337 files, images and `iTermContent` | `Terminal.swift:4300-4382` | `registerOscHandler(code: 1337)` with an empty handler, which replaces the built-in one (`EscapeSequenceParser.swift:840`); option `inlineImages.maximumPixelDimension = 0` |
| Kitty images | `KittyGraphics.swift:354` | option `kittyGraphics.storageLimitBytesPerScreen = 0` |
| Sixel | `SixelDcsHandler.swift:214` | **only the filter** |

The other options are `enableSixelReported = false`, `enableOsc8Hyperlinks = false` and `maximumOscBytes = 100_016`.

- A raw 9D or 90 in plain text never gets this far. SwiftTerm tests for text before it looks at its table
  (`EscapeSequenceParser.swift:1405`), so there it prints both, wherever the reads are cut. In every other state it
  may open a command, and the delegate denies what that command asks. `whatARawIntroducerDoesInEachState` shows both.
- Write the four delegate methods out, even where SwiftTerm's default is the same.
- Sixel is a known limit. SwiftTerm has no option to turn it off and decodes it in any case, so without the
  filter the delegate would receive an image. It is an image, not access to the clipboard.
- Replacing the `Terminal` by SwiftTerm's `TerminalView` voids this proof. That view is its own delegate, has its own
  code for `UIPasteboard`, and does not expose `registerOscHandler`. The proof would have to be made again.

## Filter and SwiftTerm

The filter lets through only what it recognises. Text passes as it comes. A command is held until it is complete,
and leaves in one piece only if it is on the list. Then the emulator is always back in plain text, where it
prints every byte from 0x20 up and opens a command only at ESC (`EscapeSequenceParser.swift`, the ground test in
`parseBorrowed`). A mistake about how SwiftTerm reads a malformed command can change the text on screen, but it
cannot start a command. So safety does not depend on the filter following that parser.

What passes, from the dispatch tables of `EscapeSequenceParser.swift`:

| Kind | Passes | Source | Withheld |
| --- | --- | --- | --- |
| ESC, CSI | every well-formed one: modes, mouse, Kitty keyboard, reports | `:662`, `:768` | none |
| OSC | 0, 1, 2, 4, 6, 7, 8, 9, 10, 11, 12, 22, 104, 110, 111, 112, 133, 777, 7501 | `:833` | 52, 5522 and 1337; 7577, which SwiftTerm only announces to observers; any number it does not know |
| DCS | `$q` (DECRQSS) and `+q` (XTGETTCAP) | `:889` | Sixel, and any other, which SwiftTerm ignores |
| APC, PM, SOS | none | `:877` | Kitty images, which the options also disable; the rest does nothing there |

**Upgrading SwiftTerm requires the differential run and a review of this table.** `theListMatchesTheTablesOfSwiftTerm`
reads those tables in the linked source. It fails when an OSC, a DCS or an APC is new or gone, and when an OSC is
written as a range or a name. ESC and CSI have no list here: a new one passes, and only the review sees it.

How it reads what is malformed, so that the text stays as SwiftTerm shows it:

- **Text that is not UTF-8.** Passes as it came. In CP850 `Ø52 mm` begins with 9D and `Équipe` with 90, the C1
  forms of OSC and DCS, and in text both are only characters. SwiftTerm shows them as C1 values and not as Ø and É.
  Inside a CSI, a DCS, an SOS or a PM they do open a command there, and the filter follows. In Latin-1 `é` announces a
  scalar of three bytes. If ESC comes right after it, SwiftTerm forgets it, and so does the filter.
- **Scalars.** In text, OSC and APC a scalar is never a control, whatever C1 values it has inside. In a
  malformed CSI, a DCS, SOS or PM, SwiftTerm does take those bytes as controls: in `ESC [1< ➝52;…`, `➝` is
  `E2 9E 9D`, 9E opens an SOS and 9D an OSC in it. The filter follows, and such a command never approves a copy.
- **SOS and APC.** Any C1 ends an SOS or PM. In an APC or OSC a C1 is a control only at the start or right after a
  C0, and payload anywhere else. 9C ends an OSC but not an APC.
- **A raw C1 inside a title.** SwiftTerm also takes it for a control when a read begins right at it, so `obra Équipe`
  in CP850 may swallow the text after the title, or not, according to the cut. The filter always takes it as payload:
  only the title is lost, whatever the cut. An OSC 52 that begins with a raw 9D there gives no `.copy`.
- **A C0 inside a scalar.** An OSC skips the C0, so in `C3 00 9C` the 9C is still the rest of the scalar and
  does not end the title. The filter counts the bytes that the scalar owes in the same way. Any other C1
  after a C0 is a control, and one that a scalar was still owed never approves a copy.
- **Program status.** OSC 7501 and 7577 keep a C0 as payload, so only 9C, BEL or ESC is special after it.
- **ESC left over after a reset.** After `ESC c`, SwiftTerm does not save its state at the end of a read, and an
  OSC 7501 or 7577 that ESC cut would leave it in ESC. A cut command never leaves the filter, so this cannot happen.
- CAN closes only OSC and APC. SUB and EM close everything.

What differs from the emulator without the filter:

- A title is dropped when ESC without `\` cuts it, or when it is not valid UTF-8. The text and the
  command after it stay. An unfinished command is dropped when another one interrupts it, or at the end of the Session.
- A held command has a limit of 100,016 bytes, the one of the emulator. A longer one is dropped.
- The filter adds no bytes to text. A command leaves in 7 bits: it begins with ESC even if a C1 opened it inside
  another command, and 9C at its end becomes `ESC \`. A control inside a command leaves before it or is left out.
- A copy that a program sends through tmux, inside `ESC P tmux;`, gives a `.copy` when BEL ends it. When ST ends it
  and no tmux is there to unwrap it, the `ESC` of the ST is doubled and cuts the command, and there is no copy.
- The start of a scalar waits for the rest, as in the emulator. If a control comes first, the control leaves first.

## Run

```sh
swift test --package-path ios/Packages/Shell                    # offline, as in CI
SHELL_SWIFTTERM=1 swift test --package-path ios/Packages/Shell  # downloads the pinned SwiftTerm
python3 contracts/Shell/mutations.py [shard total]              # removes each protection in a copy
```

CI runs offline and without SwiftTerm, so the differential run is manual for now. Offline, `isClean` checks the
one property that matters, that the output is text and whole listed commands, over the same inputs, and
`interruptedCommandsMatchTheRecord` holds a digest of the output for 17,550 interrupted commands. On a Mac, T15 and
T16 remain: the same bytes through the app, with a spy on `UIPasteboard`. The Linux run covers the rest of the real
path, `Terminal` without a view and its delegate.

## Legacy text on Android

Android shows the same text and also loses none of it, but not with the same characters. `Osc52Filter` passes plain
text unchanged, and the libvterm of termlib 0.5.2 runs in UTF-8 mode, where C1 controls exist
only as ESC and a letter (`parser.c`, `c1_allowed`). It shows each byte that is not UTF-8 as `�`: `�52 mm`, `�quipe`.
SwiftTerm keeps the byte as the character U+009D or U+0090. Neither shows Ø or É. Inside a title or
another command the two differ more: libvterm keeps a raw 9D as content, and
SwiftTerm may open a command.

Titles on the Session PTY end with BEL or `ESC \` (ST). A raw 9C inside a title
is treated as legacy text because CP850 uses it for £. A TAB inside a title does
not make the following 90 start DCS. The title is discarded if its bytes are
invalid UTF-8. An explicit terminator keeps the text after it intact. OSC 52 and
other OSC commands keep their own termination rules. A raw 9C after an incomplete
OSC 52 Base64 value cannot approve a copy or let its remaining bytes finish it
(`aSplitClipboardPayloadCannotCopyAtRawST`). A complete valid OSC 52 can still
end at raw 9C.

The emulator reads UTF-8. It does not draw the CP850 characters Ç, é, â, à, ç, ê,
É, ô, ø, £, Ø, × and ƒ from the single bytes 80, 82, 83, 85, 87, 88, 90, 93,
9B, 9C, 9D, 9E and 9F respectively. Those bytes stand for C1 values in plain
text. Other legacy bytes, including CP850 á, í, ó, ú, º, ã, Ã and õ, likewise
do not select their legacy glyphs. In UTF-8 those letters use their ordinary
glyphs. C0 controls (including TAB and ESC), C1 controls and the payload of
title commands have no printable cells.

## Mutations

[mutations.py](mutations.py) lists each protection and the test that fails without it.
