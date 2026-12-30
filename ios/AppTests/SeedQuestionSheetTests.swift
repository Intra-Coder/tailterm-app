@testable import Access
@testable import Machines
import SwiftUI
import UIKit
import XCTest
@testable import Tailterm

@MainActor
final class SeedQuestionSheetTests: XCTestCase {
    private let key = HostKeyBlob(openSSH: "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIAABAgMEBQYHCAkKCwwNDg8QERITFBUWFxgZGhscHR4f")!.display

    func testTwoWindowsShowAndAnswerTheirOwnQuestions() async throws {
        let scene = try activeScene()
        let previous = scene.keyWindow
        let firstShown = expectation(description: "aurora shown")
        let secondShown = expectation(description: "nas shown")
        var now = ContinuousClock.now
        var shown: [SeedQuestion] = [], answers: [SeedQuestion] = []
        let first = SeedQuestionPresentation(prompt: try prompt("aurora"), attempt: AttemptID(), now: { now }) {
            shown.append($0)
            firstShown.fulfill()
        } answered: { question, _ in answers.append(question) }
        let second = SeedQuestionPresentation(prompt: try prompt("pine.example.ts.net"), attempt: AttemptID(), now: { now }) {
            shown.append($0)
            secondShown.fulfill()
        } answered: { question, _ in answers.append(question) }

        XCTAssertTrue(shown.isEmpty)
        let firstWindow = window(in: scene, showing: Modal { SeedQuestionSheet(presentation: first) })
        defer {
            firstWindow.isHidden = true
            previous?.makeKey()
        }
        try await waitForAppearance(firstShown)
        let secondWindow = window(in: scene, showing: Modal { SeedQuestionSheet(presentation: second) })
        defer { secondWindow.isHidden = true }
        try await waitForAppearance(secondShown)
        XCTAssertEqual(shown, [first.question, second.question])
        XCTAssertNotEqual(first.question.scene, second.question.scene)
        XCTAssertNotEqual(first.question.attempt, second.question.attempt)

        now += .milliseconds(500)
        first.answer(.trust)
        XCTAssertEqual(answers, [first.question])
        second.answer(.trust)
        XCTAssertEqual(answers, [first.question, second.question])
    }

    func testInterruptionKeepsTheSamePresentation() async throws {
        let scene = try activeScene()
        let previous = scene.keyWindow
        let appeared = expectation(description: "question shown")
        var now = ContinuousClock.now
        var shown: [SeedQuestion] = [], replies: [SeedQuestion] = []
        let presentation = SeedQuestionPresentation(prompt: try prompt("aurora"), attempt: AttemptID(), now: { now }) {
            shown.append($0)
            appeared.fulfill()
        } answered: { question, _ in replies.append(question) }

        let asking = window(in: scene, showing: Modal { SeedQuestionSheet(presentation: presentation) })
        defer {
            asking.isHidden = true
            previous?.makeKey()
        }
        try await waitForAppearance(appeared)
        let sheet = try XCTUnwrap(asking.rootViewController?.presentedViewController)
        now += .milliseconds(500)

        let cover = window(in: scene, showing: Color.black, level: .alert)
        XCTAssertFalse(asking.isKeyWindow)
        cover.isHidden = true
        asking.makeKey()
        XCTAssertTrue(asking.rootViewController?.presentedViewController === sheet)
        XCTAssertEqual(shown, [presentation.question])
        XCTAssertTrue(replies.isEmpty)

        presentation.answer(.trust)
        presentation.answer(.refuse)
        XCTAssertEqual(replies, [presentation.question])
    }

