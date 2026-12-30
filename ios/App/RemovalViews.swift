import Machines
import SwiftUI
import WorkspaceLayout

/// "Também na sua lista manual", in Options. `MachineRemoval` decides when it is there.
struct UnmarkSection: View {
    let state: MachineRemoval.Unmarking
    var working = false
    let row: MachineRemoval.Row
    let name: String
    let perform: () -> Void
    @Environment(\.colorScheme) private var scheme
    @AccessibilityFocusState private var onNotice: Bool
    private var palette: WorkspacePalette { scheme == .dark ? .dark : .light }

    var body: some View {
        Section {
            if let failure = RemovalText.unmarkFailure(state, name) {
                Text(failure.title).font(.headline)
                    .accessibilityAddTraits(.isHeader).accessibilityFocused($onNotice)
                    .accessibilityIdentifier("unmark-failure")
                    .onAppear { onNotice = true }
                Text(verbatim: MachineText.breaking(failure.text)).accessibilityLabel(failure.text)
            }
            Button(action: perform) {
                HStack {
                    Text(RemovalText.unmarkFailure(state, name) == nil ? RemovalText.unmark : RemovalText.retry)
                    if working { ProgressView() }
                }.frame(minHeight: 44)
            }
            .disabled(working)
            .accessibilityIdentifier("unmark")
        } header: {
            Text(RemovalText.unmarkSection).foregroundStyle(palette.color(.onSurfaceVariant))
        } footer: {
            // Once it may have gone, what would happen is no longer the question.
            if state != .unconfirmed {
                Text(RemovalText.effect(row)).foregroundStyle(palette.color(.onSurfaceVariant))
                    .accessibilityIdentifier("unmark-effect")
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .onChange(of: working) { if !working && state != .idle { onNotice = true } }
    }
}

/// The last section of Options.
struct RemoveSection: View {
    let offer: MachineRemoval.Offer
    let name: String
    let focus: AccessibilityFocusState<Bool>.Binding
    let perform: () -> Void
    @Environment(\.colorScheme) private var scheme
    private var palette: WorkspacePalette { scheme == .dark ? .dark : .light }

    var body: some View {
        switch offer {
        case .no: EmptyView()
        case .blocked:
            Section {
                Text(verbatim: MachineText.breaking(RemovalText.blocked(name))).accessibilityLabel(RemovalText.blocked(name))
                    .accessibilityIdentifier("remove-blocked")
            }
                .fixedSize(horizontal: false, vertical: true)
        case .remove:
            Section {
                Button(role: .destructive, action: perform) { Text(RemovalText.open).frame(minHeight: 44) }
                    .accessibilityFocused(focus).accessibilityIdentifier("remove")
            } footer: {
                Text(RemovalText.consequence).foregroundStyle(palette.color(.onSurfaceVariant))
            }
            .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// One sheet from the question to whatever became of it. It has no text of its own.
struct RemovalSheet: View {
    let sheet: RemovalText.Sheet
    let revision: Int
    let working: Bool
    /// With the revision that the person sees.
    let perform: (RemovalText.Sheet.Action, Int) -> Void
    @State private var appeared = false
    /// The revision that has been still for half a second. A touch meant for the text before does not count.
    @State private var still: Int?
    @Environment(\.colorScheme) private var scheme
    private var palette: WorkspacePalette { scheme == .dark ? .dark : .light }
    private struct Shown: Equatable { let appeared: Bool; let revision: Int }

    var body: some View {
        DecisionSheet(title: sheet.title, machine: sheet.place, notice: sheet.notice, revision: revision,
                      escape: { if !working { perform(.close, revision) } }, appeared: { appeared = true }) {
            ForEach(sheet.paragraphs, id: \.self) { Text(verbatim: MachineText.breaking($0)).accessibilityLabel($0) }
            if !sheet.losses.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text(RemovalText.losses)
                    ForEach(sheet.losses, id: \.self) { Text(verbatim: "• " + $0).accessibilityLabel($0) }
                }
            }
            if let sessions = sheet.sessions { Text(sessions) }
            if let stays = sheet.stays {
                VStack(alignment: .leading, spacing: 8) {
                    Text(RemovalText.staysHere).font(.headline).accessibilityAddTraits(.isHeader)
                    Text(verbatim: MachineText.breaking(stays)).accessibilityLabel(stays)
                }
            }
        } safe: {
            if working { ProgressView().frame(minHeight: 44) }
            ForEach(sheet.actions.filter(\.isSafe), id: \.self, content: button)
        } action: {
            ForEach(sheet.actions.filter { !$0.isSafe }, id: \.self, content: button)
        }
        .task(id: Shown(appeared: appeared, revision: revision)) {
            guard appeared, (try? await Task.sleep(for: .milliseconds(500))) != nil else { return }
            still = revision
        }
    }

    /// Nothing here answers Enter, and just the safe one answers Esc.
    @ViewBuilder private func button(_ action: RemovalText.Sheet.Action) -> some View {
        let title = RemovalText.label(action)
        switch action {
        case .cancel, .close:
            WideButton(title: title) { perform(action, revision) }
                .keyboardShortcut(.cancelAction).disabled(working).accessibilityIdentifier("removal-close")
        case .remove:
            WideButton(title: title) { if still == revision { perform(action, revision) } }
                .tint(palette.color(.error)).disabled(working).accessibilityIdentifier("removal-remove")
        case .retry, .finish:
            WideButton(title: title) { if still == revision { perform(action, revision) } }
                .disabled(working).accessibilityIdentifier("removal-again")
        case .openSeeds:
            WideButton(title: title) { perform(action, revision) }.accessibilityIdentifier("removal-seeds")
        }
    }
}

extension MachineServices {
    @MainActor func removal(of id: MachineID) -> MachineRemoval {
        let device = files.device, trust = trust
        return MachineRemoval(id, list: list, drafts: { await RemovalDrafts.read($0, device: device, trust: trust) },
                              sessions: { ConnectionScenes.shared.sessions(on: id) })
    }

    @MainActor func canRemove(_ machine: Machine) async -> Bool {
        guard let id = machine.id else { return false }
        let removal = removal(of: id)
        await removal.refresh()
        return removal.canRemove
    }
}
