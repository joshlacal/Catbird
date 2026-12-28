#if os(iOS)
  import SwiftUI
  import UIKit

  @MainActor
  final class CatbirdRecordInspectorModalState: NSObject, UIAdaptivePresentationControllerDelegate {
    weak var activeController: UIViewController?
    var presentedRequestID: UUID?
    var observer: UIKitStateObserver<SceneNavigationContext>?
    var onAdaptiveDismiss: (@MainActor (UIViewController) -> Void)?

    func stopObserving() {
      self.observer?.stopObserving()
      self.observer = nil
    }

    func reset() {
      self.activeController = nil
      self.presentedRequestID = nil
      self.onAdaptiveDismiss = nil
    }

    func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
      self.onAdaptiveDismiss?(presentationController.presentedViewController)
    }
  }

  extension CatbirdModalCoordinator {
    func startObservingRecordInspector() {
      self.recordInspector.observer = UIKitStateObserver(
        observing: self.sceneContext,
        tracking: { _ = $0.recordInspectorRequest?.id },
        onChange: { [weak self] in
          self?.reconcileRecordInspectorRequest($0.recordInspectorRequest)
        }
      )
    }

    func reconcileRecordInspector() {
      self.reconcileRecordInspectorRequest(self.sceneContext.recordInspectorRequest)
    }

    func reconcileRecordInspectorRequest(_ request: SceneRecordInspectorRequest?) {
      if let request {
        if self.recordInspector.presentedRequestID != request.id {
          self.presentRecordInspector(request)
        }
      } else if let active = self.recordInspector.activeController {
        self.recordInspector.reset()
        if active.presentingViewController != nil {
          active.dismiss(animated: self.shouldAnimate(from: active))
        }
      }
    }

    func presentRecordInspector(_ request: SceneRecordInspectorRequest) {
      guard self.canPresentModals else { return }
      if self.sceneContext.recordInspectorRequest?.id != request.id {
        self.sceneContext.recordInspectorRequest = request
      }
      if self.recordInspector.presentedRequestID == request.id,
        self.isActive(self.recordInspector.activeController)
      {
        return
      }
      if let existing = self.recordInspector.activeController, self.isActive(existing) {
        self.recordInspector.reset()
        existing.dismiss(animated: self.shouldAnimate(from: existing)) { [weak self] in
          self?.presentRecordInspector(request)
        }
        return
      }
      let capturedAppState = self.appState
      if let container = self.presentHostedSheet(
        rootView: ATProtoRecordInspectorSheet(target: request.target)
          .toastContainer(using: capturedAppState.toastManager),
        detents: [.large()],
        onDismissed: { [weak self] container in
          self?.handleRecordInspectorDismissed(container: container, requestID: request.id)
        }
      ) {
        self.recordInspector.activeController = container
        self.recordInspector.presentedRequestID = request.id
        self.recordInspector.onAdaptiveDismiss = { [weak self] dismissed in
          self?.handleRecordInspectorDismissed(container: dismissed, requestID: request.id)
        }
        container.presentationController?.delegate = self.recordInspector
      }
    }

    func handleRecordInspectorDismissed(container: UIViewController, requestID: UUID?) {
      if self.recordInspector.activeController === container {
        self.recordInspector.reset()
      }
      if requestID == nil || self.sceneContext.recordInspectorRequest?.id == requestID {
        self.sceneContext.recordInspectorRequest = nil
      }
    }
  }
#endif
