#if DEBUG && targetEnvironment(simulator)
import Access
import Machines
import SwiftUI

/// A local example of the first contact with a Seed.
struct SeedQuestionExample: View {
    @State private var presentation: SeedQuestionPresentation?
    @State private var result: String?

    var body: some View {
        VStack {
            Button("Mostrar pergunta", action: ask)
            if let result { Text(result).accessibilityIdentifier("seed-result") }
        }
        .sheet(item: $presentation) { question in
            SeedQuestionSheet(presentation: question)
                .dynamicTypeSize(.accessibility5)
                .frame(width: 320)
        }
    }

    private func ask() {
        guard let machine = MachineID("acorn.example.ts.net"),
              let key = HostKeyBlob(openSSH: "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIAABAgMEBQYHCAkKCwwNDg8QERITFBUWFxgZGhscHR4f") else { return }
        result = nil
        var now = ContinuousClock.now
        presentation = SeedQuestionPresentation(prompt: SeedPrompt(machine: machine, key: key.display, scene: UUID()),
                                                attempt: AttemptID(), now: { now }) { _ in
            now += .milliseconds(500)
        } answered: { _, answer in
            result = answer == .refuse ? "Identidade recusada" : "Identidade aceita"
            presentation = nil
        }
    }
}
#endif