    func testReplacingQuestionInTheSameSheetStartsANewAppearance() async throws {
        let scene = try activeScene()
        let previous = scene.keyWindow
        let prompt = try prompt("aurora")
        let attempt = AttemptID()
        let firstShown = expectation(description: "first question shown")
        let secondShown = expectation(description: "replacement question shown")
        var shown: [SeedQuestion] = []
        func question(fulfilling expectation: XCTestExpectation) -> SeedQuestionPresentation {
            SeedQuestionPresentation(prompt: prompt, attempt: attempt, shown: {
                shown.append($0)
                expectation.fulfill()
            }, answered: { _, _ in XCTFail("No answer") })
        }

        let first = question(fulfilling: firstShown)
        let second = question(fulfilling: secondShown)
        let slot = QuestionSlot(first)
        let window = window(in: scene, showing: QuestionModal(slot: slot))
        defer {
            window.isHidden = true
            previous?.makeKey()
        }
        try await waitForAppearance(firstShown)
        let sheet = try XCTUnwrap(window.rootViewController?.presentedViewController)

        slot.presentation = second
        try await waitForAppearance(secondShown)
        XCTAssertTrue(window.rootViewController?.presentedViewController === sheet)
        XCTAssertEqual(shown, [first.question, second.question])
    }

    func testDismissingSheetWithdrawsItsUnansweredQuestion() async throws {
        let scene = try activeScene()
        let previous = scene.keyWindow
        let appeared = expectation(description: "question shown")
        let disappeared = expectation(description: "sheet dismissed")
        var now = ContinuousClock.now
        var replies: [SeedQuestionPresentation.Answer] = []
        let presentation = SeedQuestionPresentation(prompt: try prompt("aurora"), attempt: AttemptID(), now: { now },
                                                    shown: { _ in appeared.fulfill() }, answered: { _, answer in replies.append(answer) })
        let slot = QuestionSlot(presentation)
        let window = window(in: scene, showing: QuestionModal(slot: slot, disappeared: { disappeared.fulfill() }))
        defer {
            window.isHidden = true
            previous?.makeKey()
        }
        try await waitForAppearance(appeared)
        now += .milliseconds(500)

        slot.open = false
        try await waitForAppearance(disappeared)
        presentation.answer(.trust)
        presentation.answer(.refuse)
        XCTAssertTrue(replies.isEmpty)
    }

    func testModalKeepsTheQuestionAndOnlyCancelKeysAnswer() async throws {
        let scene = try activeScene()
        let previous = scene.keyWindow
        defer { previous?.makeKey() }

        let cancels: [(String, UIKeyModifierFlags)] = [(UIKeyCommand.inputEscape, []), (".", .command)]
        for (input, modifiers) in cancels {
            let appeared = expectation(description: "question shown")
            var now = ContinuousClock.now
            var replies: [SeedQuestionPresentation.Answer] = []
            let presentation = SeedQuestionPresentation(prompt: try prompt("aurora"), attempt: AttemptID(), now: { now },
                                                        shown: { _ in appeared.fulfill() }, answered: { _, answer in replies.append(answer) })
            let window = window(in: scene, showing: Modal { SeedQuestionSheet(presentation: presentation) })
            defer { window.isHidden = true }
            try await waitForAppearance(appeared)
            let sheet = try XCTUnwrap(window.rootViewController?.presentedViewController)
            let modal = try XCTUnwrap(sheet.presentationController)
            // UIKit consults the presentation lock for the grabber swipe and the dimming view.
            XCTAssertTrue(sheet.isModalInPresentation || modal.delegate?.presentationControllerShouldDismiss?(modal) == false)

            now += .milliseconds(500)
            try send("\r", in: sheet)
            try send("\u{3}", in: sheet)
            XCTAssertTrue(replies.isEmpty)
            try send(input, modifiers: modifiers, in: sheet)
            try send(input, modifiers: modifiers, in: sheet)
            XCTAssertEqual(replies, [.refuse])
        }
    }

