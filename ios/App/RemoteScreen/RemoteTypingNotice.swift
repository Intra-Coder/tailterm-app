import RemoteControl
import SwiftUI

struct RemoteTypingNotice: View {
    let input: ControlAttempt
    @State private var composing = false
    @State private var sending = false

    private var hasWaitingInput: Bool { input.hasPendingInput || input.hasPendingText || input.hasPendingTransitions }

    var body: some View {
        Group {
            switch input.notice {
            case .omittedText:
                banner("Parte do texto não foi enviada.")
            case .discardedComposition:
                banner("O texto que você digitava não foi enviado.", copy: !input.recoverableText().isEmpty)
            case nil:
                if sending && hasWaitingInput { banner("Enviando…") }
                else if composing && input.hasComposition { banner("Texto ainda não enviado") }
            }
        }
        .task(id: input.hasComposition) {
            composing = false
            guard input.hasComposition else { return }
            do { try await Task.sleep(for: .milliseconds(500)) } catch { return }
            if !Task.isCancelled, input.hasComposition { composing = true }
        }
        .task(id: hasWaitingInput) {
            sending = false
            guard hasWaitingInput else { return }
            do { try await Task.sleep(for: .milliseconds(500)) } catch { return }
            if !Task.isCancelled, hasWaitingInput { sending = true }
        }
    }

    private func banner(_ title: String, copy: Bool = false) -> some View {
        HStack(spacing: 10) {
            label(title).fixedSize(horizontal: false, vertical: true)
            if copy { copyButton }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background { Rectangle().fill(.regularMaterial).allowsHitTesting(false) }
    }

    private func label(_ title: String) -> some View {
        Text(title).font(.callout).allowsHitTesting(false)
    }

    private var copyButton: some View {
        Button {
            let text = input.recoverableText()
            guard !text.isEmpty else { return }
            remoteCopy(text)
            AccessibilityNotification.Announcement("Copiado").post()
        } label: {
            Text("Copiar")
                .fixedSize(horizontal: true, vertical: false)
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.bordered)
    }
}
