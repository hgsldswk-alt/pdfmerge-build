import SwiftUI
import UIKit

@MainActor
struct PremiumPreviewAlert: UIViewRepresentable {
    @ObservedObject var model: MergeModel

    func makeUIView(context: Context) -> Anchor {
        let view = Anchor()
        view.isUserInteractionEnabled = false
        return view
    }

    func updateUIView(_ view: Anchor, context: Context) {
        view.update(model: model)
    }

    final class Anchor: UIView {
        private struct Presentation {
            let id: UUID
            let alert: UIAlertController
            var confirmed: Bool?
        }

        private weak var model: MergeModel?
        private var presentation: Presentation?
        private var updateTask: Task<Void, Never>?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            scheduleUpdate()
        }

        func update(model: MergeModel) {
            self.model = model
            scheduleUpdate()
        }

        private func scheduleUpdate() {
            guard updateTask == nil, model?.premiumPreview != nil else { return }
            if let presentation, presentation.confirmed == nil { return }
            updateTask = Task { [weak self] in
                while self?.updatePresentation() == true {
                    try? await Task.sleep(for: .milliseconds(25))
                }
                self?.updateTask = nil
            }
        }

        private func updatePresentation() -> Bool {
            if let presentation {
                guard let confirmed = presentation.confirmed else { return false }
                let alert = presentation.alert
                if alert.presentingViewController != nil || alert.viewIfLoaded?.window != nil { return true }
                self.presentation = nil
                model?.resolvePremiumPreview(presentation.id, confirmed: confirmed)
                return model?.premiumPreview != nil
            }

            guard let request = model?.premiumPreview, let window else { return false }
            guard var presenter = window.rootViewController else { return true }
            while let presented = presenter.presentedViewController { presenter = presented }
            guard presenter.viewIfLoaded?.window === window, presenter.transitionCoordinator == nil,
                  !presenter.isBeingPresented, !presenter.isBeingDismissed,
                  !(presenter is UIAlertController) else { return true }

            let id = request.id
            let alert = UIAlertController(title: L.t("premium.preview"), message: request.feature.title, preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: L.t("premium.useOnce"), style: .default) { [weak self] _ in
                self?.answer(true, for: id)
            })
            alert.addAction(UIAlertAction(title: L.t("cancel"), style: .cancel) { [weak self] _ in
                self?.answer(false, for: id)
            })
            presentation = Presentation(id: id, alert: alert)
            presenter.present(alert, animated: true)
            return false
        }

        private func answer(_ confirmed: Bool, for id: UUID) {
            guard presentation?.id == id, presentation?.confirmed == nil else { return }
            presentation?.confirmed = confirmed
            scheduleUpdate()
        }
    }
}
