import KeySettings
import Testing

private let defaultOrder: [ExtraKey] = [
    .escape, .paste, .ctrl, .alt, .tab, .arrows, .pipe, .slash, .dash, .tilde,
    .home, .end, .pageUp, .pageDown,
]

@Test func defaultRowAndMovedArrows() {
    var editor = KeyEditor()
    #expect(editor.draft.order == defaultOrder)
    #expect(editor.draft.shown == defaultOrder)
    #expect(editor.draft.rowGroups == [
        [.escape], [.paste], [.ctrl, .alt, .tab], [.left, .up, .down, .right],
        [.pipe, .slash, .dash, .tilde], [.home, .end, .pageUp, .pageDown],
    ])

    editor.edit(.move(.paste, to: 0))
    editor.edit(.move(.arrows, to: 3))
    #expect(editor.draft.rowGroups == [
        [.paste], [.escape, .ctrl], [.left, .up, .down, .right], [.alt, .tab],
        [.pipe, .slash, .dash, .tilde], [.home, .end, .pageUp, .pageDown],
    ])
}

@Test func visibilityAndRestoreKeepTheChosenOrder() {
    var editor = KeyEditor()
    editor.edit(.move(.tilde, to: 3))
    let moved = editor.draft
    editor.edit(.toggle(.tilde))
    #expect(editor.draft.order == moved.order)
    #expect(!editor.draft.shown.contains(.tilde))
    #expect(editor.draft.rowGroups[2] == [.ctrl, .alt, .tab])
    editor.edit(.toggle(.tilde))
    #expect(editor.draft == moved)
    editor.edit(.toggle(.arrows))
    #expect(!editor.draft.rowGroups.joined().contains(.left))
    editor.edit(.restoreDefaults)
    #expect(editor.draft == KeyEditor().draft)
}

@Test func lastVisibleChoiceIsLocked() {
    var editor = KeyEditor()
    for key in defaultOrder where key != .arrows { editor.edit(.toggle(key)) }
    let before = editor.draft
    #expect(before.shown == [.arrows])
    let refusal = editor.edit(.toggle(.arrows))
    #expect(refusal == .lastVisibleKey)
    #expect(editor.draft == before)
    editor.edit(.toggle(.paste))
    editor.edit(.toggle(.arrows))
    #expect(editor.draft.shown == [.paste])
}

@Test func unreadableOrAllHiddenUsesDefaults() {
    for stored in [nil, "", "garbage", "+unknown,-Tab", "-Ctrl,+Ctrl", "Escape,+tab, +Alt",
                   "-Escape,-Paste,-Ctrl,-Alt,-Tab,-Arrows,-Pipe,-Slash,-Dash,-Tilde,-Home,-End,-PageUp,-PageDown"] {
        #expect(KeyLayout(stored: stored) == KeyLayout())
    }
}

@Test func firstKnownChoiceWinsAndMissingKeysJoinHidden() {
    let layout = KeyLayout(stored: "+Paste,+Bogus,-Escape,-Paste,+Escape,++Alt,+Ctrl,,+Tab ")
    #expect(layout.shown == [.paste, .ctrl])
    #expect(layout.encoded == "+Paste,-Escape,+Ctrl,-Alt,-Tab,-Arrows,-Pipe,-Slash,-Dash,-Tilde,-Home,-End,-PageUp,-PageDown")
    #expect(KeyLayout(stored: layout.encoded) == layout)
}

@Test func existingRowGainsNewKeysOnlyWhenShown() {
    var editor = KeyEditor(saved: KeyLayout(stored: "+Escape,+Ctrl,-Alt,+Tab,+Arrows,+Pipe,+Tilde,+Slash,+Paste"))
    #expect(!editor.hasChanges)
    #expect(editor.draft.shown == [.escape, .ctrl, .tab, .arrows, .pipe, .tilde, .slash, .paste])
    #expect(editor.draft.order.suffix(5) == [.dash, .home, .end, .pageUp, .pageDown])
    editor.edit(.toggle(.home))
    #expect(editor.draft.shown == [.escape, .ctrl, .tab, .arrows, .pipe, .tilde, .slash, .paste, .home])
}

@Test func failedWritePreservesDraftAndDiscardUsesLastSuccess() {
    var editor = KeyEditor()
    #expect(!editor.hasChanges)
    #expect(editor.leave == .allowed)
    editor.edit(.move(.slash, to: 0))
    editor.edit(.toggle(.ctrl))
    editor.edit(.toggle(.alt))
    let chosen = editor.draft
    #expect(editor.hasChanges)
    #expect(editor.leave == .confirmDiscard)
    let write = editor.beginSave()
    #expect(write == "+Slash,+Escape,+Paste,-Ctrl,-Alt,+Tab,+Arrows,+Pipe,+Dash,+Tilde,+Home,+End,+PageUp,+PageDown")
    editor.finishSave(.success)
    #expect(editor.saved == chosen)
    #expect(editor.saved == KeyLayout(stored: write))
    #expect(!editor.hasChanges)

    editor.edit(.restoreDefaults)
    _ = editor.beginSave()
    editor.finishSave(.failure)
    #expect(editor.state == .saveFailed)
    #expect(editor.draft == KeyLayout())
    #expect(editor.saved == chosen)
    #expect(editor.hasChanges)
    editor.discard()
    #expect(editor.draft == chosen)
    #expect(editor.state == .idle)
    #expect(!editor.hasChanges)
}

@Test func savingBlocksChangesUntilCompletionAndAllowsRetry() {
    var editor = KeyEditor()
    editor.edit(.toggle(.tab))
    let draft = editor.draft
    _ = editor.beginSave()
    #expect(editor.state == .saving)
    #expect(editor.leave == .blocked)
    let duplicate = editor.beginSave()
    #expect(duplicate == nil)
    let refusal = editor.edit(.restoreDefaults)
    #expect(refusal == .saving)
    editor.discard()
    #expect(editor.draft == draft)
    editor.finishSave(.failure)
    #expect(editor.leave == .confirmDiscard)
    let retry = editor.beginSave()
    #expect(retry == draft.encoded)
    #expect(editor.state == .saving)
    editor.finishSave(.success)
    #expect(editor.state == .idle)
    #expect(editor.saved == draft)
    #expect(editor.leave == .allowed)
    editor.edit(.toggle(.home))
    editor.edit(.toggle(.home))
    #expect(!editor.hasChanges)
}

@Test func moveActionsFollowTheFullListAndStopAtEnds() {
    var editor = KeyEditor()
    #expect(editor.moves(for: .escape) == [.down])
    #expect(editor.moves(for: .pageDown) == [.up])
    #expect(editor.moves(for: .arrows) == [.up, .down])
    editor.edit(.step(.escape, .up))
    editor.edit(.step(.pageDown, .down))
    editor.edit(.move(.ctrl, to: -1))
    editor.edit(.move(.ctrl, to: 14))
    #expect(editor.draft.order == defaultOrder)

    editor.edit(.toggle(.arrows))
    editor.edit(.step(.arrows, .up))
    editor.edit(.toggle(.arrows))
    var dragged = KeyEditor()
    dragged.edit(.move(.arrows, to: 4))
    #expect(editor.draft == dragged.draft)
    editor.edit(.step(.arrows, .down))
    #expect(editor.draft.order == defaultOrder)
    _ = editor.beginSave()
    #expect(editor.moves(for: .ctrl).isEmpty)
}
