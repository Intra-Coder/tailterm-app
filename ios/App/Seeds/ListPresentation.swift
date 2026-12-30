import SwiftUI

/// Content for the window's shared sheet. Use the same presentation ID for dismissal
/// from the sheet binding, including when a transition ends before the content appears.
struct ListPresentation<Other: View>: View {
    let window: ListAsker.Window
    let item: ListAsker.Presentation
    @ViewBuilder let other: (UUID) -> Other

    var body: some View {
        Group {
            switch item.content {
            case .question(let prompt, let attempt):
                let presentation = SeedQuestionPresentation(prompt: prompt, attempt: attempt, shown: { _ in }) {
                    [weak window, id = item.id] _, answer in window?.answer(id, trust: answer == .trust)
                }
                ListQuestionContent(presentation: presentation)
            case .approval(let address, _, let name):
                if let url = address.url {
                    ApprovalPage(url: url, machine: name) { window.closeApproval(item.id, failed: $0) }
                } else {
                    Color.clear.onAppear { window.closeApproval(item.id, failed: true) }
                }
            case .other:
                other(item.id)
            }
        }
        .onDisappear { window.dismiss(item.id) }
        .id(item.id)
    }
}

private struct ListQuestionContent: View {
    @State var presentation: SeedQuestionPresentation

    var body: some View {
        SeedQuestionSheet(presentation: presentation)
    }
}
