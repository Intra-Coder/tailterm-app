import Editor
import SwiftUI

struct EditorToolbar: View {
    let session: EditorSession
    let landscape: Bool
    let status: String?
    let compactNotice: Bool
    let openNotice: () -> Void
    let copy: (String) -> Void
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let separateStatus = typeSize.isAccessibilitySize && !landscape
        let noticeLabel = session.pending || session.verifying ? "Não confirmado" : "Não salvo"
        let shownStatus = compactNotice ? noticeLabel : status
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Button {
                    session.close()
                } label: {
                    Image(systemName: "chevron.backward")
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("Voltar")
                .accessibilityIdentifier("editor.close")
                .accessibilityShowsLargeContentViewer { Text("Voltar") }
                .keyboardShortcut(.escape, modifiers: [])
                headerTitle(landscape: landscape, status: separateStatus ? nil : shownStatus,
                            opensNotice: !separateStatus && compactNotice)
                saveButton
                menu
            }
            .dynamicTypeSize(typeSize.isAccessibilitySize ? .large : typeSize)
            if separateStatus, let status = shownStatus {
                if compactNotice {
                    noticeButton(status) { statusLabel(status, attention: true, oneLine: false) }
                } else {
                    statusLabel(status, attention: false, oneLine: false)
                }
            }
        }
        .padding(.horizontal, 8)
    }

    @ViewBuilder
    private func headerTitle(landscape: Bool, status: String?, opensNotice: Bool) -> some View {
        if landscape {
            HStack(spacing: 6) {
                fileTitle
                if let status {
                    if opensNotice {
                        noticeButton(status) { statusLabel(status, attention: true) }
                            .layoutPriority(1)
                    } else {
                        statusLabel(status, attention: false)
                    }
                }
            }
        } else if opensNotice, let status {
            noticeButton(status) {
                VStack(alignment: .leading, spacing: 0) {
                    fileTitle
                    statusLabel(status, attention: true)
                }
            }
            .accessibilityValue(session.file.name)
        } else {
            VStack(alignment: .leading, spacing: 0) {
                fileTitle
                if let status { statusLabel(status, attention: false) }
            }
        }
    }

    private var fileTitle: some View {
        Text(verbatim: session.file.name)
            .font(.headline)
            .lineLimit(1)
            .truncationMode(.middle)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityIdentifier("editor.name")
            .accessibilityAddTraits(.isHeader)
    }

    private func statusLabel(_ status: String, attention: Bool, oneLine: Bool = true) -> some View {
        HStack(spacing: 4) {
            if attention { Image(systemName: "exclamationmark.triangle").accessibilityHidden(true) }
            Text(verbatim: status)
                .accessibilityIdentifier("editor.status")
        }
        .font(.subheadline)
        .foregroundStyle(attention ? Color.primary : Color.secondary)
        .fixedSize(horizontal: oneLine, vertical: !oneLine)
    }

    private func noticeButton<Label: View>(_ title: String, @ViewBuilder label: () -> Label) -> some View {
        Button {
            openNotice()
        } label: {
            label()
                .frame(minWidth: 44, minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityHint("Mostra o aviso do editor")
        .accessibilityIdentifier("editor.notice.open")
        .accessibilityShowsLargeContentViewer { Text(verbatim: title) }
    }

    private var saveButton: some View {
        let canSave = session.actions.savingAvailable && session.state?.canSave == true && !session.verifying
        return Button { session.save() } label: {
            Text("Salvar")
                .fontWeight(.semibold)
                .foregroundStyle(canSave ? Color.accentColor : Color.secondary)
                .fixedSize()
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!canSave)
        .keyboardShortcut("s", modifiers: .command)
        .accessibilityIdentifier("editor.save")
        .accessibilityHint(saveHint)
        .accessibilityShowsLargeContentViewer { Text("Salvar") }
    }

    private var menu: some View {
        let state = session.state
        return Menu {
            if let text = state?.memory?.text ?? state?.text {
                Button(state?.choice == .deferred && state?.memory != nil ? "Copiar o meu texto" : "Copiar todo o texto") {
                    copy(text)
                }
            }
            if session.hasFilesPreview && state?.text != nil && !session.filesPreviewVisible {
                Button("Prévia") { session.togglePreview() }.accessibilityIdentifier("editor.preview")
            } else if state?.canPreview == true && !session.hasFilesPreview {
                Button(state?.previewing == true ? "Editar" : "Visualizar") { session.togglePreview() }
            }
            if state?.canDiscardRecovered == true {
                Button("Descartar rascunho…", role: .destructive) { session.discardRecovered() }
            }
            if let settings = session.actions.settings { Button("Ajustes", action: settings) }
        } label: {
            Image(systemName: "ellipsis")
                .font(.title3)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .menuOrder(.fixed)
        .accessibilityLabel("Opções do editor")
        .accessibilityIdentifier("editor.menu")
        .accessibilityShowsLargeContentViewer { Text("Opções do editor") }
    }

    private var saveHint: String {
        if !session.actions.savingAvailable { return "Salvar na Máquina está indisponível." }
        if session.pending { return "Indisponível. Verifique o último salvamento antes." }
        if session.state?.identityMismatch == true { return "Indisponível nesta visita." }
        if session.state?.choice != nil { return "Indisponível. Escolha uma cópia antes." }
        if session.state?.unreadable.isEmpty == false { return "Indisponível. Há uma cópia que não pode ser lida." }
        if session.state?.draftError != nil { return "Indisponível. Não foi possível guardar uma cópia do texto." }
        return ""
    }
}