    func testNarrowLargestTypeDrawsInBothThemesAndScrollsPastTheFingerprint() async throws {
        let scene = try activeScene()
        let previous = scene.keyWindow
        defer { previous?.makeKey() }

        for (name, style) in [("claro", UIUserInterfaceStyle.light), ("escuro", .dark)] {
            let shown = expectation(description: "gallery shown")
            let presentation = SeedQuestionPresentation(prompt: try prompt("acorn.example.ts.net"), attempt: AttemptID(),
                                                        shown: { _ in shown.fulfill() }, answered: { _, _ in XCTFail("No answer") })
            XCTAssertEqual(presentation.question.key.groups.replacing(" ", with: ""),
                           String(key.fingerprint.dropFirst("SHA256:".count)))
            XCTAssertEqual(presentation.question.key.kind, "Ed25519")

            let host = UIHostingController(rootView: SeedQuestionSheet(presentation: presentation)
                .environment(\.dynamicTypeSize, .accessibility5))
            let viewport = CGRect(x: 0, y: 0, width: 320, height: 560)
            let container = UIViewController()
            container.addChild(host)
            host.view.frame = viewport
            container.view.addSubview(host.view)
            host.didMove(toParent: container)
            let window = UIWindow(windowScene: scene)
            window.rootViewController = container
            window.overrideUserInterfaceStyle = style
            window.makeKeyAndVisible()
            defer { window.isHidden = true }
            try await waitForAppearance(shown)

            host.view.layoutIfNeeded()
            let scroll = try XCTUnwrap(scrollView(in: host.view))
            XCTAssertEqual(host.view.bounds.width, 320)
            XCTAssertGreaterThan(scroll.bounds.height, 120)
            let insets = scroll.adjustedContentInset
            let visibleHeight = scroll.bounds.height - insets.top - insets.bottom
            XCTAssertGreaterThanOrEqual(insets.bottom, 44, "The inset includes the fixed refusal bar")
            XCTAssertGreaterThan(visibleHeight, 24)
            let first = -insets.top
            let last = scroll.contentSize.height - scroll.bounds.height + insets.bottom
            XCTAssertGreaterThan(last - first, scroll.bounds.height)
            // Reserve room for the fixed bar before overlapping the visible content.
            let step = max(1, visibleHeight - 24)
            let offsets = Array(stride(from: first, to: last, by: step)) + [last]
            var covered = CGFloat.zero
            for (index, offset) in offsets.enumerated() {
                scroll.setContentOffset(CGPoint(x: 0, y: offset), animated: false)
                XCTAssertEqual(scroll.contentOffset.y, offset, accuracy: 1)
                let top = scroll.contentOffset.y + insets.top
                XCTAssertLessThanOrEqual(top, covered + 1, "A section is missing between captures")
                covered = top + visibleHeight
                let image = UIGraphicsImageRenderer(bounds: viewport).image { _ in
                    XCTAssertTrue(host.view.drawHierarchy(in: viewport, afterScreenUpdates: true))
                }
                let capture = XCTAttachment(image: image)
                capture.name = "seed-320-AX5-\(name)-\(index)"
                capture.lifetime = .keepAlways
                add(capture)
            }
            XCTAssertEqual(covered, scroll.contentSize.height, accuracy: 1)
        }
    }

    func testConnectionQuestionKeepsItsEscapeAndDoesNotUseSeedKeyCommands() async throws {
        let scene = try activeScene()
        let previous = scene.keyWindow
        var refused = 0, trusted = 0
        let appeared = expectation(description: "connection sheet shown")
        let window = window(in: scene, showing: Modal {
            IdentityQuestionSheet(question: .init(machine: "elm.example.ts.net", key: key),
                                  trust: { trusted += 1 }, refuse: { refused += 1 })
                .background(Appearance { appeared.fulfill() })
        })
        defer {
            window.isHidden = true
            previous?.makeKey()
        }
        try await waitForAppearance(appeared)
        let sheet = try XCTUnwrap(window.rootViewController?.presentedViewController)
        XCTAssertNil(keyHandler(for: "\r", modifiers: [], in: sheet))
        XCTAssertNil(keyHandler(for: ".", modifiers: .command, in: sheet))
        try send(UIKeyCommand.inputEscape, in: sheet)
        XCTAssertEqual(refused, 1)
        XCTAssertEqual(trusted, 0)
    }

