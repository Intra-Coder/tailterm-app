import SafariServices
import SwiftUI

/// The Tailscale page, inside the app, so that iOS keeps the waiting login alive.
struct ApprovalPage: View {
    let url: URL
    let close: (_ failed: Bool) -> Void

    var body: some View {
        #if TAILTERMTEST && targetEnvironment(simulator)
        if TestServer.isOn { TestApprovalPage(close: close) } else { safari }
        #else
        safari
        #endif
    }

    private var safari: some View { Safari(url: url, close: close).ignoresSafeArea() }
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
