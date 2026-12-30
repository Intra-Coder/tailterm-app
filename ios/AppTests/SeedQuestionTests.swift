@testable import Access
@testable import Machines
import XCTest
@testable import Tailterm

@MainActor
final class SeedQuestionTests: XCTestCase {
    private final class Clock {
        var now = ContinuousClock.now
        func advance(_ duration: Duration) { now += duration }
    }

    private struct Reply: Equatable {
        let question: SeedQuestion
        let answer: SeedQuestionPresentation.Answer
    }

    private let key = HostKeyBlob(openSSH: "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIAABAgMEBQYHCAkKCwwNDg8QERITFBUWFxgZGhscHR4f")!.display

    func testTrustWaitsForHalfASecondAfterEachAppearance() throws {
        let clock = Clock()
        let attempt = AttemptID()
        let prompt = SeedPrompt(machine: try XCTUnwrap(MachineID("aurora")), key: key, scene: UUID())
        var replies: [Reply] = [], appearances: [SeedQuestion] = []
        func deliver() -> SeedQuestionPresentation {
            SeedQuestionPresentation(prompt: prompt, attempt: attempt, now: { clock.now },
                                     shown: { appearances.append($0) }, answered: { replies.append(Reply(question: $0, answer: $1)) })
        }

        let first = deliver(), second = deliver()
        clock.advance(.seconds(60))
        first.answer(.trust)
        second.answer(.trust)
        XCTAssertTrue(replies.isEmpty)
        XCTAssertTrue(appearances.isEmpty)

        first.didAppear()
        clock.advance(.milliseconds(499))
        first.answer(.trust)
        XCTAssertTrue(replies.isEmpty)
        clock.advance(.milliseconds(1))
        first.answer(.trust)
        first.answer(.trust)
        first.answer(.refuse)
        XCTAssertEqual(replies, [Reply(question: first.question, answer: .trust)])

        second.didAppear()
        second.answer(.trust)
        XCTAssertNotEqual(first.id, second.id)
        XCTAssertEqual(replies.count, 1)
        XCTAssertEqual(appearances, [first.question, second.question])
        clock.advance(.milliseconds(500))
        second.answer(.trust)
        XCTAssertEqual(replies, [Reply(question: first.question, answer: .trust),
                                 Reply(question: second.question, answer: .trust)])
    }

    func testWithdrawalAndDelayedEventsStayWithTheirPresentation() throws {
        let clock = Clock()
        let prompt = SeedPrompt(machine: try XCTUnwrap(MachineID("aurora")), key: key, scene: UUID())
        let attempt = AttemptID()
        var replies: [Reply] = [], appearances: [SeedQuestion] = []
        func deliver() -> SeedQuestionPresentation {
            SeedQuestionPresentation(prompt: prompt, attempt: attempt, now: { clock.now },
                                     shown: { appearances.append($0) }, answered: { replies.append(Reply(question: $0, answer: $1)) })
        }

        let neverShown = deliver()
        neverShown.withdraw()
        let dropped = deliver()
        dropped.didAppear()
        let delayedTap = { dropped.answer(.trust) }
        dropped.withdraw()

        let current = deliver()
        current.didAppear()
        clock.advance(.milliseconds(500))
        neverShown.didAppear()
        neverShown.answer(.refuse)
        delayedTap()
        dropped.didAppear()
        dropped.answer(.refuse)
        dropped.withdraw()
        XCTAssertTrue(replies.isEmpty)
        XCTAssertEqual(appearances, [dropped.question, current.question])

        current.answer(.trust)
        current.answer(.trust)
        XCTAssertEqual(replies, [Reply(question: current.question, answer: .trust)])
    }

    func testRefusalIsImmediateAndReentrantEventsCannotAnswerAgain() throws {
        let prompt = SeedPrompt(machine: try XCTUnwrap(MachineID("aurora")), key: key, scene: UUID())
        var replies: [Reply] = []
        var reenter: (() -> Void)?
        let sheet = SeedQuestionPresentation(prompt: prompt, attempt: AttemptID(), shown: { _ in }) {
            replies.append(Reply(question: $0, answer: $1))
            if replies.count == 1 { reenter?() }
        }
        reenter = { sheet.answer(.refuse) }
        defer { reenter = nil }
        sheet.didAppear()
        sheet.answer(.refuse)
        XCTAssertEqual(replies, [Reply(question: sheet.question, answer: .refuse)])
    }
}
