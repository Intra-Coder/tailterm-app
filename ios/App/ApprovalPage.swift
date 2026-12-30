#if TAILTERMTEST && targetEnvironment(simulator)
import Machines
#endif
import SafariServices
import SwiftUI

/// The Tailscale page, inside the app, so that iOS keeps the waiting login alive.
struct ApprovalPage: View {
    static let failure = "Não foi possível abrir a página"
    static let instructions = "Abra este endereço em outro aparelho:"
    static let retry = "Tentar abrir"

    static func title(_ name: String) -> String { "\(name) pede sua aprovação" }

    let url: URL
    let machine: String
    let close: (_ failed: Bool) -> Void

    var body: some View {
        VStack(spacing: 0) {
            Text(verbatim: Self.title(machine))
                .font(.headline).multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 16).padding(.vertical, 12)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("approval-heading")
            page
        }
        .background(Color("Surface"))
    }

    @ViewBuilder private var page: some View {
        #if TAILTERMTEST && targetEnvironment(simulator)
        if TestServer.isOn { TestApprovalPage(url: url, close: close) } else { safari }
        #else
        safari
        #endif
    }

    private var safari: some View { Safari(url: url, close: close).ignoresSafeArea(edges: .bottom) }
}

private struct Safari: UIViewControllerRepresentable {
    let url: URL
    let close: (Bool) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(close) }
    func makeUIViewController(context: Context) -> SFSafariViewController {
        let controller = SFSafariViewController(url: url)
        controller.dismissButtonStyle = .close
        controller.delegate = context.coordinator
        return controller
    }
    func updateUIViewController(_ controller: SFSafariViewController, context: Context) {}

    final class Coordinator: NSObject, SFSafariViewControllerDelegate {
        let close: (Bool) -> Void
        init(_ close: @escaping (Bool) -> Void) { self.close = close }
        func safariViewControllerDidFinish(_ controller: SFSafariViewController) { close(false) }
        func safariViewController(_ controller: SFSafariViewController, didCompleteInitialLoad loaded: Bool) {
            if !loaded { close(true) }
        }
    }
}

#if TAILTERMTEST && targetEnvironment(simulator)
/// Stands in for the Tailscale page. It loads nothing: the test decides through the server.
private struct TestApprovalPage: View {
    let url: URL
    @State private var waiting = false
    @State private var deferred = false
    private var both: Bool { ProcessInfo.processInfo.arguments.contains("-sample-approvals") }
    let close: (_ failed: Bool) -> Void

    var body: some View {
        NavigationStack {
            ContentUnavailableView("Página de exemplo", systemImage: "globe",
                                   description: Text("No aparelho, aqui abre a página do Tailscale."))
                .background(Color("Surface"))
                .overlay(alignment: .bottom) {
                    if both {
                        if url.lastPathComponent == "1234abcd" {
                            Text("Aprovação da consulta").accessibilityIdentifier("approval-search")
                        } else {
                            VStack {
                                Text("Aprovação da sessão").accessibilityIdentifier("approval-session")
                                if deferred { Text("Consulta adiada").accessibilityIdentifier("search-deferred") }
                                if waiting { Text("Consulta pendente").accessibilityIdentifier("search-waiting") }
                            }
                        }
                    }
                }
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Fechar") { close(false) }.accessibilityIdentifier("approval-page-close")
                    }
                }
        }
        .task {
            guard both, url.lastPathComponent != "1234abcd" else { return }
            let services = await MachineServices.process.value
            for await state in await services.list.states() {
                deferred = state.waiting == .deferred
                if case .approval = state.waiting { waiting = true } else { waiting = false }
            }
        }
        .onAppear {
            if ProcessInfo.processInfo.arguments.contains("-sample-page-fails") { close(true) }
        }
    }
}
#endif
