@testable import Editor
import Foundation
import Testing

private func every(_ length: Int, of steps: [Step], after start: [Step]) -> [[Step]] {
    var sequences = [start]
    for _ in 0..<length { sequences = sequences.flatMap { prefix in steps.map { prefix + [$0] } } }
    return sequences
}

@discardableResult
private func expectNoFault(_ sequences: [[Step]]) async throws -> Survey {
    let found = try await survey(sequences)
    if !found.faults.isEmpty { Issue.record("\(found.summary)") }
    return found
}

@Test func everyShortSequenceKeepsUnseenText() async throws {
    // Without the key the opening hides the draft, so it needs one more step.
    // In the last start the hidden draft equals the reading of the opening.
    let steps: [Step] = [.typing, .changed, .keyLost, .keyBack, .reload, .leave, .diskFails, .reopen]
    try await expectNoFault(every(3, of: steps, after: [.reopen]) + every(4, of: steps, after: [.blindReopen])
        + every(3, of: steps, after: [.matched, .blindReopen]))
}

@Test func intermittentKeyKeepsUnseenText() async throws {
    // The hidden draft equals the opening. Once recognized, only the person or
    // a new reading of the same content may remove it.
    let steps: [Step] = [.keyLost, .keyBack, .changed, .retry, .typing, .undo]
    try await expectNoFault(every(4, of: steps, after: [.matched, .blindReopen, .offline, .keyBack, .retry])
        + every(4, of: steps, after: [.matched, .blindReopen, .deleteFails, .keyBack, .retry, .diskBack]))
}

@Test func retypingKeepsUnseenText() async throws {
    // Words typed and taken back leave the stored draft on screen.
    let steps: [Step] = [.keyLost, .keyBack, .changed, .matchedRead, .retry, .typeBack]
    try await expectNoFault(every(4, of: steps, after: [.reopen, .typeBack, .keyLost]))
}

@Test func disputedSequencesKeepUnseenText() async throws {
    let steps: [Step] = [.typing, .changed, .memory, .stored, .deleteFails, .readFails, .diskBack,
                         .retry, .closing, .closeRetrying, .closeReloading, .indexLost]
    try await expectNoFault(every(3, of: steps, after: [.reopen, .indexLost, .reopen, .typing, .second, .indexBack]))
}

/// An answer can come late, twice, or after the text changed.
@Test func lateAnswersKeepUnseenText() async throws {
    try await expectNoFault(every(4, of: [.askLeave, .typing, .typeAlike, .second, .dismiss, .answer, .answerFirst],
                                  after: [.reopen, .typing])
        + every(4, of: [.ask, .askStored, .typing, .answer, .answerFirst, .arrives, .retry],
                after: [.reopen, .arrives, .retry])
        + every(4, of: [.askDiscard, .typing, .answer, .answerOther, .answerFirst, .changed, .dismiss],
                after: [.reopen, .changed]))
}

@Test func sequencesAboutQuestionsKeepUnseenText() async throws {
    try await expectNoFault(drawn(3000, seed: 1076, kinds: 7, length: 14, from: Step.aboutQuestions,
                              after: [[.reopen], [.reopen, .typing], [.reopen, .arrives, .retry], [.reopen, .changed]]))
}

@Test func longSequencesKeepUnseenText() async throws {
    try await expectNoFault(drawn(1500, seed: 1071, kinds: 6, length: 14))
}

/// Every sequence of this file checks that an offered action answers, and that
/// one not offered does nothing. Here each offer comes often enough to matter.
@Test func everyOfferedActionAnswers() async throws {
    let found = try await expectNoFault(drawn(2000, seed: 1075, kinds: 8, length: 14, from: Step.aboutOffers,
                                               after: [[.reopen], [.reopen, .arrives, .retry], [.offline, .reopen],
                                                       [.reopen, .changed, .send], [.reopen, .arrives, .retry, .postpone]]))
    for action in ["verify", "read again", "reload", "overwrite", "save", "save and close", "ask discard", "discard",
                   "choose", "defer", "resume", "cancel", "edit"] {
        #expect(found.used[action, default: 0] >= 20, "\(action) \(found.used[action, default: 0])")
    }
}

@Test func sequencesAboutKeysKeepUnseenText() async throws {
    try await expectNoFault(drawn(3000, seed: 1072, kinds: 7, length: 14, from: Step.aboutKeys))
}

@Test func sequencesAboutSendsKeepUnseenText() async throws {
    try await expectNoFault(drawn(3000, seed: 1073, kinds: 7, length: 14, from: Step.aboutSends))
}

@Test func sequencesAboutChoicesKeepUnseenText() async throws {
    try await expectNoFault(drawn(3000, seed: 1074, kinds: 7, length: 14, from: Step.aboutChoices,
                              after: [[.reopen], [.reopen, .arrives, .retry]]))
}

/// The text goes and comes back while an answer is on its way, and the file
/// changes meanwhile. The answer may erase or replace nothing without asking.
@Test func lateAnswersKeepRetypedText() async throws {
    let steps: [Step] = [.typing, .undo, .second, .undoReading, .undoReadingExit, .undoReadingClose, .sendRetyped, .closeRetyped, .closeRetypedBlind,
                         .saveAndClose, .retry, .diskBack]
    try await expectNoFault(every(3, of: steps, after: [.reopen]) + every(3, of: steps, after: [.reopen, .typing]))
}

@Test func sequencesAboutAnswersKeepUnseenText() async throws {
    try await expectNoFault(drawn(2000, seed: 1077, kinds: 7, length: 14, from: Step.aboutAnswers,
                              after: [[.reopen], [.reopen, .typing], [.matched, .reopen]]))
}
