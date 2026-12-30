import Drafts

/// The right to replace or delete the one copy of this file. Holding a value is
/// the proof that this edition wrote that copy, showed it on screen or found none.
/// There is no way to build one from an unknown copy, so it cannot be erased.
struct Possession {
    let generation: DraftGeneration
    let origin: DraftOrigin
    /// What the record holds. nil when the opening found no copy.
    private(set) var edit: Edit?

    /// Nothing stored, or a copy that continues an edit this edition handed to Drafts.
    init?(_ opening: DraftOpen, written: [Written?]) {
        if let draft = opening.draft {
            guard written.contains(where: { $0?.matches(draft) == true }) else { return nil }
        }
        self.init(opening)
    }

    /// The copy the person now sees in the editor, or the one they chose.
    init(shown opening: DraftOpen) { self.init(opening) }

    private init(_ opening: DraftOpen) {
        generation = opening.generation
        origin = opening.origin
        edit = opening.draft?.edit
    }

    mutating func wrote(_ next: Edit) { edit = next }
}

/// An edit this edition handed to Drafts and the record that would receive it.
struct Written {
    let origin: DraftOrigin
    let edit: Edit

    /// finishSave can update just the base, leaving everything else intact.
    func matches(_ draft: Draft) -> Bool {
        draft.reference.origin == origin && edit.withBase(draft.edit.base) == draft.edit
    }
}
