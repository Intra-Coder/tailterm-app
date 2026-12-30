import SwiftUI
import Transfers
import UniformTypeIdentifiers

/// The presenter and activity retain the delivery independently of the viewer.
@MainActor
final class PDFShareAnchor: NSObject, UIPopoverPresentationControllerDelegate {
    private weak var button: UIView?
    private var lastRect = CGRect.zero
    private var end: (() -> Void)?

    var view: some View { Anchor(owner: self).allowsHitTesting(false).accessibilityHidden(true) }

    func present(_ delivery: PDFDelivery, from visit: Transfers) {
        guard let anchor = button, let window = anchor.window, var presenter = window.rootViewController else {
            Task { await visit.finish(delivery) }
            return
        }
        while let next = presenter.presentedViewController, !next.isBeingDismissed { presenter = next }
        guard !presenter.isBeingDismissed, presenter.presentedViewController == nil,
              let container = presenter.viewIfLoaded, container.window === window else {
            Task { await visit.finish(delivery) }
            return
        }
        let item = NSItemProvider()
        item.suggestedName = delivery.suggestedName
        item.registerFileRepresentation(forTypeIdentifier: UTType.pdf.identifier, fileOptions: [], visibility: .all) { completion in
            completion(delivery.url, false, nil)
            return nil
        }
        let controller = UIActivityViewController(activityItemsConfiguration: UIActivityItemsConfiguration(itemProviders: [item]))
        end = { Task { await visit.finish(delivery) } }
        controller.completionWithItemsHandler = { [self] _, _, _, _ in
            Task { @MainActor in self.finished() }
        }
        if window.traitCollection.userInterfaceIdiom == .pad {
            controller.modalPresentationStyle = .popover
            guard let popover = controller.popoverPresentationController else {
                finished()
                return
            }
            popover.sourceView = container
            popover.sourceRect = sourceRect(in: container)
            popover.delegate = self
        } else {
            controller.modalPresentationStyle = .pageSheet
        }
        presenter.present(controller, animated: true)
        if controller.presentingViewController == nil { finished() }
    }

    private func finished() {
        let finish = end
        end = nil
        lastRect = .zero
        finish?()
    }

    func presentationControllerDidDismiss(_ presentationController: UIPresentationController) { finished() }

    func adaptivePresentationStyle(for controller: UIPresentationController,
                                   traitCollection: UITraitCollection) -> UIModalPresentationStyle { .none }

    func popoverPresentationController(_ popoverPresentationController: UIPopoverPresentationController,
                                       willRepositionPopoverTo rect: UnsafeMutablePointer<CGRect>,
                                       in view: AutoreleasingUnsafeMutablePointer<UIView>) {
        rect.pointee = sourceRect(in: view.pointee)
    }

    private func sourceRect(in container: UIView) -> CGRect {
        if let button, button.window != nil {
            lastRect = button.convert(button.bounds, to: container)
        }
        let shown = lastRect.intersection(container.bounds)
        if !shown.isNull, !shown.isEmpty { return shown }
        return CGRect(x: container.bounds.midX, y: container.bounds.midY, width: 1, height: 1)
    }

    private struct Anchor: UIViewRepresentable {
        let owner: PDFShareAnchor

        func makeUIView(context: Context) -> UIView {
            let view = UIView()
            owner.button = view
            return view
        }

        func updateUIView(_ uiView: UIView, context: Context) {
            owner.button = uiView
        }
    }
}
