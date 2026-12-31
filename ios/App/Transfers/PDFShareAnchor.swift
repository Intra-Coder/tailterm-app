import SwiftUI
import Transfers
import UniformTypeIdentifiers

/// The presenter and activity retain the delivery independently of the viewer.
@MainActor
final class PDFShareAnchor: NSObject, UIPopoverPresentationControllerDelegate {
    private weak var button: UIView?
    private var lastRect = CGRect.zero
    private weak var activity: UIActivityViewController?
    private var active: (id: UUID, finish: () -> Void)?

    var view: some View { Anchor(owner: self).allowsHitTesting(false).accessibilityHidden(true) }

    func present(_ delivery: PDFDelivery, from visit: Transfers) {
        guard active == nil, let anchor = button, let window = anchor.window,
              var presenter = window.rootViewController else {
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
        let id = UUID()
        activity = controller
        #if DEBUG
        let probe = TransferSampleShareProbe.enabled
        probe?.begin()
        #endif
        active = (id, {
            Task {
                #if DEBUG
                if let probe {
                    await probe.finish(delivery.url) { await visit.finish(delivery) }
                    return
                }
                #endif
                await visit.finish(delivery)
            }
        })
        controller.completionWithItemsHandler = { [self] _, _, _, _ in
            Task { @MainActor in self.finished(id) }
        }
        if window.traitCollection.userInterfaceIdiom == .pad {
            controller.modalPresentationStyle = .popover
            guard let popover = controller.popoverPresentationController else {
                finished(id)
                return
            }
            popover.sourceView = container
            popover.sourceRect = sourceRect(in: container)
            popover.delegate = self
        } else {
            controller.modalPresentationStyle = .pageSheet
            controller.sheetPresentationController?.prefersGrabberVisible = true
            controller.presentationController?.delegate = self
        }
        #if DEBUG
        if probe != nil { controller.view.accessibilityIdentifier = "transfer-share-activity" }
        #endif
        presenter.present(controller, animated: true)
        if controller.presentingViewController == nil, presenter.presentedViewController !== controller {
            DispatchQueue.main.async { [weak controller, weak presenter] in
                if let controller, controller.presentingViewController != nil || presenter?.presentedViewController === controller {
                    return
                }
                self.finished(id)
            }
        }
    }

    private func finished(_ id: UUID) {
        guard let active, active.id == id else { return }
        self.active = nil
        activity = nil
        lastRect = .zero
        active.finish()
    }

    func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
        if let active, presentationController.presentedViewController === activity { finished(active.id) }
    }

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
