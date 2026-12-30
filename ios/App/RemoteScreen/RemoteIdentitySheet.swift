import Machines
import SwiftUI

struct RemoteKeyRow: View {
    let key: HostKey

    var body: some View {
        Fingerprint(label: "Impressão digital", key: key)
    }
}

struct RemoteIdentitySheet: View {
    let machine: String
    let identity: RemoteIdentity
    let cancel: () -> Void
    let confirm: () -> Void

    @State private var deadline: ContinuousClock.Instant?
    @State private var ready = false

    var body: some View {
        DecisionSheet(title: "Confirmar a identidade de \(machine)?", escape: cancel, appeared: {
            deadline = .now.advanced(by: .milliseconds(500))
        }, explicitDecisionKeys: true, safeActionFirst: true) {
            Text("Compare com o que a própria máquina mostra. Se for diferente, toque em Cancelar.")
            ForEach(identity.keys, id: \.self) { key in RemoteKeyRow(key: key) }
            DisclosureGroup("Como conferir") {
                Text("Na própria máquina, confira a impressão das chaves do servidor SSH. Peça a quem cuida dela que mostre a chave do mesmo tipo.")
                    .padding(.vertical, 8)
            }
            .frame(minHeight: 44, alignment: .topLeading)
        } safe: {
            Button("Cancelar", action: cancel).remoteTarget()
        } action: {
            Button("Confirmar identidade") {
                guard ready, let deadline, ContinuousClock.now >= deadline else { return }
                ready = false
                confirm()
            }
            .remoteTarget()
            .disabled(!ready || identity.keys.isEmpty)
            .accessibilityIdentifier("remote-identity-confirm")
        }
        .task(id: deadline) {
            guard let deadline else { return }
            do { try await ContinuousClock().sleep(until: deadline) } catch { return }
            if !Task.isCancelled { ready = true }
        }
    }
}
