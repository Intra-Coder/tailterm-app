import Access
import FileBrowser
import SwiftUI
import UIKit

/// The panel changes placement with the window. All openings belong to its
/// model, including the text view, reading position and transfer presentation.
struct FilesSurfaces<Folder: View>: View {
    let content: FilesContent
    let model: FilesModel
    let login: ConnectionWindow
    let returnedToFolder: () -> Void
    @ViewBuilder let folder: Folder

    @Environment(\.openURL) private var openURL
    @Environment(\.horizontalSizeClass) private var widthClass

    private var editing: Bool { content.editor != nil || content.opening }

    var body: some View {
        VStack(spacing: 0) {
            if content.hasForegroundFile { controls }
            ZStack {
                transfers
                    .opacity(editing ? 0 : 1)
                    .allowsHitTesting(!editing)
                    .accessibilityHidden(editing)
                if let editor = content.editor {
                    EditorScreen(session: editor, filesPreview: { text in
                        AnyView(markdown(text, editor: editor))
                    })
                } else if content.opening {
                    VStack(spacing: 12) {
                        ProgressView("Abrindo…")
                        Button("Cancelar") { content.back() }.frame(minHeight: 44)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color("Surface"))
                }
            }
            TransferCleanupBanner(storage: content.transfersStorage)
        }
        .frame(maxWidth: content.hasForegroundFile && widthClass == .regular &&
               UIDevice.current.userInterfaceIdiom == .pad && !content.expanded ? Page.panel : .infinity)
        .frame(maxWidth: .infinity, alignment: .trailing)
        .background(Color("Surface"))
        .onChange(of: content.hasForegroundFile) { wasOpen, open in
            if wasOpen && !open {
                content.expanded = false
                returnedToFolder()
            }
        }
        .accessibilityAction(.escape) { _ = content.back() }
        .simultaneousGesture(DragGesture(minimumDistance: 24).onEnded { drag in
            guard editing, UIDevice.current.userInterfaceIdiom == .phone,
                  drag.startLocation.x < 22, drag.translation.width >= 72,
                  drag.translation.width > abs(drag.translation.height) * 2 else { return }
            _ = content.back()
        }, including: editing ? .all : .none)
    }

    private var controls: some View {
        HStack {
            if content.editor != nil, model.state.canReconnect {
                Button("Reconectar") { model.send(.reconnect) }
                    .frame(minHeight: 44)
                    .accessibilityIdentifier("file-reconnect")
            }
            Spacer(minLength: 0)
            if UIDevice.current.userInterfaceIdiom == .pad && widthClass == .regular {
                Button(content.expanded ? "Voltar ao painel" : "Expandir",
                       systemImage: content.expanded ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right") {
                    content.expanded.toggle()
                }
                .frame(minHeight: 44)
                .accessibilityIdentifier("file-expand")
            }
        }
        .padding(.horizontal, 12)
    }

    @ViewBuilder private var transfers: some View {
        if let presentation = content.transfer {
            TransferPanel(model: presentation, machine: model.target.machine.label,
                          actions: TransferActions(openApproval: login.openPage, openVPN: openVPN,
                                                   visitNotice: notice)) {
                folder
            }
        } else {
            folder
        }
    }

    @ViewBuilder private func markdown(_ text: String, editor: EditorSession) -> some View {
        if let preview = content.preview {
            MarkdownPreviewScreen(session: preview, text: text, position: editor.previewPosition,
                                  onPosition: { editor.previewPosition = $0 },
                                  onEdit: editor.togglePreview, openAddress: openAddress)
        }
    }

    private func openAddress(_ address: String) async -> Bool {
        guard let url = URL(string: address) else { return false }
        return await withCheckedContinuation { answer in
            openURL(url) { accepted in answer.resume(returning: accepted) }
        }
    }

    private func openVPN() {
        if let url = URL(string: "tailscale://") { openURL(url) }
    }

    private func notice(_ end: VisitEnd) -> TransferVisitNotice? {
        guard model.state.phase == .ended(end), case .ended(let ending) = login.phase else { return nil }
        return TransferVisitNotice(text: ending.text ?? ending.title, retry: model.state.canReconnect, prefixName: false)
    }
}
