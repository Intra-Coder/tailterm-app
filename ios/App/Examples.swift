#if DEBUG
import SwiftUI
import WorkspaceLayout

private struct Example: Identifiable {
    let id: UInt64
    let name: String
    let system: String

    static let machines = [
        Example(id: 1, name: "oficina", system: "Linux"),
        Example(id: 2, name: "estudio", system: "macOS")
    ]

    static func name(_ id: UInt64) -> String {
        machines.first { $0.id == id }?.name ?? "Máquina"
    }
}

struct TerminalExample: View {
    let id: UInt64
    var machineName: String? = nil

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Label("Sessão de exemplo sem conexão", systemImage: "terminal")
                    .font(.subheadline)
                    .foregroundStyle(WorkspacePalette.dark.color(.primary))
                Text(verbatim: "$ ls\nDocumentos  notas.md\n$ ")
                    .font(Font(TerminalStyle.font))
                    .foregroundStyle(Color(red: 196/255, green: 201/255, blue: 210/255))
                    .accessibilityIdentifier("prompt")
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(8)
        }
        .background(WorkspacePalette.dark.color(.surface).ignoresSafeArea())
        .toolbarBackground(WorkspacePalette.dark.color(.surface), for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
        .toolbarColorScheme(.dark, for: .navigationBar)
        .tint(WorkspacePalette.dark.color(.primary))
        .navigationTitle(machineName ?? Example.name(id))
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct FileExamples: View {
    @Environment(\.colorScheme) private var scheme
    let id: UInt64

    var body: some View {
        let palette: WorkspacePalette = scheme == .dark ? .dark : .light
        List {
            Section {
                Label("Documentos", systemImage: "folder")
                Label("notas.md", systemImage: "doc.text")
                    .accessibilityIdentifier("file-entry")
            } header: {
                Text("\(Example.name(id)) · Exemplo sem conexão")
                    .foregroundStyle(palette.color(.onSurfaceVariant))
            }
        }
        .scrollContentBackground(.hidden)
        .background(Color("Surface"))
        .navigationTitle("Arquivos")
        .navigationBarTitleDisplayMode(.inline)
    }
}
#endif