    private func prompt(_ name: String) throws -> SeedPrompt {
        SeedPrompt(machine: try XCTUnwrap(MachineID(name)), key: key, scene: UUID())
    }

    private func activeScene() throws -> UIWindowScene {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        return try XCTUnwrap(scenes.first { $0.keyWindow != nil } ?? scenes.first)
    }

    private func window(in scene: UIWindowScene, showing view: some View, level: UIWindow.Level = .normal) -> UIWindow {
        let window = UIWindow(windowScene: scene)
        window.windowLevel = level
        window.rootViewController = UIHostingController(rootView: view)
        window.makeKeyAndVisible()
        return window
    }

    private func waitForAppearance(_ expectation: XCTestExpectation) async throws {
        let result = await XCTWaiter().fulfillment(of: [expectation], timeout: 5)
        XCTAssertEqual(result, .completed, expectation.description)
        guard result == .completed else { throw MissingAppearance() }
    }

    private func keyHandler(for input: String, modifiers: UIKeyModifierFlags, in controller: UIViewController)
        -> (UIViewController, UIKeyCommand)? {
        // SwiftUI has its own Escape at the root of the sheet: who has the focus comes first.
        // Without one, any controller counts, so that "no handler" still looks everywhere.
        var found: (UIViewController, UIKeyCommand)?
        var queue = [controller]
        while let next = queue.popLast() {
            if let command = next.keyCommands?.first(where: { $0.input == input && $0.modifierFlags == modifiers }) {
                if next.isFirstResponder { return (next, command) }
                found = found ?? (next, command)
            }
            queue.append(contentsOf: next.children.reversed())
        }
        return found
    }

    private func send(_ input: String, modifiers: UIKeyModifierFlags = [], in sheet: UIViewController) throws {
        let (responder, command) = try XCTUnwrap(keyHandler(for: input, modifiers: modifiers, in: sheet))
        XCTAssertTrue(responder.isFirstResponder)
        XCTAssertTrue(command.wantsPriorityOverSystemBehavior)
        XCTAssertTrue(UIApplication.shared.sendAction(try XCTUnwrap(command.action), to: nil, from: command, for: nil))
    }

    private func scrollView(in view: UIView) -> UIScrollView? {
        if let scroll = view as? UIScrollView { return scroll }
        for child in view.subviews {
            if let scroll = scrollView(in: child) { return scroll }
        }
        return nil
    }

    private struct MissingAppearance: Error {}

    @Observable final class QuestionSlot {
        var open = true
        var presentation: SeedQuestionPresentation

        init(_ presentation: SeedQuestionPresentation) { self.presentation = presentation }
    }

    private struct QuestionModal: View {
        @Bindable var slot: QuestionSlot
        var disappeared: () -> Void = {}

        var body: some View {
            Color.clear.sheet(isPresented: $slot.open) {
                SeedQuestionSheet(presentation: slot.presentation).onDisappear(perform: disappeared)
            }
        }
    }

    private struct Modal<Content: View>: View {
        @State private var open = true
        @ViewBuilder let content: Content
        var body: some View { Color.clear.sheet(isPresented: $open) { content } }
    }

    private struct Appearance: UIViewControllerRepresentable {
        let appeared: () -> Void
        func makeUIViewController(context: Context) -> Controller { Controller(appeared) }
        func updateUIViewController(_ controller: Controller, context: Context) {}

        final class Controller: UIViewController {
            private var appeared: (() -> Void)?
            init(_ appeared: @escaping () -> Void) {
                self.appeared = appeared
                super.init(nibName: nil, bundle: nil)
            }
            @available(*, unavailable) required init?(coder: NSCoder) { nil }
            override func viewDidAppear(_ animated: Bool) {
                super.viewDidAppear(animated)
                appeared?()
                appeared = nil
            }
        }
    }
}
