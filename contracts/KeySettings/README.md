# Extra keys for a Session

All six parity IDs remain open. The Linux tests exercise the public API of
[KeySettings](../../ios/Packages/KeySettings) with values in memory.
The design references below point to sections and acceptance criteria in `04-design.md`.

| ID and Android reference | Design | Linux evidence | Still needs a Mac or device |
| --- | --- | --- | --- |
| P-011 [SettingsScreen][settings] | §1.2, S1 | `failedWritePreservesDraftAndDiscardUsesLastSuccess` checks when leaving needs confirmation. `savingBlocksChangesUntilCompletionAndAllowsRetry` checks the exit lock. | Mac — Back, confirmation, keep editing, progress and the failure message in pt-BR. |
| P-012 [ReorderableList][reorder] | §7, F2, F4 | `moveActionsFollowTheFullListAndStopAtEnds` compares one-step moves with a drag destination, including hidden choices and unavailable actions. | Mac — handles, edge scrolling and accessible actions for keys and Seeds. Device — haptics, keyboard and VoiceOver. |
| P-085 [ExtraKeysRow][row] | §3.1, A6, B4, B7 | `defaultRowAndMovedArrows` checks adjacent groups and the four caps in left, up, down, right order. `visibilityAndRestoreKeepTheChosenOrder` checks that hidden keys do not split groups. | Mac — connected Session only, scrolling, fades and 44 pt targets. Device — attach and detach a keyboard, try floating and split keyboards, check the last line and cursor. |
| P-086 [StickyModifiers and paste][terminal] | §3.1, B6, F3 | `modifiersToggleIndependentlyAndApplyOnce` checks the row and keyboard. `pasteOnlyRequestsPasteAndClearsBothModifiers` checks the intent without clipboard access. | Mac — latch styling and terminal integration. Device — spoken states, physical keyboard, paste permission and multiline confirmation. |
| P-087 [ExtraKeysSettingsScreen][editor] | §1.2, §7, F1, F2 | `visibilityAndRestoreKeepTheChosenOrder`, `defaultRowAndMovedArrows` and `lastVisibleChoiceIsLocked` check position, reset, arrow grouping and refusal reason. | Mac — preview, menu, disabled switch and explanation at the largest Dynamic Type size. Device — VoiceOver and drag gestures. |
| P-088 [ExtraKeysStore][store] | §1.2, S1 | `unreadableOrAllHiddenUsesDefaults`, `firstKnownChoiceWinsAndMissingKeysJoinHidden` and `existingRowGainsNewKeysOnlyWhenShown` cover recovery. `failedWritePreservesDraftAndDiscardUsesLastSuccess` checks the encoded value and save result. | Mac — connect the shared value to every Session and surface write errors. Device — verify persistence across relaunch. |

[ExtraKeys.kt][layout] and [ExtraKeysTest.kt][kotlin] define the signed, comma-separated
format. Supply `nil` for a failed read. A valid row keeps the first signed occurrence
of each known choice. Missing choices follow in default order, hidden. If none are visible,
the entire default row returns.

The caller writes the string from `beginSave()` and reports one outcome through
`finishSave(_:)`. Only success changes `saved`. Each Session owns its own `StickyModifiers`.
The caller gates paste on a connected Session with no pending confirmation.

`KeyPreferences` keeps the chosen row in the store that the app gives it. It runs on a serial queue of its own
(`DiskQueue`, from Machines), outside the main thread and the threads that Swift tasks share, so a slow disk
holds only the keys. Requests run in the order they arrive. `save` compares the stored bytes with the ones the
choice started from, and refuses when they differ. So nothing is written over keys that were not read yet, or
that another window saved since. Evidence: `aSlowDiskLeavesTheRestOfTheAppRunning`,
`theLastChoiceStaysWhenTheDiskIsSlow` and `keysThatWereNotReadAreNeverReplaced`.

Run [layout and editing tests][tests] and [modifier tests][modifiers] from the repository root.

```sh
swift test --package-path ios/Packages/KeySettings -j 2 -Xswiftc -strict-concurrency=complete -Xswiftc -warnings-as-errors
```

[settings]: ../../app/src/main/kotlin/tech/intrador/tailterm/settings/SettingsScreen.kt
[reorder]: ../../app/src/main/kotlin/tech/intrador/tailterm/settings/ReorderableList.kt
[row]: ../../app/src/main/kotlin/tech/intrador/tailterm/session/ExtraKeysRow.kt
[terminal]: ../../app/src/main/kotlin/tech/intrador/tailterm/session/TerminalWithExtraKeys.kt
[editor]: ../../app/src/main/kotlin/tech/intrador/tailterm/session/ExtraKeysSettingsScreen.kt
[store]: ../../app/src/main/kotlin/tech/intrador/tailterm/storage/ExtraKeysStore.kt
[layout]: ../../core/src/main/kotlin/tech/intrador/tailterm/ExtraKeys.kt
[kotlin]: ../../core/src/test/kotlin/tech/intrador/tailterm/ExtraKeysTest.kt
[tests]: ../../ios/Packages/KeySettings/Tests/KeySettingsTests/KeySettingsTests.swift
[modifiers]: ../../ios/Packages/KeySettings/Tests/KeySettingsTests/StickyModifiersTests.swift
