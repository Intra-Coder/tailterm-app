import KeySettings
import Machines
import SwiftUI
import WorkspaceLayout

struct PreferenceSheet: View {
    let destination: PreferencePage
    let services: MachineServices
    @Environment(\.dismiss) private var dismiss
    @State private var path: [Setting] = []
    @State private var keysDamaged = false
    private enum Setting { case seeds, keys }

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
                                     services: services, close: { dismiss() })
                }
                .task { keysDamaged = (try? await services.keys.load().damaged) == true }
            case .add:
                PreferenceEditor(kind: .add, services: services, close: { dismiss() })
            case .options(let machine):
                PreferenceEditor(kind: .options(machine), services: services, close: { dismiss() })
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
        var file: PreferenceFiles.File {
            switch self {
            case .add: .manual
            case .seeds: .seeds
            case .options: .options
            case .keys: .keys
            }
        }
    }

    let kind: Kind
    let services: MachineServices
    let close: () -> Void
    @Environment(\.dismiss) private var back
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dynamicTypeSize) private var type
    @Environment(\.horizontalSizeClass) private var width
    @FocusState private var field: Bool
    @State private var manual = ""
    @State private var options: OptionsDraft?
    @State private var seeds: SeedDraft?
    @State private var keys = KeyPreferences.Selection()
    @State private var originalPhysical = false
    @State private var ready = false
    @State private var loading = true
    @State private var damage: PreferenceFiles.Damage?
    @State private var saving = false
    @State private var feedback = PreferenceFiles.SaveFeedback()
    @State private var invalid: String?
    @State private var validationAttempt = 0
    @State private var discard = false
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
        !manual.isEmpty || options?.isDirty == true || seeds?.isDirty == true ||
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
            }
            if loading { ProgressView() }
            else if !ready { loadError }
            else {
                if feedback.failed { warning(saveError) }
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
        .environment(\.editMode, .constant(kind.nested ? .active : .inactive))
        .scrollDismissesKeyboard(.interactively)
        .disabled(saving)
        .interactiveDismissDisabled(saving || dirty)
        .navigationTitle(titleInForm ? "" : kind.title)
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(kind.nested && (dirty || saving))
        .toolbar {
            if !kind.nested || dirty || saving {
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
        .alert("Descartar as alterações?", isPresented: $discard) {
            Button("Continuar editando", role: .cancel) {}
            Button("Descartar", role: .destructive) { back() }
        } message: { Text("O que você mudou não foi salvo.") }
        .alert(replacementTitle, isPresented: $replace) {
            Button("Cancelar", role: .cancel) {}
            Button("Substituir", role: .destructive) { save() }
        } message: { Text(replacementMessage) }
        .alert("A lista mudou enquanto você editava", isPresented: $feedback.conflict) {
            Button("Continuar editando", role: .cancel) {}
            Button("Abrir lista atual", role: .destructive) { Task { await load() } }
        } message: { Text("Nada foi substituído.") }
    }

    private func leave() {
        guard !saving else { return }
        if dirty { discard = true } else { back() }
    }

    private var loadError: some View {
        Section {
            switch kind {
            case .options: Text("Não foi possível carregar as opções.")
            case .seeds: Text("Não foi possível ler as máquinas de consulta")
            case .add: Text("Não foi possível ler as máquinas que você adicionou")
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
        if !recover {
            damage = nil
            manual = ""
            // A focused field can still read its unwrapped binding while the
            // old form leaves the hierarchy. Keep a draft until the next read.
            options?.discard()
            seeds?.discard()
        }
        do {
            switch kind {
            case .add: damage = try services.files.damaged(.manual)
            case .options(let machine):
                if let damage {
                    options = try await damage.editOptions(machine.name, in: services.list)
                } else { options = try await services.list.editOptions(for: machine.name) }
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
        } catch {
            damage = try? services.files.damaged(kind.file)
            loading = false
        }
    }

    private var addForm: some View {
        Section {
            Text("Nome na tailnet ou endereço 100.x").font(.headline)
            TextField(type.isAccessibilitySize ? "Nome" : "Nome ou endereço", text: $manual)
                .accessibilityLabel("Nome ou endereço")
                .accessibilityIdentifier("manual-address").focused($field)
                .textInputAutocapitalization(.never).autocorrectionDisabled()
                .onChange(of: manual) { invalid = nil }
                .onSubmit { submit() }
                .id("initial-field")
            if let invalid { validation(invalid, id: "invalid-address") }
        } footer: {
            Text("Para uma máquina que nenhuma máquina de consulta lista. Entra como \(services.defaultUser()), sem senha nem chave.")
                .font(.subheadline).foregroundStyle(palette.color(.onSurfaceVariant))
        }
    }

    private func addressSection(_ machine: Machine) -> some View {
        Section {
            Button {
                UIPasteboard.general.setItems([["public.utf8-plain-text": machine.shownAddress]], options: [.localOnly: true])
                AccessibilityNotification.Announcement("Copiado").post()
            } label: {
                Label(machine.shownAddress, systemImage: "doc.on.doc").frame(minHeight: 44)
            }.accessibilityHint("Copiar endereço")
        } header: { Text("Endereço na tailnet").foregroundStyle(palette.color(.onSurfaceVariant)) }
    }

    @ViewBuilder private func optionsForm(_ machine: Machine, _ draft: Binding<OptionsDraft>) -> some View {
        if !type.isAccessibilitySize { addressSection(machine) }
        Section {
            if type.isAccessibilitySize { Text("Usuário de login").font(.headline) }
            TextField(type.isAccessibilitySize ? "Usuário" : "Usuário de login", text: draft.loginUser)
                .accessibilityLabel("Usuário de login")
                .textInputAutocapitalization(.never).autocorrectionDisabled()
                .accessibilityIdentifier("login-user").focused($field)
                .submitLabel(.done).onSubmit { field = false }
                .onChange(of: draft.wrappedValue.loginUser) { invalid = nil }
                .id("initial-field")
            if let invalid { validation(invalid, id: "invalid-user") }
        } footer: {
            Text("Deixe em branco para usar o padrão: \(services.defaultUser(machine))")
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
    }

    @ViewBuilder private func seedsForm(_ draft: Binding<SeedDraft>) -> some View {
        Section {
            if type.isAccessibilitySize { Text("Nome curto no MagicDNS").font(.headline) }
            TextField(type.isAccessibilitySize ? "Nome" : "Nome curto no MagicDNS", text: draft.input)
                .accessibilityLabel("Nome curto no MagicDNS")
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
                    Text("\(index + 1). \(name)").frame(maxWidth: .infinity, alignment: .leading)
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
    }

    private var seedReason: String? {
        switch seeds?.validation {
        case .invalid: "Use só o nome curto, sem o domínio, como homelab."
        case .duplicate: "Esse nome já está na lista."
        default: nil
        }
    }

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
        if case .add = kind, (try? ManualAddress(manual)) == nil {
            showInvalid("Digite um nome da tailnet (como homelab ou homelab.exemplo.ts.net) ou um endereço 100.x da tailnet.")
            return
        }
        if let user = options?.loginUser, user.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) {
            showInvalid("Use um nome de usuário sem caracteres de controle.")
            return
        }
        if let seedReason { showInvalid(seedReason); return }
        if damage != nil || keys.damaged { replace = true }
        else { save() }
    }

    private func save() {
        guard !saving else { return }
        saving = true
        feedback = .init()
        Task {
            defer { saving = false }
            do {
                #if DEBUG
                try await services.simulateConcurrentSave(kind.file)
                #endif
                switch kind {
                case .add:
                    let name = try ManualAddress(manual).name
                    let state = await services.list.state
                    guard !state.machines.contains(where: {
                        $0.name == name || $0.magicDNSName == name || $0.tailnetAddresses.contains(name)
                    }) else { showInvalid("Essa máquina já está na lista."); return }
                    if let damage { try await damage.add(name, in: services.list) }
                    else { try await services.list.addManual(name) }
                case .options:
                    guard let options else { return }
                    if let damage { try await damage.save(options, in: services.list) }
                    else { try await services.list.save(options) }
                case .seeds:
                    guard var draft = seeds, draft.prepareToSave() else { return }
                    if let damage { try await damage.save(draft, in: services.list) }
                    else { try await services.list.save(draft) }
                case .keys:
                    guard let encoded = keys.editor.beginSave() else { return }
                    try await services.keys.save(encoded, physical: keys.physical, replacing: keys)
                    keys.editor.finishSave(.success)
                }
                close()
            } catch {
                keys.editor.finishSave(.failure)
                feedback = services.files.saveFeedback(for: kind.file, damage: damage, keyRevision: keys.revision)
                if feedback.failed { AccessibilityNotification.Announcement(saveError).post() }
            }
        }
    }

    private var saveError: String {
        switch kind {
        case .add: "Não foi possível salvar a máquina. Tente novamente."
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
        case .add: "As máquinas que você tinha adicionado não poderão ser recuperadas. A nova lista começa com \(manual)."
        case .options: "As opções de todas as outras máquinas voltam ao padrão."
        case .keys: "Sua ordem anterior não poderá ser recuperada."
        }
    }
}
