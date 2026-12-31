import KeySettings
import Machines
import SwiftUI
import UIKit
import WorkspaceLayout

struct PreferenceSheet: View {
    let destination: PreferencePage
    let services: MachineServices
    let window: MachinesWindow
    @Environment(\.dismiss) private var dismiss
    @State private var path: [Setting] = []
    @State private var keysDamaged = false
    private enum Setting { case seeds, keys }

    /// The callback of the sheet's buttons. The revision is the one the button displayed.
    @MainActor @discardableResult
    static func performRemoval(_ action: RemovalText.Sheet.Action, seen: Int, removal: MachineRemoval,
                               openSeeds: @MainActor () -> Void,
                               beforeRemoval: @escaping @MainActor () async -> Void = {}) -> Task<Void, Never>? {
        switch action {
        case .cancel, .close:
            removal.close()
        case .openSeeds:
            openSeeds()
            removal.close()
        case .remove, .retry, .finish:
            return Task {
                await beforeRemoval()
                await removal.remove(seen)
            }
        }
        return nil
    }

    var body: some View {
        NavigationStack(path: $path) {
            switch destination {
            case .settings, .seeds:
                List {
                    Button { path.append(.seeds) } label: {
                        Label("Máquinas de consulta", systemImage: "list.number").frame(minHeight: 44)
                    }.accessibilityIdentifier("edit-seeds")
                    Button { path.append(.keys) } label: {
                        Label("Teclas extras", systemImage: "keyboard").frame(minHeight: 44)
                    }.accessibilityIdentifier("edit-keys")
                    if keysDamaged { Text("Não foi possível ler suas teclas. O padrão está em uso.") }
                }
                .navigationTitle("Ajustes")
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Fechar") { dismiss() }.keyboardShortcut(.cancelAction)
                    }
                }
                .navigationDestination(for: Setting.self) { setting in
                    PreferenceEditor(kind: setting == .keys ? .keys : .seeds,
                                     services: services, window: window, close: { dismiss() })
                }
                .task { keysDamaged = (try? await services.keys.load().damaged) == true }
            case .add:
                PreferenceEditor(kind: .add, services: services, window: window, close: { dismiss() })
            case .options(let machine):
                PreferenceEditor(kind: .options(machine), services: services, window: window, close: { dismiss() },
                                 openSeeds: { path = [.seeds] })
                    // Removing a Machine that is also a Seed goes there first, and comes back to it.
                    .navigationDestination(for: Setting.self) { _ in
                        PreferenceEditor(kind: .seeds, services: services, window: window, close: { path = [] })
                    }
            case .configure:
                PreferenceEditor(kind: .seeds, services: services, window: window, close: { dismiss() }, root: true)
            }
        }
        .onAppear { if case .seeds = destination { path = [.seeds] } }
        .presentationSizing(.form)
    }
}

private struct PreferenceEditor: View {
    enum Kind {
        case add, options(Machine), seeds, keys
        var title: String {
            switch self {
            case .add: "Adicionar máquina"
            case .options(let machine): "Opções de " + machine.name
            case .seeds: "Máquinas de consulta"
            case .keys: "Teclas extras"
            }
        }
        var nested: Bool {
            switch self {
            case .seeds, .keys: true
            default: false
            }
        }
        var machine: Machine? { if case .options(let machine) = self { machine } else { nil } }
        /// nil for the added Machines, which the storage of the device keeps.
        var file: PreferenceFiles.File? {
            switch self {
            case .add: nil
            case .seeds: .seeds
            case .options: .options
            case .keys: .keys
            }
        }
    }

