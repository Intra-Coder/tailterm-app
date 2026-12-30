# TerminalInput

Linux part of the terminal for one Session. No P-ID is marked as ported.
The UI supplies values. This package never opens a connection, reads a pasteboard or persists text.

```text
Session.next() → filtered output → modes + SwiftTerm → absolute rows → reading / selection
gesture → history locally or typed wheel / arrow ┐
keyboard → marked text → committed key          ├→ Session + original Lease → one Shell writer
paste / dictation / multiline → Shell decision ┘
```

## Run

```sh
timeout 120 swift test -j 2 --package-path ios/Packages/TerminalInput
timeout 120 swift test -j 2 --package-path ios/Packages/Shell --filter 'specialKeyBytes|classicControls|boundedWheelReports|pasteTable|controlsAndCancellation|typedInputAndLatestGrid|staleAuthority|recheckAtSendAndOneWriter|gridChangesDuringBackpressure'
TERMINAL_SWIFTTERM=1 timeout 120 swift test -j 2 --package-path ios/Packages/TerminalInput
python3 contracts/TerminalInput/mutations.py
```

CI runs only the offline Swift tests. The first two commands use local packages only in a
clean checkout. The third command runs the full TerminalInput suite locally. It resolves
[SwiftTerm 1.99.6](https://github.com/migueldeicaza/SwiftTerm/tree/2ac12e98beadedc67cd56e622285a38f369075b8)
and enables the production initializer and the tests marked **real** below. Use a separate checkout
or remove the generated, ignored Package.resolved before returning to a cold offline build.
The mutation script copies sources to a temporary directory, runs the unchanged suite, restores
each defect separately, requires its named test to fail, then restores sources and runs the suite again.
It also accepts individual test names. Set `TERMINAL_MUTATION_BUILD` to an isolated SwiftPM scratch path
with the pinned dependencies already built if a cold build exceeds 120 seconds. The [Shell map](../Shell/README.md) covers T14, T15 and T18
at the writer and filter, including its separate `SHELL_SWIFTTERM=1` differential run.

## View integration

- The Session owner creates one `TerminalInput(session:columns:rows:)` per attempt on the main
  actor and runs `await input.read(onCopy: …)` outside the view. Keep the `font` with the tab.
  Keep the reader across view changes, moves and detachments. Never call `next()` from a
  second consumer. Shell replaces a waiting reader. A `nil` result stops only that reading.
  Apply events already returned, even after cancellation.
  To replace the reader, cancel the old task and await its completion before calling
  `read(onCopy:)` again. Until the old task exits, the new call can return `nil` immediately,
  leaving the Session without a reader.
  Shell repeats `.ended(reason)` after the final output. The loop stops there and returns
  the reason exactly once for the attempt. See `sessionReaderStopsAtFirstEnd`.
- Follow the [Shell filter and reading rules](../Shell/README.md#reading-a-session) on stdout
  and stderr. Route only Shell's approved `.copy` to the scene through `onCopy`.
  The `onCopy(String)` callback carries only text, so it cannot distinguish a delayed copy.
  Before connecting the clipboard, decide which component identifies delayed copies.
  Until then, never apply a remote copy automatically. Deny emulator clipboard reads and
  writes silently, without a reply, banner or alert. The read-only delegate sends nothing.
  Supply the current Lease through `setLease` and clear it before detaching or suspending.
  Shell checks again at the actual write. A new Lease never revives a queued event.
- Read `visibleLine` by visible row. `firstVisibleRow` and `selection.range` use absolute
  rows. While selecting, output also checks the retained boundary and selected live cells. Copy reads the requested
  rows, including the next row's continuation bit, on demand. A wide cell's second column maps
  back to its first. Patch 0001's known loss of a real space in the last column immediately
  before a wide glyph is intentional. A resize calls `resize` separately from Session.resize
  with the Lease. The view supplies space above the last row to `button` in points, announces the
  change to `.newOutput` and calls `toEnd()` on tap or ⌘↓. Bind ⌘+/−/0 to the font, resetting
  with `TerminalFont()`. Pinch factors are incremental.
- Submit events synchronously with `send`. Use one source per physical act. Forward key-downs for
  special keys and shortcuts and consume them before text insertion. Pass the layout's printable
  text with Shift already applied. Map Option to Alt by default. When disabled, let the layout
  resolve Option into text. Use `.dead` only for raw dead keys, or let UITextInput provide
  composed text. Replace provisional text with `.marked`, commit with `.text` or `.unmark`,
  discard with `.cancel`. The final dictation result replaces marked text. Never send both
  a final insertion and a second independent dictation event. Use ⌘. for Esc and keep all
  other app shortcuts out of key dispatch. Ctrl-Space may require the extra row.
- The separate KeySettings row calls `toggle` for Ctrl and Alt, reads `latched`, sends the
  key or invokes paste. It need not import emulator internals. On menu, system key, selection,
  ⌘V, view paste or iPad drop, pass only the first item's plain text, or nil on denial/non-text.
  Never turn a URL into text. Disable direct paste from the emulator. Only request text with
  permission to write and no question open. After submitting paste or dictation, wait for
  `drain()` and check `pending` before accepting another. During the gap before the first
  question appears, a second paste or dictation can clear selection and then be discarded
  by the writer. The view must serialize these actions, including keyboard and drop events.
  Present its lineCount and send `.answer` with that exact request. Dismissal sends `.answer(request, false)`. Losing focus
  or leaving the view sends `.lostFocus`, invalidating pending input from that focus. Shell sanitizes, counts and frames only once.
  Pass `{ input.bracketedPaste }` to the Shell writer so the mode is read at transmission.
- Use `drag(.begin)` followed by the total translation past slop and then deltas in grid pixels.
  Long press, pinch and selection cancel remote travel until the next begin. Pass wheel, trackpad and
  direct pan as signed row deltas to `scroll`, positive towards older output. Keep inertia disabled
  until local routing is observable. Long press, double tap, pointer drag and Shift-drag call `select`
  with visible, inclusive cells. Use `selectedText` for copy/share and `clearSelection` on dismissal.
  Only `.copied` changes the pasteboard. Supply the same menu on secondary click and long press.
  The view owns focus, recognizers, menu labels, accessibility announcements, drawing and pasteboard.
- Compared with Android, the design adds Option configuration, ⌘ shortcuts, pointer and Shift-drag
  selection, system paste controls and drop. R10 sends dictation and multiline insertion through
  the same confirmation as other paste paths. RIS clears even partial wheel travel and the format.
  Android's TerminalModes.reset retains the encoding and pending rows. DECSTR keeps the screen.
  No mouse click is sent to the Machine.

## Events and view state after the review

This PR has no screen. These sequences describe the values available to the view today.
Both packages target iOS 26.0 and macOS 15, like Machines.

| Design | Event sequence | Observable result and test |
| --- | --- | --- |
| T1 | UIKit forwards only `.text` for virtual Return. Send `.text("ls")`, then an isolated LF, CR or CRLF | `ls` then Enter, without paste framing. Marked text commits first, selection closes and Enter honors modifiers and newline mode. Only physical `.key(.enter)` finishes selection. A combined `ls\n` or dictated LF follows R10. `virtualReturn` |
| T2 | Prepare six lines, then `setLease(nil)` and restore the same Lease | `pending` becomes nil, Ctrl/Alt and preedit clear. Refuse even a queued approval with the original Lease. A stale refusal cannot revoke a later one. New paste and dictation each arrive once. `resumePaste` |
| T3 | Suspend during a key sequence, paste preparation, answer, paste admission or PTY backpressure | Each change of Lease value expires the old input period. The writer also checks the period after waiting for capacity. `discardSuspendedKey`, `suspendDuringAdmission`, `suspendBeforeTransmission` |
| T4 | Scroll 200 rows above the end, resize 40 → 20 → 40 columns, or start on a continuation and pinch in steps | First visible row still contains the original cell, including after output and with full history. The oldest surviving row replaces an evicted anchor. **Real** `realReadingReflow`, `realContinuationAnchor`, `realFullHistoryReflow` |
| T5 | Resize with and without intervening output | `button(space: 48)` stays `.visible` on resize alone, keeps `.newOutput` after output, hides at the end. **Real** `realReadingReflow`, `realContinuationAnchor` |
| T6 | `.marked("")` or erase the last provisional character | Subsequent Backspace and Esc go to the Machine. `emptyComposition` |
| T7 | Commit decomposed text, Ctrl with a flag, a single Tab or embedded controls | NFC for typed text. Ctrl uses CSI u for ã and releases without losing a multi-scalar flag. Isolated Tab is a key. Mixed controls use Shell paste sanitation and framing. Paste keeps its original normalization. `committedScalars` |
| T8 | Paste or dictate with a selection, then press Enter | A nonempty accepted event clears selection before the question. Nil, denial, empty text, no Lease or an open question preserve it. `pasteEndsSelection` |
| T9 | Select cells 1–2 and press Enter, then Right | `finished` remains true, cells 2–3 are selected and copied. Word ranges move by cells, lines only vertically. All and visible stay still. At a boundary the entire range stops, unlike termlib which clamps its ends independently. `moveFinishedSelection` |
| T10 | Lose focus after Shell opens a question but before `preparePaste` returns | The delayed question is refused, `pending` stays nil and the next paste succeeds. `rejectLateQuestion` |

SwiftTerm owns the active buffer, including `?47h`, `?1047h` and `?1049h`. Mouse reports
still take priority over alternate-screen arrows (**real** `realAlternate47`).
With `back > 0`, bookmark the reading position on height changes as well as width changes.
At full history, changing the height alone can renumber retained rows. Before resize the adapter records
the logical line's first BufferLine and the cell offset, excluding a wide-character gap.
Afterward it searches by identity from the live end so eviction at the top cannot shift the match.
It carries the offset within the new first row until scrolling or returning to the end.
`realHeightOnlyResize` checks 40 → 20 → 40 → 20 → 40 rows at 40 columns. The first line
remains L160 with 400 lines and L9860 with 10,100 lines, without a new-output indication.
Selection endpoints use the same mapping for width and height changes. SwiftTerm may truncate
the cursor's logical line or the alternate screen without reflow. Compare copied text before
and after resize, clearing the selection if it would copy different text
(`realSelectionAfterTruncation`). `realWideGapReflow` checks that the unused cell before
a wide glyph does not shift the selected text. Partial eviction on output clips
the missing prefix. If the selection disappears, it cannot attach to later output at the same
coordinates. **Real** `realSelectionReflow`, `realSelectionEviction`, `realClearSelection`.

## Open integration work

- **P3-B, selection on resize.** Reducing the height can clear **Tudo** (`.all`) or **Parte visível**
  (`.visible`) when SwiftTerm removes blank rows below the cursor, including the last
  selected row. A resize that trims selected text from the top of history can also
  clear the selection. Select the remaining text again before copying.
- **P3-C, clearing history.** If a single output event clears history (`ESC[3J`) and
  adds enough lines to mask the drop in the live row number, the viewport can stay
  above the end. Use the **Ir para o fim** button (`toEnd()`) to return to live output.
- **P-175, Responses (D1).** Unlike Android, the delegate drops emulator replies to DA, DSR,
  CPR and DECRQM, including `ESC[c`, `ESC[5n`, `ESC[6n` and `ESC[?2004$p`.
  Responses needs typed Shell operations under the original Lease with no public raw input.
  Keep clipboard reads denied. No real program was used to assess the impact.
- **P-060, Tabs (P2-8).** A new TerminalInput currently loses history. Android retains it.
  Reconnection needs a tab-owned emulator and reading state that can accept a new attempt
  while rejecting late events, questions and input from the old attempt.
- **Write loss and focus.** A write failure clears the internal Lease without notifying the view.
  Provide a write-loss event and state observations for `pending`, `latched` and `back` before
  wiring enabled controls. Dictation during a question is ignored without a notice. Opening
  the question itself must not send `.lostFocus`. Verify UIKit focus changes on device.
- **Rendering and accessibility.** Expose cursor position, cell attributes and offscreen rows
  for drawing and VoiceOver. Decide how the initial 12-point font follows Dynamic Type.
  Benchmark copying 10,000 × 120 cells in release on device. The review measured 2.6 seconds
  on the main actor in a Linux debug build.
- **Gestures.** Add selection autoscroll past visible edges and keep keyboard selection focus
  visible. Expose local versus remote routing before enabling inertia, so deceleration cannot
  send arrows or wheel events. The first horizontal move still cancels local dragging too.
- **Mutation coverage.** The offline script checks a named test issue, not each assertion's
  exact reason. Its font mutation covers a fractional step. Other bounds are direct assertions.
  The review script requires an expectation failure for each named regression.

## Coverage by requirement

Tests live in [TerminalInputTests](../../ios/Packages/TerminalInput/Tests/TerminalInputTests)
and [ShellTests](../../ios/Packages/Shell/Tests/ShellTests). Mac means the integrated Apple view.
Device means iPhone and iPad, including the hardware keyboard and trackpad.

| ID | Design | Linux evidence | Still needs Mac or device |
| --- | --- | --- | --- |
| P-067 | B2, F3 | `fontPerTab` | Mac pinch, menu and shortcuts. Device size announcement |
| P-068 | C1 | `anchoredReading`, **real** `realHistory`, `realHeightOnlyResize`, `realReadingReflow`, `realContinuationAnchor`, `realFullHistoryReflow` | Mac rendered history and alternate screen under load |
| P-069 | C1 | `readingAndAnnouncement`, `dragAndGestureExclusion`, `readOnlyAfterRevocation` | Device fling, slop and simultaneous touch |
| P-070 | B1, C1 | `alternateAndReset`, `dragAndGestureExclusion`, `outputDuringAlternateDrag`, **real** `realAlternate47` | Device tmux, less and vim |
| P-071 | C1 | `mousePriorityAndDirection`, `fragmentedModes`, `boundedWheelReports` | Device trackpad, scale and cell hit testing |
| P-072 | B2, F3 | `anchoredReading`, `returnOnlyOnInput`, `selectionAndScreenCopy` | Mac clearance above last row. Device VoiceOver and ⌘↓ |
| P-073 | B1, B2, B5, F4 | `specialKeyBytes`, `physicalAndOneShotModifiers`, `composedTextOnce`, `cancelOnlyTheMarkedText`, `noReplayOnTransfer`, `virtualReturn`, `emptyComposition`, `committedScalars` | Device ABNT/US, dictation, focus and system shortcuts |
| P-074 | B1 | `classicControls`, `physicalAndOneShotModifiers` | Device Ctrl-Space and Option |
| P-075 | F3, F4 | `readingAndAnnouncement` exposes visible text and the new-output state only | Device VoiceOver output, cursor and full keyboard journey |
| P-077 | C1, C4, F4 | `selectionAndScreenCopy`, `copiedRows`, `moveFinishedSelection`, **real** `realSelectionReflow`, `realSelectionEviction`, `realClearSelection`, `realSelectionAfterTruncation` | Mac handles, system copy/share menu. Device Shift-drag |
| P-078 | C1 | `copiedRows`, **real** `realWraps`, `realWideGapReflow` | Mac rendered wide cells and split output |
| P-079 | C4 | `selectionAndScreenCopy`, `readOnlyAfterRevocation` | Mac empty/active/copied notices and pasteboard |
| P-080 | B2, B6 | `pastePaths`, `multilineAndLossOfFocus`, `noReplayOnTransfer`, `pasteEndsSelection` | Device permission, first textual item, drop and ⌘V |
| P-081 | B6 | `pastePaths`, `pasteTable`, `controlsAndCancellation`, `resumePaste`, `rejectLateQuestion` | Mac confirmation, dismissal and focus |
| P-082 | B6 | `pastePaths`, `pasteTable`, **real** `realPasteAndFilteredOutput` | Mac view paste and actual PTY framing |
| R08, R11 | F3, F4 | `readOnlyAfterRevocation`, `noReplayOnTransfer`, `redaction`, `classicControls`, `discardSuspendedKey`, `suspendDuringAdmission`, `suspendBeforeTransmission` | Device suspension, two scenes and private diagnostics |

## Android test and patch index

The typed key vectors follow [KeyboardHandler](https://github.com/connectbot/termlib/blob/0.4.0/lib/src/main/java/org/connectbot/terminal/KeyboardHandler.kt),
[libvterm keyboard.c](https://github.com/connectbot/termlib/blob/0.4.0/lib/src/main/cpp/libvterm/src/keyboard.c)
and the classic control mapping in KeyboardBytes.kt. P-074 has no Android unit test.
The table covers the Kotlin tests in this slice. Other connector tests concern login, transport,
output filtering or termination and stay with Access and Shell.

| TerminalFontSizeTest | Swift |
| --- | --- |
| `aStepMovesOneWholeSize` | `fontPerTab` |
| `aStepAfterAPinchLandsOnTheNearestWholeSizeInItsDirection` | `fontPerTab` |
| `stepsAndPinchesStopAtTheSameLimits` | `fontPerTab` |

| TerminalScrollTest | Swift |
| --- | --- |
| `aPlainShellLeavesScrollingToTheTerminal` | `alternateAndReset` |
| `theAlternateScreenGetsOneArrowPerRow` | `alternateAndReset` |
| `applicationCursorKeysChangeTheArrows` | `alternateAndReset` |
| `aProgramCanTurnAlternateScrollOff` | `alternateAndReset` |
| `leavingTheAlternateScreenReturnsScrollingToTheTerminal` | `alternateAndReset` |
| `sgrMouseReportsOneWheelNotchPerThreeRowsAtThePointedCell` | `mousePriorityAndDirection` |
| `mouseReportingWorksOnThePrimaryScreenInTheLegacyEncoding` | `mousePriorityAndDirection` |
| `modesSetInOneSequenceOrSplitAcrossPacketsAreSeen` | `mousePriorityAndDirection` |
| `aDragScrollsOneRowForEachRowOfFingerTravelTowardsOlderContentWhenItGoesDown` | `dragAndGestureExclusion` |
| `aDragPointsTheWheelAtTheCellUnderTheFinger` | `dragAndGestureExclusion` |
| `anEndedSessionLeavesScrollingToTheTerminal` | `readOnlyAfterRevocation` |
| `theOtherMouseProtocolsAreSpokenAsAsked` | `mousePriorityAndDirection` |
| `aSoftResetEndsMouseReporting` | `fragmentedModes` |
| `resettingMouseReportingReturnsToArrowsOnTheAlternateScreen` | `mousePriorityAndDirection` |
| `aTerminalResetForgetsTheModes` | `fragmentedModes` |
| `aTerminalResetInsideAnUnfinishedStringForgetsTheModes` | `fragmentedModes` |
| `aTerminalResetAfterAKilledProgramKeepsDragsAwayFromTheShell` | `alternateAndReset` |
| `aSoftResetWithAParameterEndsMouseReporting` | `fragmentedModes` |
| `aModeChangePaddedWithZerosStillCounts` | `fragmentedModes` |
| `aModeChangeSeparatedByColonsStillCounts` | `fragmentedModes` |
| `sequencesTheTerminalIgnoresAreNotModes` | `fragmentedModes` |
| `modesQuotedInAWindowTitleAreNotModes` | `fragmentedModes` |

| CopiedTextTest | Swift |
| --- | --- |
| `keeps the space where a line wrapped` | `copiedRows`, `realWraps` |
| `keeps the wrapped space in line mode` | `copiedRows` |
| `keeps the first line's indentation` | `copiedRows`, `realWraps` |
| `a word split by the wrap stays whole` | `copiedRows`, `realWraps` |
| `a wide character that did not fit at the wrap brings no space` | `copiedRows`, `realWraps` |
| `still drops the padding after a line and the blank lines around the text` | `copiedRows` |
| `a blank selection copies nothing` | `selectionAndScreenCopy` |

| ReadingPositionTest | Swift |
| --- | --- |
| `new output does not move the text being read` | `anchoredReading` |
| `a full history still keeps the text being read` | `anchoredReading`, `realHistory` |
| `text dropped from the history gives way to the oldest line left` | `anchoredReading`, `realHistory` |
| `the end stays the end` | `readingAndAnnouncement` |
| `clearing the history returns to the end` | `anchoredReading` |
| `new output is announced only until the end is reached` | `anchoredReading` |
| `lines pushed by a shorter screen are not new output` | `anchoredReading`, `realHistory`, `realHeightOnlyResize` |
| `a full-screen program is shown even when it opens while reading` | `anchoredReading`, `realHistory` |

| SshSessionConnectorTest | Swift |
| --- | --- |
| `inputBytesReachTheServerInOrder` | `composedTextOnce`, `typedInputAndLatestGrid` |
| `fiveLinesPasteImmediatelyWithMixedEndingsAndNoExtraLineForTrailingNewline` | `pastePaths`, `pasteTable` |
| `sixLinesSendNothingUntilConfirmedAndCancellationSendsNothing` | `pastePaths`, `multilineAndLossOfFocus`, `pasteTable` |
| `pastedControlsThatCouldRunCommandsBecomeSpaces` | `pastePaths`, `controlsAndCancellation` |

| termlib patch | Swift |
| --- | --- |
| 0001 copied text | `copiedRows`, `realWraps` |
| 0002 wrap in parts | `realWraps` feeds the two parts in separate Session events |
| 0003 scroll controller | `anchoredReading`, `readingAndAnnouncement`, `returnOnlyOnInput`, `realHistory` |
| 0004 long history | `realHistory` at 10,000 retained rows, including eviction of the anchor |
