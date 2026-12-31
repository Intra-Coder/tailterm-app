import Access
import FileBrowser
import FileListing
import SwiftUI
import WorkspaceLayout

struct FilesView: View {
    @Bindable var model: FilesModel
    let login: ConnectionWindow
    let stack: Bool
    let close: () -> Void
    let machines: () -> Void
    var address: AddressNotice?
    private func cancel() {
        if state.backLeavesVisit { close() } else { model.send(.cancelWait) }
    }
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dynamicTypeSize) private var typeSize
    @AccessibilityFocusState private var focused: [UInt8]?
    @State private var lastRow: [UInt8]?
    private var palette: WorkspacePalette { scheme == .dark ? .dark : .light }
    private var state: BrowserState { model.state }
    private var name: String { model.target.machine.label }
    private var nativeBack: Bool { stack && state.backLeavesVisit && model.content?.hasForegroundFile != true }
    private var fileOnTop: Bool { model.content?.hasForegroundFile == true }

    var body: some View {
        Group {
            if let content = model.content {
                FilesSurfaces(content: content, model: model, login: login,
                              returnedToFolder: { focused = lastRow }) { folder }
            } else {
                folder
            }
        }
        .foregroundStyle(palette.color(.onSurface))
        .background(Color("Surface"))
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(!nativeBack)
        .toolbarVisibility(fileOnTop ? .hidden : .visible, for: .navigationBar)
        .toolbar { controls }
        .accessibilityAction(.escape, back)
        .simultaneousGesture(DragGesture(minimumDistance: 12).onEnded { drag in
            guard stack, !fileOnTop, !nativeBack, drag.startLocation.x < 22, drag.translation.width >= 72,
                  drag.translation.width > abs(drag.translation.height) * 2 else { return }
            back()
        }, including: nativeBack ? .subviews : .all)
        .onChange(of: state.phase) { old, phase in
            if phase == .closed { close() }
            if old == .waiting(.approval), phase == .opening {
                AccessibilityNotification.Announcement("Conexão aprovada").post()
                focused = lastRow
            }
        }
        .onChange(of: model.details?.id) { _, id in
            if id == nil, login.sheet == nil { focused = lastRow }
        }
    }

    private var folder: some View {
        GeometryReader { area in
            if login.elsewhere != nil {
                ConnectionView(window: login, retry: {}, back: cancel, options: {}, machines: machines,
                               show: { ConnectionScenes.shared.showAsker(of: login) })
            } else if login.approval != nil && (area.size.height < 420 || typeSize.isAccessibilitySize || state.folder == nil) {
                approval
            } else {
                visit
            }
        }
    }

    private var visit: some View {
        VStack(spacing: 0) {
            if state.folder != nil || state.phase == .ready {
                FilesPathBar(model: model, palette: palette)
                    .disabled(!model.canNavigate)
                Divider()
            }
            if state.phase == .loading || (model.busyOpening && state.folder != nil) {
                ProgressView().progressViewStyle(.linear).accessibilityLabel("Abrindo")
            }
            if model.busyOpening && state.folder != nil && login.approval == nil {
                Text("Conectando a \(name)…").padding(.vertical, 8)
            }
            if let notice { strip(notice) }
            if let message = model.content?.returnNotice {
                Text(verbatim: message)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
                    .accessibilityIdentifier("files-return-notice")
            }
            if let folder = state.folder {
                FolderRows(model: model, folder: folder, palette: palette, focus: $focused) { row in
                    lastRow = row.entry.name
                    model.send(.open(row.entry, in: folder))
                }
                .id(folder)
            } else if model.busyOpening && login.approval == nil {
                VStack(spacing: 16) {
                    ProgressView().controlSize(.large)
                    Text("Conectando a \(name)…")
                    Button("Cancelar", action: cancel).frame(minHeight: 44)
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                Spacer(minLength: 0)
            }
            if login.approval != nil { approval }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func back() {
        if model.backFromFile() { return }
        if state.backLeavesVisit { close() } else { model.send(.back) }
    }

    @ToolbarContentBuilder private var controls: some ToolbarContent {
        if !nativeBack {
            ToolbarItem(placement: .topBarLeading) {
                Button("Voltar", systemImage: "chevron.left", action: back)
                    .tint(palette.color(.onSurface))
                    .accessibilityIdentifier("folder-back")
            }
        }
        ToolbarItem(placement: .principal) {
            VStack(spacing: 0) {
                Text("Arquivos").font(.headline)
                Text(verbatim: name).font(.caption).foregroundStyle(palette.color(.onSurfaceVariant))
            }.lineLimit(1).accessibilityElement(children: .combine).accessibilityAddTraits(.isHeader)
        }
        ToolbarItemGroup(placement: .topBarTrailing) {
            if state.folder != nil {
                Button(state.showHidden ? "Esconder ocultos" : "Mostrar ocultos",
                       systemImage: state.showHidden ? "eye.slash" : "eye") { model.send(.toggleHidden) }
                    .disabled(!model.canNavigate || state.canReconnect)
                    .accessibilityIdentifier("toggle-hidden")
            }
            Button("Fechar arquivos", systemImage: "xmark", action: close).accessibilityIdentifier("close-files")
        }
    }

    private var notice: FilesNotice? {
        var ending: ConnectionEnding?
        if case .ended(let end) = login.phase { ending = end }
        return FilesNotice(state, machine: name, cause: login.filesCause, ending: address?.ending ?? ending)
    }

    private func strip(_ notice: FilesNotice) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            OverflowText {
                VStack(alignment: .leading, spacing: 2) {
                    Text(notice.title).font(notice.target == nil && notice.text == nil ? .body : .body.bold())
                    if let target = notice.target { NameLabel(target, color: palette.color(.onSurface)) }
                    if let text = notice.text { Text(address?.display(text) ?? text) }
                }
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(notice.spoken)
                .accessibilityAddTraits(.isStaticText)
                .accessibilityIdentifier("files-error")
            }
            switch notice.action {
            case .reconnect(let label):
                action(label) { model.send(.reconnect) }
                    .keyboardShortcut("r", modifiers: .command)
                    .accessibilityIdentifier("files-reconnect")
            case .retry:
                action("Tentar de novo") { model.send(.retry) }.accessibilityIdentifier("files-retry")
            case .close:
                action("Fechar", perform: close).accessibilityIdentifier("files-end-close")
            case .machines:
                if let address, let connect = address.connect {
                    WideButton(title: address.display(address.title), perform: connect)
                        .buttonStyle(.borderedProminent).foregroundStyle(palette.color(.onPrimary))
                        .accessibilityLabel(address.title + " em Arquivos")
                        .accessibilityIdentifier("files-address").layoutPriority(1)
                    WideButton(title: "Ver máquinas", perform: machines)
                        .buttonStyle(.bordered).accessibilityIdentifier("files-machines").layoutPriority(1)
                } else {
                    WideButton(title: "Ver máquinas", perform: machines)
                        .buttonStyle(.borderedProminent).foregroundStyle(palette.color(.onPrimary))
                        .accessibilityIdentifier("files-machines").layoutPriority(1)
                }
            case nil: EmptyView()
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .layoutPriority(1)
        .background(palette.color(.surfaceContainer))
        .onChange(of: notice.spoken, initial: true) { _, text in AccessibilityNotification.Announcement(text).post() }
    }

    private func action(_ label: String, perform: @escaping () -> Void) -> some View {
        Button(action: perform) {
            Text(label).font(.body.weight(.medium)).frame(minHeight: 44)
                .foregroundStyle(palette.color(.primary))
        }
        .buttonStyle(.borderless)
        .layoutPriority(1)
    }

    private var approvalText: some View {
        VStack(spacing: 8) {
            if login.pageFailed, let address = login.approval?.text {
                Text("Não foi possível abrir a página").font(.headline)
                Text("Abra este endereço em outro aparelho:")
                Text(verbatim: address).font(.body.monospaced()).textSelection(.enabled)
            } else {
                Text("\(name) pede sua aprovação").font(.headline)
                Text("Entre no Tailscale e aprove o acesso. A pasta abre sozinha. Pode levar até 30 minutos.")
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity)
    }

    private var approval: some View {
        VStack(spacing: 8) {
            OverflowText { approvalText }
            WideButton(title: login.pageFailed ? "Tentar abrir" : "Abrir página") { login.openPage() }
                .buttonStyle(.borderedProminent).foregroundStyle(palette.color(.onPrimary))
                .accessibilityIdentifier("approval-open").layoutPriority(1)
            WideButton(title: "Cancelar") { model.send(.cancelWait) }
                .buttonStyle(.bordered).foregroundStyle(palette.color(.primary)).accessibilityIdentifier("files-cancel").layoutPriority(1)
        }
        .multilineTextAlignment(.center).padding(16).frame(maxWidth: 540)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color("Surface"))
    }
}