    let kind: Kind
    let services: MachineServices
    let window: MachinesWindow
    let close: () -> Void
    var openSeeds: () -> Void = {}
    /// The Seeds as the whole sheet: there is no page of Ajustes to go back to.
    var root = false
    @Environment(\.dismiss) private var back
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dynamicTypeSize) private var type
    @Environment(\.horizontalSizeClass) private var width
    @FocusState private var field: Bool
    @FocusState private var loginField: Bool
    @State private var invalidLogin: String?
    @State private var loginAttempt = 0
    @AccessibilityFocusState private var onHomonyms: Bool
    @AccessibilityFocusState private var warned: Bool
    @State private var alerts = Alerts()
    @State private var adding = AddMachine()
    @State private var options: OptionsDraft?
    @State private var removal: MachineRemoval?
    @State private var removalText: RemovalText.Sheet?
    @State private var goesToSeeds = false
    @AccessibilityFocusState private var onRemove: Bool
    @State private var seeds: SeedDraft?
    @State private var keys = KeyPreferences.Selection()
    @State private var originalPhysical = false
    @State private var ready = false
    @State private var loading = true
    @State private var damage: PreferenceFiles.Damage?
    @State private var saving = false
    @State private var returning: Task<Void, Never>?
    @State private var feedback = PreferenceFiles.SaveFeedback()
    @State private var invalid: String?
    @State private var validationAttempt = 0
    @State private var homonymAttempt = 0
    @State private var discard = false
    /// Asking because Tirar took the row out, and not because of Cancelar.
    @State private var rowLeft = false
    /// Kept while the alert leaves the screen.
    @State private var conflict = EditingText.listConflict
    /// Removed in another window, with nothing left here to edit.
    @State private var gone = false
    @State private var replace = false
    #if DEBUG
    @State private var headingHeight: CGFloat = 0
    #endif
    private var saveIdentifier: String {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-large-sample") {
            return "save-heading-\(Int(headingHeight))"
        }
        #endif
        return "save"
    }

    private var titleInForm: Bool {
        if type.isAccessibilitySize { return true }
        switch kind {
        case .options: return true
        case .seeds, .add: return width == .compact
        case .keys: return false
        }
    }

    private var dirty: Bool {
        adding.losesText || options?.isDirty == true || seeds?.isDirty == true ||
            keys.editor.hasChanges || keys.physical != originalPhysical
    }
    private var palette: WorkspacePalette { scheme == .dark ? .dark : .light }

    var body: some View {
        ScrollViewReader { reader in
            editor
                .onChange(of: ready) {
                    if ready, type.isAccessibilitySize, kind.file != .keys {
                        // The enlarged title and address can put the field
                        // beyond the form's first set of materialized rows.
                        reader.scrollTo("initial-field", anchor: .center)
                    }
                }
                .onChange(of: validationAttempt) {
                    reader.scrollTo("validation", anchor: .bottom)
                }
                .task(id: loginAttempt) {
                    guard loginAttempt > 0 else { return }
                    // The field is below the list, and its row may not exist yet. It can only
                    // take the focus once the scroll has made it.
                    loginField = false
                    reader.scrollTo("login-field", anchor: .center)
                    try? await Task.sleep(for: .milliseconds(100))
                    guard !Task.isCancelled else { return }
                    loginField = true
                    // The message is below the field. It is brought up once the keyboard is in place.
                    try? await Task.sleep(for: .milliseconds(400))
                    guard !Task.isCancelled else { return }
                    reader.scrollTo("validation", anchor: .bottom)
                }
                .task(id: adding.failures) {
                    guard adding.failure != nil else { return }
                    warned = false
                    // Until then the alert has the focus, and gives it back as it closes.
                    await alerts.closed()
                    guard !Task.isCancelled else { return }
                    reader.scrollTo("add-warning", anchor: .top)
                    // The row may exist only after the scroll.
                    try? await Task.sleep(for: .milliseconds(100))
                    guard !Task.isCancelled else { return }
                    warned = true
                }
                .onChange(of: adding.completedMessage) {
                    guard let message = adding.completedMessage else { return }
                    reader.scrollTo("add-warning", anchor: .top)
                    warned = true
                    AccessibilityNotification.Announcement(message).post()
                }
                .onChange(of: homonymAttempt) {
                    reader.scrollTo("homonyms", anchor: .top)
                    onHomonyms = true
                }
        }
        .onAppear(perform: follow)
        // The row below is only known while this one is there.
        .onChange(of: window.state) { follow() }
        .onChange(of: removal?.outcome) { _, outcome in if let outcome { finish(outcome) } }
        .onChange(of: removalNow) { _, now in if let now { removalText = now } }
        .sheet(isPresented: Binding(get: { removal?.shown != nil }, set: { if !$0 { removal?.close() } }),
               onDismiss: closedRemoval) {
            // The last text stays while the sheet leaves.
            if let removal, let text = removalNow ?? removalText {
                RemovalSheet(sheet: text, revision: removal.revision, working: removal.working) { action, seen in
                    PreferenceSheet.performRemoval(action, seen: seen, removal: removal, openSeeds: { goesToSeeds = true })
                }
                .environment(\.dynamicTypeSize, type)
            }
        }
    }

    private var editor: some View {
        Form {
            if titleInForm {
                Text(kind.title)
                    .font(.title2.bold()).accessibilityAddTraits(.isHeader)
                    .fixedSize(horizontal: false, vertical: true)
                    #if DEBUG
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                        // Keep the measurement if the focused field scrolls the title out of the form.
                        if height > 0 { headingHeight = height }
                    }
                    #endif
                    .listRowBackground(Color.clear)
                if case .options(let machine) = kind { identity(MachineText(machine, among: window.names(open: nil))) }
            }
            if loading { ProgressView() }
            else if gone { EmptyView() }
            else if !ready { loadError }
            else {
                if feedback.failed { warning(saveError) }
                if let title = adding.completedMessage ?? adding.failure?.title { addStatus(title) }
                if let question = adding.homonyms { homonyms(question) }
                if damage != nil {
                    Text(kind.file == .options ? "As opções ilegíveis só serão substituídas quando você salvar." :
                            "A lista ilegível só será substituída quando você salvar.")
                }
                switch kind {
                case .add: addForm
                case .options(let machine):
                    if let options = Binding($options) { optionsForm(machine, options) }
                case .seeds:
                    if let seeds = Binding($seeds) { seedsForm(seeds) }
                case .keys: KeyRows(selection: $keys)
                }
            }
        }
        #if TAILTERMTEST && targetEnvironment(simulator)
        .accessibilityIdentifier("sample-preference-form")
        #endif
        .environment(\.editMode, .constant(kind.nested ? .active : .inactive))
        .scrollDismissesKeyboard(.interactively)
        .disabled(saving)
        .interactiveDismissDisabled(saving || dirty)
        .navigationTitle(titleInForm ? "" : kind.title)
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(kind.nested && (dirty || saving))
        .toolbar {
            if !kind.nested || root || dirty || saving {
                ToolbarItem(placement: .cancellationAction) {
                    Button(kind.nested ? "Voltar" : "Cancelar") { leave() }
                        .keyboardShortcut(.cancelAction).disabled(saving)
                        .accessibilityIdentifier("leave")
                }
            }
            if ready {
                ToolbarItem(placement: .confirmationAction) {
                    if saving { ProgressView() }
                    else {
                        Button("Salvar") { submit() }
                            .keyboardShortcut("s").accessibilityIdentifier(saveIdentifier)
                    }
                }
            }
        }
        .task { if !ready { await load() } }
        .task { if case .add = kind { await adding.follow(services.list) } }
        .alert(RemovalText.discard, isPresented: $discard) {
            Button("Continuar editando", role: .cancel) {}
            Button("Descartar", role: .destructive) { back() }
        } message: { Text(RemovalText.discarding(left: rowLeft ? spokenName : nil)) }
        .alert(replacementTitle, isPresented: $replace) {
            Button("Cancelar", role: .cancel) {}
            Button("Substituir", role: .destructive) { save() }
        } message: { Text(replacementMessage) }
        .alert("Substituir a lista ilegível?", isPresented: Bindable(adding.question).asking,
               presenting: adding.question.subject) { _ in
            Button("Cancelar", role: .cancel) { adding.question.reply(false) }
            Button("Substituir", role: .destructive) { adding.question.reply(true) }
        } message: {
            Text("O Tailterm não consegue mais ler as máquinas que você tinha adicionado. A nova lista começa com \($0).")
        }
        .background { AlertProbe(alerts: alerts) }
        .onAppear { adding.question.enter() }
        .onDisappear {
            adding.question.leave()
            returning?.cancel()
        }
        .alert(conflict.title, isPresented: Binding(get: { feedback.change != nil }, set: { if !$0 { feedback.change = nil } }),
               presenting: feedback.change == nil ? nil : conflict) { conflict in
            ForEach(conflict.actions, id: \.self) { action in
                Button(EditingText.label(action, of: conflict), role: action == .open ? .destructive : .cancel) {
                    switch action {
                    case .keep: break
                    case .open:
                        Task {
                            #if DEBUG
                            if case .options = kind { await services.simulateRemovalBeforeReadingOptions() }
                            #endif
                            await load()
                        }
                    // The row is gone too, and the focus goes to the next one.
                    case .close: window.leave(saying: nil)
                    }
                }
            }
        } message: { Text($0.text) }
    }

    /// For {máquina} in a sentence. nil away from Options.
    private var spokenName: String? {
        kind.machine.map { MachineText($0, among: window.names(open: nil)).spoken }
    }

    private func show(_ next: PreferenceFiles.SaveFeedback) {
        if let change = next.change {
            conflict = spokenName.map { change == .removed ? EditingText.removed($0) : EditingText.optionsConflict }
                ?? EditingText.listConflict
        }
        feedback = next
    }

    private func leave() {
        guard !saving else { return }
        rowLeft = false
        if dirty { discard = true } else { back() }
    }

    private var loadError: some View {
        Section {
            switch kind {
            case .options: Text("Não foi possível carregar as opções.")
            case .seeds: Text("Não foi possível ler as máquinas de consulta")
            case .add: EmptyView()
            case .keys: Text("Não foi possível ler suas teclas.")
            }
            Button("Tentar de novo") { Task { await load() } }
            if damage != nil {
                Button(kind.file == .options ? "Criar novas opções" : "Criar nova lista") {
                    Task { await load(recover: true) }
                }
            }
        }
    }

    private func load(recover: Bool = false) async {
        loading = true
        ready = false
        feedback = .init()
        invalid = nil
        invalidLogin = nil
        if !recover {
            damage = nil
            adding.entry = ""
            // A focused field can still read its unwrapped binding while the
            // old form leaves the hierarchy. Keep a draft until the next read.
            options?.discard()
            seeds?.discard()
        }
        do {
            switch kind {
            case .add: break
            case .options(let machine):
                guard let id = machine.id else { throw StorageFailure.load }
                if let damage {
                    options = try await damage.editOptions(id, in: services.list)
                } else { options = try await services.list.editOptions(for: id) }
                if removal == nil { removal = services.removal(of: id) }
                await removal?.refresh()
            case .seeds:
                if let damage { seeds = try damage.emptySeeds }
                else { seeds = try await services.list.editSeeds() }
            case .keys:
                keys = try await services.keys.load()
                originalPhysical = keys.physical
            }
            // Mount the form and its scroll targets before requesting focus.
            loading = false
            ready = true
            await Task.yield()
            field = kind.file != .keys
        } catch StorageFailure.removed {
            // It left while the first alert was open. Behind this one there is nothing to edit.
            (loading, gone) = (false, true)
            // The first alert has to leave the screen before.
            await alerts.closed()
            show(.init(change: .removed))
        } catch {
            let files = services.files
            if let file = kind.file { damage = try? await files.device.apart { try files.damaged(file) } } else { damage = nil }
            loading = false
        }
    }

    private var addForm: some View {
        Section {
            Text("Nome na tailnet ou endereço 100.x").font(.headline)
            TextField(type.isAccessibilitySize ? "Nome" : "Nome ou endereço", text: Bindable(adding).entry)
                .accessibilityLabel("Nome ou endereço")
                .accessibilityIdentifier("manual-address").focused($field)
                .textInputAutocapitalization(.never).autocorrectionDisabled()
                .onChange(of: adding.entry) { invalid = nil }
                .onSubmit { submit() }
                .id("initial-field")
            if let invalid { validation(invalid, id: "invalid-address") }
        } footer: {
            let user = services.defaultUser(window.state?.login)
            Text(user.map { "Para uma máquina que nenhuma máquina de consulta lista. Entra como \($0), sem senha nem chave." }
                    ?? "Adicione uma máquina pelo nome ou endereço. Para entrar, informe o usuário nas opções da máquina.")
                .font(.subheadline).foregroundStyle(palette.color(.onSurfaceVariant))
        }
    }

    @ViewBuilder private func identity(_ text: MachineText) -> some View {
        if let name = text.fullName { copying(name, hint: "Copiar o nome completo").accessibilityIdentifier("machine-identity") }
        else {
            VStack(alignment: .leading, spacing: 6) {
                MachineIdentity(text: text.identity)
                if let note = text.separateEntry { Text(note).font(.subheadline).fixedSize(horizontal: false, vertical: true) }
            }
        }
    }

    private func copying(_ text: String, hint: String) -> some View {
        Button {
            UIPasteboard.general.setItems([["public.utf8-plain-text": text]], options: [.localOnly: true])
            AccessibilityNotification.Announcement("Copiado").post()
        } label: {
            Label { Text(verbatim: MachineText.breaking(text)).fixedSize(horizontal: false, vertical: true) }
                icon: { Image(systemName: "doc.on.doc") }
                .frame(minHeight: 44)
        }
        .accessibilityLabel(text).accessibilityHint(hint)
    }

    @ViewBuilder private func addressSection(_ machine: Machine) -> some View {
        // Without an address it would repeat the name under the title.
        if machine.shownAddress != machine.magicDNSName {
            Section { copying(machine.shownAddress, hint: "Copiar endereço") }
                header: { Text("Endereço na tailnet").foregroundStyle(palette.color(.onSurfaceVariant)) }
        }
    }

    @ViewBuilder private func optionsForm(_ machine: Machine, _ draft: Binding<OptionsDraft>) -> some View {
        if !type.isAccessibilitySize { addressSection(machine) }
        Section {
            if type.isAccessibilitySize { Text("Usuário de login").font(.headline) }
            TextField(type.isAccessibilitySize ? "Usuário" : "Usuário de login", text: draft.loginUser)
                .accessibilityLabel("Usuário de login")
                .textInputAutocapitalization(.never).autocorrectionDisabled()
                .accessibilityIdentifier("login-user").focused($field)
                .submitLabel(.done).onSubmit { if window.asksLogin(of: machine) { submit() } else { field = false } }
                .onChange(of: draft.wrappedValue.loginUser) { invalid = nil }
                .id("initial-field")
            if let invalid { validation(invalid, id: "invalid-user") }
        } footer: {
            let shown = services.defaultUser(window.state?.login, for: machine) ?? ""
            Text(requiredUser(machine) == nil ? "Deixe em branco para usar o padrão: \(shown)"
                    : "Informe o usuário de login para conectar a esta máquina.")
                .foregroundStyle(palette.color(.onSurfaceVariant))
        }
        if type.isAccessibilitySize { addressSection(machine) }
        Section {
            Toggle("Iniciar tmux automaticamente", isOn: draft.autoTmux)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("tmux")
        } footer: {
            VStack(alignment: .leading, spacing: 6) {
                Text("Ao conectar e ao reconectar, entra na sessão tmux “mobile” da máquina, criando-a se ainda não existir.")
                Text("Vale a partir da próxima sessão.")
            }.foregroundStyle(palette.color(.onSurfaceVariant))
        }
        if let removal {
            let text = MachineText(removal.machine, among: window.names(open: nil))
            if removal.offersUnmark { UnmarkSection(state: removal.unmarking, working: removal.isUnmarking, row: removal.row, name: text.spoken) { unmark(removal) } }
            RemoveSection(offer: removal.offer, name: text.spoken, focus: $onRemove) {
                field = false
                Task { await removal.open() }
            }
        }
    }

    /// Why Options cannot be saved without a user. nil when the field may stay empty.
    private func requiredUser(_ machine: Machine) -> String? {
        window.asksLogin(of: machine) || services.defaultUser(window.state?.login, for: machine) == nil
            ? "Informe o usuário de login." : nil
    }

    // MARK: Tirar da lista manual and Remover

    private func follow() {
        if let id = kind.machine?.id { window.mayLeave(id) }
        if let removal { Task { await removal.refresh() } }
    }

    private func unmark(_ removal: MachineRemoval) {
        field = false
        Task { await removal.unmark() }
    }

    private func finish(_ outcome: MachineRemoval.Outcome) {
        switch outcome {
        case .unmarked(let left):
            switch RemovalText.afterUnmark(rowLeft: left, editing: dirty) {
            case .leave: window.leave(saying: RemovalText.unmarked)
            case .announce: AccessibilityNotification.Announcement(RemovalText.unmarked).post()
            case .ask: (rowLeft, discard) = (true, true)
            }
        case .removed:
            window.leave(saying: removal.map { RemovalText.removed($0.machine.name) })
        case .gone: Task { await takenOut() }
        }
    }

    /// Another window took the Machine out, with the sheet of Remover open here.
    private func takenOut() async {
        guard let removal else { return }
        let next = await removal.afterGone(editing: dirty)
        if next == .leave { return window.leave(saying: spokenName.map(EditingText.left)) }
        // Nothing can ask before that sheet has gone.
        await alerts.closed()
        if next == .removed { show(.init(change: .removed)) } else { (rowLeft, discard) = (true, true) }
    }

    private var removalNow: RemovalText.Sheet? {
        guard let removal, let shown = removal.shown else { return nil }
        return RemovalText.sheet(removal.step, shown, changed: removal.changed, failedAgain: removal.failedAgain,
                                 repeated: window.names(open: nil)?.isRepeated(removal.machine) ?? false, now: Date())
    }

    private func closedRemoval() {
        if goesToSeeds {
            goesToSeeds = false
            openSeeds()
        } else if removal?.outcome == nil {
            onRemove = true
            Task {
                guard let removal, let draft = options, damage == nil else { return }
                let now = await removal.reread(draft)
                // Typed meanwhile, or saving: that one stays.
                if options?.isDirty == false && !saving { options = now }
            }
        }
    }

    @ViewBuilder private func seedsForm(_ draft: Binding<SeedDraft>) -> some View {
        Section {
            fieldLabel(EditingText.seedField)
            TextField(EditingText.seedExample, text: draft.input)
                .accessibilityLabel(EditingText.seedField)
                .textInputAutocapitalization(.never).autocorrectionDisabled()
                .accessibilityIdentifier("seed-name").focused($field)
                .onChange(of: draft.wrappedValue.input) { invalid = nil }
                .onSubmit { addSeed() }
                .id("initial-field")
            if let reason = invalid ?? seedReason { validation(reason, id: "seed-error") }
            Button("Adicionar") { addSeed() }.disabled(draft.wrappedValue.validation != .valid)
        } footer: {
            Text("Uma máquina de consulta informa ao Tailterm as máquinas da sua tailnet; ele pergunta na ordem abaixo até uma responder.")
                .foregroundStyle(palette.color(.onSurfaceVariant))
        }
        let names = draft.wrappedValue.names
        Section {
            if names.isEmpty { Text("Nenhuma máquina de consulta configurada.") }
            ForEach(Array(names.enumerated()), id: \.element) { index, name in
                let layout = type.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout())
                layout {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("\(index + 1). \(name)")
                        if !SeedDraft.canAsk(name) {
                            Text(EditingText.silentSeed).font(.subheadline).foregroundStyle(palette.color(.error))
                                .fixedSize(horizontal: false, vertical: true)
                                .accessibilityIdentifier("silent-seed")
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                    Button(role: .destructive) { seeds?.remove(at: index) } label: {
                        Image(systemName: "minus.circle").frame(width: 44, height: 44)
                    }.buttonStyle(.borderless).accessibilityLabel("Remover \(name)")
                    MoveMenu(name: name, id: "seed-\(index)", index: index, count: names.count) {
                        seeds?.move(from: index, to: $0)
                    }
                }
            }
            .onMove { from, to in
                if let index = from.first { seeds?.move(from: index, to: to > index ? to - 1 : to) }
            }
        }
        seedLogin(draft)
    }

    private func seedLogin(_ draft: Binding<SeedDraft>) -> some View {
        Section {
            fieldLabel(EditingText.seedLogin)
            TextField("Usuário", text: draft.loginUser)
                .accessibilityLabel(EditingText.seedLogin)
                .textInputAutocapitalization(.never).autocorrectionDisabled()
                .accessibilityIdentifier("seed-login").focused($loginField)
                .submitLabel(.done).onSubmit { loginField = false }
                .onChange(of: draft.wrappedValue.loginUser) { invalidLogin = nil }
                .id("login-field")
            if let invalidLogin { validation(invalidLogin, id: "seed-login-error") }
        } footer: {
            Text("Também vale para as máquinas sem usuário próprio.")
                .foregroundStyle(palette.color(.onSurfaceVariant))
        }
    }

    /// Above a field that says the same to VoiceOver, so VoiceOver skips it. A screen test asks to
    /// reach it, to see that it is there.
    private func fieldLabel(_ text: String) -> some View {
        #if DEBUG
        let reachable = ProcessInfo.processInfo.arguments.contains("-show-field-labels")
        #else
        let reachable = false
        #endif
        return Text(text).font(.headline).accessibilityHidden(!reachable)
    }

    private var seedReason: String? { seeds.flatMap(EditingText.refusal) }

    private func addSeed() {
        if let seedReason { showInvalid(seedReason) }
        else { seeds?.add(); field = true }
    }

    private func warning(_ text: String) -> some View {
        Text(text).foregroundStyle(palette.color(.error)).fixedSize(horizontal: false, vertical: true)
    }

    private func validation(_ text: String, id: String) -> some View {
        warning(text)
            .accessibilityIdentifier(id)
            .padding(.bottom, 8)
            .id("validation")
    }

    private func showInvalid(_ reason: String) {
        invalid = reason
        field = true
        validationAttempt += 1
        AccessibilityNotification.Announcement(reason).post()
    }

    private func submit() {
        guard ready, !saving else { return }
        if case .add = kind, let reason = EditingText.refusal(address: adding.entry) {
            showInvalid(reason)
            return
        }
        if let user = options?.loginUser ?? seeds?.loginUser,
           user.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) {
            let reason = "Use um nome de usuário sem caracteres de controle."
            if seeds == nil { showInvalid(reason) } else { showInvalidLogin(reason) }
            return
        }
        if case .options(let machine) = kind, let reason = requiredUser(machine),
           options?.loginUser.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == true {
            showInvalid(reason)
            return
        }
        if let seedReason { showInvalid(seedReason); return }
        switch seeds?.missing {
        case .name?: showInvalid("Informe o nome de uma máquina de consulta."); return
        case .loginUser?: showInvalidLogin("Informe o usuário de login."); return
        case nil: break
        }
        if damage != nil || keys.damaged { replace = true }
        else { save() }
    }

    private func showInvalidLogin(_ reason: String) {
        invalidLogin = reason
        loginAttempt += 1
        AccessibilityNotification.Announcement(reason).post()
    }

    private func save() {
        guard !saving else { return }
        saving = true
        feedback = .init()
        // Otherwise the keyboard comes back over the warning when the alert closes.
        if case .add = kind { field = false }
        Task {
            defer { saving = false }
            do {
                #if DEBUG
                if let file = kind.file { try await services.simulateConcurrentSave(file) }
                #endif
                switch kind {
                case .add:
                    #if DEBUG
                    let answer = await adding.save(in: services.list) { await services.simulateConcurrentAdd() }
                    #else
                    let answer = await adding.save(in: services.list)
                    #endif
                    switch answer {
                    case .added: break
                    case .homonyms:
                        field = false
                        homonymAttempt += 1
                        return
                    case .listed:
                        whenEnabled { showInvalid("Essa máquina já está na lista.") }
                        return
                    case .declined:
                        await alerts.closed()
                        whenEnabled { field = true }
                        return
                    case .failed: return
                    }
                case .options:
                    guard let options else { return }
                    if let damage { try await damage.save(options, in: services.list) }
                    else { try await services.list.save(options) }
                    if let machine = kind.machine { window.loginSaved(of: machine) }
                case .seeds:
                    guard var draft = seeds, draft.prepareToSave() else { return }
                    if let damage { try await damage.save(draft, in: services.list) }
                    else { try await services.list.save(draft) }
                    window.seedsSaved()
                case .keys:
                    guard let encoded = keys.editor.beginSave() else { return }
                    try await services.keys.save(encoded, physical: keys.physical, replacing: keys)
                    keys.editor.finishSave(.success)
                }
                close()
            } catch {
                keys.editor.finishSave(.failure)
                switch kind {
                case .add: return
                case .keys: show(await services.keys.saveFeedback(replacing: keys))
                case .options, .seeds:
                    let files = services.files, replaced = damage
                    show(await files.device.apart { files.saveFeedback(damage: replaced, error: error) })
                }
                if feedback.failed { AccessibilityNotification.Announcement(saveError).post() }
            }
        }
    }

    /// A field refuses the focus until the form is drawn enabled again, after `saving` ends.
    /// Not for a sheet that closed or for another text.
    private func whenEnabled(_ action: @escaping () -> Void) {
        let text = adding.entry
        returning?.cancel()
        returning = Task {
            try? await Task.sleep(for: .milliseconds(100))
            if !Task.isCancelled, !saving, adding.entry == text { action() }
        }
    }

    private func addStatus(_ title: String) -> some View {
        Section {
            Text(title).font(.headline)
                .accessibilityAddTraits(.isHeader).accessibilityFocused($warned)
                .accessibilityIdentifier("add-warning")
                .id("add-warning")
            if let failure = adding.failure {
                Text(failure.text)
                Button("Tentar de novo") { submit() }.accessibilityIdentifier("add-again")
            }
            if adding.completedMessage != nil || adding.failure == .pending(adding.name) {
                Button("Fechar") { close() }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    /// Nothing was written yet. The name stays typed, and editing it takes the question away.
    @ViewBuilder private func homonyms(_ question: HomonymQuestion) -> some View {
        Section {
            Text(question.title).font(.headline)
                .accessibilityAddTraits(.isHeader).accessibilityFocused($onHomonyms)
                .accessibilityIdentifier("homonyms").id("homonyms")
            ForEach(question.machines, id: \.name) { id in
                let line = HomonymQuestion.line(id)
                if question.asksWhich {
                    let chosen = question.chosen == id
                    Button { adding.homonyms?.chosen = id } label: {
                        Label { Text(verbatim: MachineText.breaking(line)) }
                            icon: { Image(systemName: chosen ? "checkmark.circle.fill" : "circle") }
                            .frame(minHeight: 44)
                    }
                    .accessibilityLabel(line).accessibilityAddTraits(chosen ? .isSelected : [])
                    .accessibilityIdentifier("homonym-" + id.name)
                } else {
                    Text(verbatim: MachineText.breaking(line)).accessibilityLabel(line)
                        .accessibilityIdentifier("homonym-" + id.name)
                }
            }
            Button("Usar a da lista") { if let id = question.chosen { window.show(id) } }
                .disabled(question.chosen == nil).accessibilityIdentifier("use-listed")
            Button("Adicionar mesmo assim") { adding.acceptHomonyms(); submit() }
                .accessibilityIdentifier("add-anyway")
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private var saveError: String {
        switch kind {
        case .add: ""
        case .options: "Não foi possível salvar as opções. Tente novamente."
        case .seeds: "Não foi possível salvar as máquinas de consulta. Sua edição continua aqui."
        case .keys: "Não foi possível salvar as teclas no aparelho. Tente de novo."
        }
    }

    private var replacementTitle: String {
        switch kind {
        case .options: "Substituir as opções ilegíveis?"
        case .keys: "Substituir as teclas ilegíveis?"
        default: "Substituir a lista ilegível?"
        }
    }

    private var replacementMessage: String {
        switch kind {
        case .seeds: "As máquinas de consulta antigas não poderão ser recuperadas. As máquinas que você adicionou e as opções não mudam."
        case .add: ""
        case .options: "As opções de todas as outras máquinas voltam ao padrão."
        case .keys: "Sua ordem anterior não poderá ser recuperada."
        }
    }
}

/// Tells when the alerts of the sheet have left the screen. SwiftUI only tells when they begin to.
@MainActor
private final class Alerts {
    weak var controller: UIViewController?

    func closed() async {
        repeat { try? await Task.sleep(for: .milliseconds(50)) }
        while !Task.isCancelled && controller?.presentedViewController != nil
    }
}

private struct AlertProbe: UIViewControllerRepresentable {
    let alerts: Alerts
    func makeUIViewController(context: Context) -> UIViewController {
        let controller = UIViewController()
        controller.view.isUserInteractionEnabled = false
        alerts.controller = controller
        return controller
    }
    func updateUIViewController(_ controller: UIViewController, context: Context) {}
}
