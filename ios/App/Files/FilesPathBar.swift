import FileBrowser
import FileListing
import SwiftUI
import UIKit
import WorkspaceLayout

struct FilesPathBar: View {
    @Bindable var model: FilesModel
    let palette: WorkspacePalette
    @ScaledMetric(relativeTo: .body) private var lineHeight: CGFloat = 24
    @Environment(\.isEnabled) private var enabled
    /// Faded, except for the name of the open folder, which still says where the owner is.
    private var fade: Double { enabled ? 1 : PathIcon.faded }
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let field = model.state.field {
                HStack(spacing: 0) {
                    if model.canNavigate {
                        action("Cancelar edição do caminho", "xmark", "dismiss-path") { model.send(.dismissPath) }
                        PathEditor(input: $model.input, jump: jump)
                            .frame(maxWidth: .infinity).frame(height: lineHeight + PathInput.handles)
                            .background {
                                // Drawn here, the border cannot cut a selection handle.
                                let shape = RoundedRectangle(cornerRadius: 8)
                                shape.fill(palette.color(.surfaceContainerLowest))
                                shape.strokeBorder(palette.color(.outline), lineWidth: 1)
                            }
                        action("Ir para o caminho", "arrow.right.circle.fill", "jump", jump)
                            .disabled(isBlank)
                    } else {
                        // Keep the submitted path for Back without disabling a
                        // live first responder while UIKit is committing Return.
                        Text(verbatim: FileLabel(Array(model.input.utf8)).oneLine).font(.body.monospaced())
                            .lineLimit(1).truncationMode(.middle)
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                            .padding(.horizontal, 10)
                            .foregroundStyle(palette.color(.onSurfaceVariant))
                            .accessibilityIdentifier("inactive-path")
                    }
                }
                if let error = field.error {
                    Text(verbatim: error.reason).font(.subheadline)
                        .foregroundStyle(palette.color(.error)).padding(.horizontal).padding(.bottom, 8)
                        .accessibilityIdentifier("path-error")
                        .onChange(of: error, initial: true) { _, value in
                            AccessibilityNotification.Announcement(value.reason).post()
                        }
                }
            } else {
                HStack(spacing: 0) {
                    ScrollView(.horizontal) {
                        HStack(spacing: 0) {
                            ForEach(model.state.trail, id: \.self) { path in
                                let current = path == model.state.folder
                                let root = path.bytes == [47]
                                if !root {
                                    Image(systemName: "chevron.right").font(.caption2)
                                        .foregroundStyle(palette.color(.onSurfaceVariant)).opacity(fade).accessibilityHidden(true)
                                }
                                Button { model.send(.crumb(path)) } label: {
                                    Text(verbatim: path.component)
                                        .font(current ? .body.bold() : .body).lineLimit(1)
                                        .foregroundStyle(palette.color(!enabled ? .onSurfaceVariant : current ? .onSurface : .primary))
                                        .opacity(current ? 1 : fade)
                                        .padding(.horizontal, 10).frame(minWidth: 44, minHeight: 44)
                                        .contentShape(Rectangle())
                                }
                                .keyboardShortcut(shortcut(for: path))
                                .accessibilityLabel((root ? "Pasta raiz" : path.component) + (current ? ", pasta atual" : ""))
                                .accessibilityHint(current ? "Recarregar" : "Abrir pasta")
                                .accessibilityIdentifier(current ? "current-folder" : "ancestor")
                            }
                        }
                    }
                    .defaultScrollAnchor(.trailing, for: .initialOffset)
                    .scrollIndicators(.hidden)
                    .id(model.state.folder)
                    action("Editar caminho", "pencil", "edit-path") { model.send(.editPath) }
                }
            }
        }
        .padding(.horizontal, 6).padding(.vertical, 3)
    }

    private func shortcut(for path: RemotePath) -> KeyboardShortcut? {
        guard model.state.phase == .ready else { return nil }
        if path == model.state.folder { return KeyboardShortcut("r", modifiers: .command) }
        if path == model.state.trail.dropLast().last { return KeyboardShortcut(.upArrow, modifiers: .command) }
        return nil
    }

    private var isBlank: Bool { model.input.allSatisfy(\.isWhitespace) }
    private func jump() {
        guard !isBlank else { return }
        model.send(.jump(model.input))
    }

    private func action(_ label: String, _ symbol: String, _ id: String, _ perform: @escaping () -> Void) -> some View {
        Button(action: perform) {
            PathIcon(symbol: symbol, palette: palette)
                .frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
        }.accessibilityLabel(label).accessibilityIdentifier(id)
    }
}

/// Inside its button, so that it also fades when only that button is disabled.
private struct PathIcon: View {
    static let faded = 0.5
    let symbol: String
    let palette: WorkspacePalette
    @ScaledMetric(relativeTo: .body) private var size: CGFloat = 18
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        Image(systemName: symbol).font(.system(size: size))
            .foregroundStyle(palette.color(enabled ? .primary : .onSurfaceVariant))
            .opacity(enabled ? 1 : Self.faded)
    }
}

/// Select after the input is attached and UIKit has installed its insertion
/// point. A SwiftUI task can run before focus is committed when reopening.
final class PathInput: UITextField, UITextFieldDelegate {
    /// Room for both handles, which extend beyond the line above and below, at any text size.
    static let handles: CGFloat = 32
    var changed: ((String) -> Void)?
    var jump: (() -> Void)?

    override func didMoveToWindow() {
        super.didMoveToWindow()
        guard window != nil else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, window != nil, becomeFirstResponder() else { return }
            selectedTextRange = textRange(from: beginningOfDocument, to: endOfDocument)
        }
    }

    override func textRect(forBounds bounds: CGRect) -> CGRect { bounds.insetBy(dx: 10, dy: 0) }
    override func editingRect(forBounds bounds: CGRect) -> CGRect { textRect(forBounds: bounds) }
    override func placeholderRect(forBounds bounds: CGRect) -> CGRect { textRect(forBounds: bounds) }

    @objc func updateInput() { changed?(text ?? "") }

    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        guard let text, !text.allSatisfy(\.isWhitespace) else { return false }
        resignFirstResponder()
        jump?()
        return false
    }
}

private struct PathEditor: UIViewRepresentable {
    @Binding var input: String
    let jump: () -> Void

    func makeUIView(context: Context) -> PathInput {
        let field = PathInput()
        field.placeholder = "Caminho"
        field.accessibilityLabel = "Caminho"
        field.accessibilityIdentifier = "files-path"
        field.borderStyle = .none
        field.font = UIFontMetrics.default.scaledFont(for: .monospacedSystemFont(ofSize: 17, weight: .regular))
        field.adjustsFontForContentSizeCategory = true
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        field.keyboardType = .URL
        field.autocapitalizationType = .none
        field.autocorrectionType = .no
        field.smartDashesType = .no
        field.smartQuotesType = .no
        field.returnKeyType = .go
        field.delegate = field
        field.addTarget(field, action: #selector(PathInput.updateInput), for: .editingChanged)
        return field
    }

    func updateUIView(_ field: PathInput, context: Context) {
        if field.text != input { field.text = input }
        field.changed = { input = $0 }
        field.jump = jump
    }
}
