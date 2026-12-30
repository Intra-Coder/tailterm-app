import Access
import Machines
import SwiftUI

/// The identity returned to the window with every event from this presentation.
struct SeedQuestion: Identifiable, Equatable, Sendable {
    let id = UUID()
    let scene: UUID
    let attempt: AttemptID
    let machine: MachineID
    let key: HostKey

    init(prompt: SeedPrompt, attempt: AttemptID) {
        scene = prompt.scene
        self.attempt = attempt
        machine = prompt.machine
        key = prompt.key
    }
}

/// One presentation in the window that received the prompt. The presenter calls withdraw()
/// before removing or replacing it when the query ends. A new sheet gets a new presentation.
@MainActor
final class SeedQuestionPresentation: Identifiable {
    enum Answer: Equatable { case refuse, trust }

    private enum Phase {
        case delivered
        case shown(trustAt: ContinuousClock.Instant)
        case finished
    }

    nonisolated let question: SeedQuestion
    nonisolated var id: UUID { question.id }
    private var phase = Phase.delivered
    private let now: () -> ContinuousClock.Instant
    private let shown: (SeedQuestion) -> Void
    private let answered: (SeedQuestion, Answer) -> Void

    init(prompt: SeedPrompt, attempt: AttemptID, now: @escaping () -> ContinuousClock.Instant = { .now },
         shown: @escaping (SeedQuestion) -> Void, answered: @escaping (SeedQuestion, Answer) -> Void) {
        question = SeedQuestion(prompt: prompt, attempt: attempt)
        self.now = now
        self.shown = shown
        self.answered = answered
    }

    func didAppear() {
        guard case .delivered = phase else { return }
        // Start after the presentation transition. Each tap checks this presentation's own deadline.
        phase = .shown(trustAt: now() + .milliseconds(500))
        shown(question)
    }

    func answer(_ answer: Answer) {
        guard case .shown(let trustAt) = phase, answer == .refuse || now() >= trustAt else { return }
        phase = .finished
        answered(question, answer)
    }

    func withdraw() { phase = .finished }
}

struct SeedQuestionSheet: View {
    let presentation: SeedQuestionPresentation

    var body: some View {
        let question = presentation.question
        let name = question.machine.label
        DecisionSheet(title: "Confirmar a identidade de \(name)", machine: question.machine.name,
                      escape: { presentation.answer(.refuse) }, appeared: presentation.didAppear,
                      explicitDecisionKeys: true, safeActionFirst: true) {
            Text("O Tailterm vai pedir a \(name) a lista das suas máquinas. Antes, confira se é ela mesma.")
            Fingerprint(label: "Impressão digital", key: question.key)
            Text("Depois disso, o Tailterm recusa outra identidade.")
            DisclosureGroup("Como conferir") {
                Text("Compare com a impressão digital vista na própria \(name). Se não puder comparar agora, toque em Não confiar.")
            }
            .accessibilityIdentifier("seed-check")
        } safe: {
            WideButton(title: "Não confiar") { presentation.answer(.refuse) }
                .keyboardShortcut(.cancelAction)
                .accessibilityIdentifier("seed-refuse")
        } action: {
            WideButton(title: "Confiar e buscar a lista") { presentation.answer(.trust) }
                .accessibilityIdentifier("seed-trust")
        }
        .onDisappear(perform: presentation.withdraw)
        .id(presentation.id)
    }
}
