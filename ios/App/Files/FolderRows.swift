import FileBrowser
import FileListing
import SwiftUI
import WorkspaceLayout

struct FolderRows: View {
    let model: FilesModel
    let folder: RemotePath
    let palette: WorkspacePalette
    let focus: AccessibilityFocusState<[UInt8]?>.Binding
    let open: (FileRow) -> Void
    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .body) private var standardHeight: CGFloat = 68
    @ScaledMetric(relativeTo: .body) private var iconSize: CGFloat = 20
    @ScaledMetric(relativeTo: .body) private var iconWidth: CGFloat = 26
    @ScaledMetric(relativeTo: .body) private var chevronSize: CGFloat = 12
    /// One height for every row, with room for two lines of name and three of detail at the largest sizes.
    private var height: CGFloat { typeSize.isAccessibilitySize ? standardHeight * 1.7 : standardHeight }
    @State private var position = ScrollPosition()
    @State private var offset = 0

    var body: some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                if model.listing.content == .empty || model.listing.content == .onlyHidden {
                    VStack(spacing: 10) {
                        Image(systemName: "folder").font(.largeTitle).accessibilityHidden(true)
                        Text(model.listing.content == .onlyHidden ? "Só há arquivos ocultos aqui." : "Pasta vazia.")
                            .multilineTextAlignment(.center)
                        if model.listing.content == .onlyHidden {
                            Button { model.send(.toggleHidden) } label: {
                                Text("Mostrar ocultos").font(.body.weight(.medium)).frame(minHeight: 44)
                                    .foregroundStyle(palette.color(.primary))
                            }
                            .buttonStyle(.borderless).disabled(model.state.canReconnect)
                            .accessibilityIdentifier("show-only-hidden")
                        }
                    }.padding(24).frame(maxWidth: .infinity)
                }
                ForEach(Array(model.rows.enumerated()), id: \.offset) { _, row in
                    Button { open(row) } label: {
                        HStack(spacing: 12) {
                            Image(systemName: row.symbol).font(.system(size: iconSize)).foregroundStyle(palette.color(.primary))
                                .frame(width: iconWidth).accessibilityHidden(true)
                            VStack(alignment: .leading, spacing: 3) {
                                NameLabel(row.name.oneLine, lines: typeSize.isAccessibilitySize ? 2 : 1,
                                          color: palette.color(.onSurface))
                                NameLabel(row.detailText(expanded: typeSize.isAccessibilitySize), style: .subheadline,
                                          lines: typeSize.isAccessibilitySize ? 3 : 1,
                                          color: palette.color(.onSurfaceVariant))
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            if row.action == .openFolder {
                                Image(systemName: "chevron.right").font(.system(size: chevronSize, weight: .bold))
                                    .foregroundStyle(palette.color(.onSurfaceVariant)).accessibilityHidden(true)
                            }
                        }
                        .padding(.horizontal, 16).frame(height: height).contentShape(Rectangle())
                        .overlay(alignment: .bottom) {
                            // A bare divider inherits the row HStack's horizontal axis.
                            VStack(spacing: 0) { Divider() }.padding(.leading, iconWidth + 28)
                        }
                    }
                    .buttonStyle(.plain)
                    .hoverEffect(.highlight)
                    .accessibilityLabel(row.spokenLabel)
                    .accessibilityIdentifier("file-row")
                    .accessibilityFocused(focus, equals: row.entry.name)
                }
            }
            // Only the rows. The folder below a notice still scrolls.
            .disabled(!model.canNavigate)
        }
        .accessibilityIdentifier("folder-entries")
        .scrollPosition($position)
        .onScrollGeometryChange(for: Int.self) { g in
            max(0, Int((g.contentOffset.y + g.contentInsets.top).rounded()))
        } action: { _, value in offset = value }
        .onScrollPhaseChange { _, phase in
            if phase == .idle {
                let index = Int(CGFloat(offset) / height)
                model.send(.remember(folder, index: index, offset: offset - Int(CGFloat(index) * height)))
            }
        }
        .task {
            await Task.yield()
            if let saved = model.state.position {
                position.scrollTo(y: CGFloat(saved.index) * height + CGFloat(saved.offset))
            }
        }
        .refreshable {
            guard model.state.phase == .ready else { return }
            await model.perform(.refresh)
        }
    }
}

private extension FileRow {
    var symbol: String {
        switch entry.kind {
        case .folder: "folder"
        case .file: "doc"
        case .link: action == .brokenLink ? "exclamationmark.triangle" : "link"
        }
    }
}

struct FileDetails: View {
    let intent: FileIntent
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    NameLabel(intent.entry.component, style: .title2, face: .bold).accessibilityAddTraits(.isHeader)
                    Text(verbatim: intent.size.map { ReadableSize(bytes: $0).display } ?? "Tamanho desconhecido")
                        .accessibilityIdentifier("file-size")
                    if intent.entry != intent.destination {
                        Text("Destino").font(.headline)
                        NameLabel(intent.destination.text, face: .monospaced)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading).padding(20)
            }
            .background(Color("Surface")).navigationTitle("Arquivo").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Fechar") { dismiss() }.accessibilityIdentifier("dismiss-details")
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}
