#if os(iOS)
  import SwiftUI
  import UIKit

  extension CatbirdModalCoordinator {
    func presentPostComposer(_ request: ScenePostComposerRequest) {
      // A full-screen camera takes the host out of the window, so dismissing it must not wait for the host.
      let canReplacePicker =
        self.activeTransientPickerController() != nil && !self.sceneContext.isInvalidated
        && !self.isAppLockWithholdingContent
      guard self.canPresentModals || canReplacePicker else { return }
      if self.sceneContext.postComposerRequest?.id != request.id {
        self.sceneContext.postComposerRequest = request
      }
      if self.presentedComposerRequestID == request.id, self.isActive(self.activeComposerController) {
        return
      }
      if let picker = self.activeTransientPickerController() {
        self.clearTransientPickerReference(for: picker)
        picker.dismiss(animated: self.shouldAnimate(from: picker)) { [weak self] in
          guard let self, self.sceneContext.postComposerRequest?.id == request.id else { return }
          self.presentPostComposer(request)
        }
        return
      }
      if let existing = self.activeComposerController, self.isActive(existing) {
        self.activeComposerController = nil
        self.presentedComposerRequestID = nil
        existing.dismiss(animated: self.shouldAnimate(from: existing)) { [weak self] in
          guard let self, self.sceneContext.postComposerRequest?.id == request.id else { return }
          self.presentPostComposer(request)
        }
        return
      }

      if let container = self.presentHostedSheet(
        rootView: self.makeComposerView(for: request),
        detents: request.parentPost == nil ? [.large()] : [.medium(), .large()],
        selectedDetent: .large,
        zoomSource: self.composerZoomSource(for: request.id),
        onDismissed: { [weak self] container in
          self?.handleComposerDismissed(container: container, requestID: request.id)
        }
      ) {
        self.activeComposerController = container
        self.presentedComposerRequestID = request.id
      }
    }

    func presentSettings(_ request: SceneSettingsRequest) {
      guard self.canPresentModals else { return }
      if self.sceneContext.settingsRequest?.id != request.id {
        self.sceneContext.settingsRequest = request
      }
      if self.presentedSettingsRequestID == request.id, self.isActive(self.activeSettingsController) {
        return
      }
      if let existing = self.activeSettingsController, self.isActive(existing) {
        self.activeSettingsController = nil
        self.presentedSettingsRequestID = nil
        existing.dismiss(animated: self.shouldAnimate(from: existing)) { [weak self] in
          self?.presentSettings(request)
        }
        return
      }
      if let container = self.presentHostedSheet(
        rootView: SettingsView(initialTarget: request.route.target),
        detents: [],
        onDismissed: { [weak self] container in
          self?.handleSettingsDismissed(container: container, requestID: request.id)
        }
      ) {
        self.activeSettingsController = container
        self.presentedSettingsRequestID = request.id
      }
    }

    func presentAccountSwitcher() {
      guard self.canPresentModals else { return }
      if !self.sceneContext.showingAccountSwitcher {
        self.sceneContext.showingAccountSwitcher = true
      }
      self.notifyModalBlockedIfNeeded()
      guard !self.isActive(self.activeAccountSwitcherController) else { return }
      self.activeAccountSwitcherController = self.presentHostedSheet(
        rootView: AccountSwitcherView(),
        detents: [.medium(), .large()],
        onDismissed: { [weak self] container in
          self?.handleAccountSwitcherDismissed(container: container)
        }
      )
    }

    func presentCompactCopilot(_ request: SceneCopilotRequest) {
      guard self.canPresentModals else { return }
      if self.sceneContext.copilotRequest?.id != request.id {
        self.sceneContext.copilotRequest = request
      }
      if self.presentedCopilotRequestID == request.id, self.isActive(self.activeCopilotController) {
        return
      }
      if let existing = self.activeCopilotController, self.isActive(existing) {
        self.activeCopilotController = nil
        self.presentedCopilotRequestID = nil
        existing.dismiss(animated: self.shouldAnimate(from: existing)) { [weak self] in
          self?.presentCompactCopilot(request)
        }
        return
      }
      if let container = self.presentHostedSheet(
        rootView: self.makeCopilotView(for: request),
        detents: [.medium(), .large()],
        onDismissed: { [weak self] container in
          self?.handleCopilotDismissed(container: container, requestID: request.id)
        }
      ) {
        self.activeCopilotController = container
        self.presentedCopilotRequestID = request.id
      }
    }

    func presentDrafts(onSelect: @escaping @MainActor (DraftPostViewModel) -> Void) {
      guard self.canPresentModals, !self.isActive(self.activeDraftsController) else { return }
      let draftsView = DraftsListView(appState: self.appState) { [weak self] draftViewModel in
        guard let self else { return }
        if let draftsVC = self.activeDraftsController, draftsVC.presentingViewController != nil {
          self.activeDraftsController = nil
          draftsVC.dismiss(animated: self.shouldAnimate(from: draftsVC)) { onSelect(draftViewModel) }
        } else {
          onSelect(draftViewModel)
        }
      }
      self.activeDraftsController = self.presentHostedSheet(
        rootView: draftsView,
        detents: [.medium(), .large()],
        onDismissed: { [weak self] container in
          if self?.activeDraftsController === container { self?.activeDraftsController = nil }
        }
      )
    }

    func presentCamera(mode: CameraCaptureMode, onCapture: @escaping @MainActor (CapturedMedia) -> Void) {
      guard self.canPresentModals else { return }
      guard self.cameraCapabilities.isCameraSourceAvailable() else {
        self.appState.toastManager.show(
          ToastItem(
            message: String(localized: "Camera is unavailable on this device", comment: "Camera unavailable toast."),
            icon: "camera.fill"
          )
        )
        return
      }
      guard !self.isActive(self.activeCameraController), let presenter = self.topMostPresenter() else { return }
      let controller = self.makeCameraController(mode: mode, onCapture: onCapture)
      controller.modalPresentationStyle = .fullScreen
      controller.presentationController?.delegate = self
      self.activeCameraController = controller
      presenter.present(controller, animated: self.shouldAnimate(from: presenter))
    }

    func presentNewConversation(preselectedRecipient: NewConversationRecipient? = nil, zoomSource: UIView? = nil) {
      guard self.canPresentModals, !self.isActive(self.activeNewConversationController) else { return }
      let zoomProvider: (@MainActor () -> UIView?)? = zoomSource.map { view in { [weak view] in view } }
      self.activeNewConversationController = self.presentHostedSheet(
        rootView: PlatformAgeProtectedContent(operation: .directMessaging) {
          NewConversationView(preselectedRecipient: preselectedRecipient)
        },
        detents: [.large()],
        zoomSource: zoomProvider,
        onDismissed: { [weak self] container in
          if self?.activeNewConversationController === container { self?.activeNewConversationController = nil }
        }
      )
    }

    func presentExternalIntent(_ intent: ExternalURLIntent) {
      guard self.canPresentModals else { return }
      if case .compose(let text) = intent {
        self.sceneContext.urlHandler.externalIntentPresenter.clearActiveIntent()
        if let onExternalComposeIntent = self.onExternalComposeIntent {
          onExternalComposeIntent(text)
        } else {
          self.presentPostComposer(ScenePostComposerRequest(initialText: text))
        }
        return
      }
      if self.presentedExternalIntent == intent, self.isActive(self.activeExternalIntentController) { return }
      guard let rootView = self.makeExternalIntentView(intent) else { return }
      if let container = self.presentHostedSheet(
        rootView: rootView,
        detents: [.medium(), .large()],
        onDismissed: { [weak self] container in self?.handleExternalIntentDismissed(container: container) }
      ) {
        self.activeExternalIntentController = container
        self.presentedExternalIntent = intent
      }
    }
  }

  extension CatbirdModalCoordinator {
    func presentHostedSheet<Content: View>(
      rootView: Content,
      detents: [UISheetPresentationController.Detent],
      selectedDetent: UISheetPresentationController.Detent.Identifier? = nil,
      zoomSource: (@MainActor () -> UIView?)? = nil,
      onDismissed: @escaping @MainActor (UIViewController) -> Void
    ) -> UIViewController? {
      guard let presenter = self.topMostPresenter() else { return nil }
      let hosting = CatbirdHostingController(
        appState: self.appState,
        appStateManager: self.appStateManager,
        sceneContext: self.sceneContext,
        shellEnvironment: self.environment,
        rootView: rootView
      )
      let container = CatbirdModalContainerController(child: hosting)
      container.onDismissed = { [weak container] in
        guard let container else { return }
        onDismissed(container)
      }
      if !detents.isEmpty, let sheet = container.sheetPresentationController {
        sheet.detents = detents
        if let selectedDetent { sheet.selectedDetentIdentifier = selectedDetent }
        sheet.prefersGrabberVisible = true
      }
      container.presentationController?.delegate = self
      if #available(iOS 26.0, *), !CatbirdUIMotion.isReduceMotionEnabled, let zoomSource {
        container.preferredTransition = .zoom { _ in
          guard let source = zoomSource(), source.window != nil else { return nil }
          return source
        }
      }
      presenter.present(container, animated: self.shouldAnimate(from: presenter))
      return container
    }

    @ViewBuilder
    private func makeComposerView(for request: ScenePostComposerRequest) -> some View {
      let capturedAppState = self.appState
      let capturedSession = self.sceneContext.composerEditingSession
      PlatformAgeProtectedContent(operation: .generalContent) {
        Group {
          if let media = SceneComposerPresentationBridge.shared.capturedMedia(for: request.id) {
            PostComposerViewUIKit(
              initialCapturedMedia: media, appState: capturedAppState,
              editingSession: capturedSession, editingClaim: request.editingClaim
            )
          } else {
            PostComposerViewUIKit(
              parentPost: request.parentPost, quotedPost: request.quotedPost,
              destination: request.destination, initialText: request.initialText,
              appState: capturedAppState, editingSession: capturedSession, editingClaim: request.editingClaim
            )
          }
        }
        .toastContainer(using: capturedAppState.toastManager)
      }
    }

    @ViewBuilder
    private func makeCopilotView(for request: SceneCopilotRequest) -> some View {
      let capturedAppState = self.appState
      PlatformAgeProtectedContent(operation: .generalContent) {
        CatbirdCopilotSheet(
          requestID: request.id, context: request.context, contextPreview: request.contextPreview,
          offeredContext: request.offeredContext, initialPrompt: request.initialPrompt,
          autoSend: request.autoSend, seedTurns: request.seedTurns, isInspector: false,
          onCloseInspector: nil, imageModerationSource: request.imageModerationSource,
          onConfirmedAction: request.onConfirmedAction, onDedicatedAction: request.onDedicatedAction
        )
        .toastContainer(using: capturedAppState.toastManager)
      }
    }

    private func makeExternalIntentView(_ intent: ExternalURLIntent) -> AnyView? {
      switch intent {
      case .compose:
        return nil
      case .verifyEmail(let code):
        return AnyView(VerifyEmailIntentView(code: code))
      case .groupChatJoin(let code):
        return AnyView(PlatformAgeProtectedContent(operation: .groupMessaging) { GroupChatJoinIntentView(code: code) })
      case .encryptedGroupJoin(let rawFragment):
        return AnyView(MLSEncryptedGroupInviteSheet(rawFragment: rawFragment).platformAgeProtected(.groupMessaging))
      @unknown default:
        return nil
      }
    }

    private func makeCameraController(
      mode: CameraCaptureMode,
      onCapture: @escaping @MainActor (CapturedMedia) -> Void
    ) -> UIViewController {
      guard UIImagePickerController.isSourceTypeAvailable(.camera) else {
        let fallback = AgeProtectedContainerViewController(
          operation: .generalContent,
          appState: self.appState,
          appStateManager: self.appStateManager,
          sceneContext: self.sceneContext,
          shellEnvironment: self.environment,
          makeContentController: { UIViewController() }
        )
        let wrapper = CatbirdModalContainerController(child: fallback)
        wrapper.onDismissed = { [weak self, weak wrapper] in
          if let self, let wrapper, self.activeCameraController === wrapper { self.activeCameraController = nil }
        }
        return wrapper
      }
      let capabilities = self.cameraCapabilities
      let cameraView = PlatformAgeProtectedContent(operation: .generalContent) {
        CameraCaptureView(
          mode: mode,
          onCapture: { [weak self] media in
            guard let self else { return }
            if let cameraVC = self.activeCameraController, cameraVC.presentingViewController != nil {
              self.activeCameraController = nil
              cameraVC.dismiss(animated: self.shouldAnimate(from: cameraVC)) { onCapture(media) }
            } else {
              onCapture(media)
            }
          },
          onCancel: { [weak self] in
            guard let self, let cameraVC = self.activeCameraController else { return }
            self.activeCameraController = nil
            cameraVC.dismiss(animated: self.shouldAnimate(from: cameraVC))
          },
          capabilities: capabilities
        )
        .ignoresSafeArea()
      }
      let hosting = CatbirdHostingController(
        appState: self.appState, appStateManager: self.appStateManager,
        sceneContext: self.sceneContext, shellEnvironment: self.environment, rootView: cameraView
      )
      let wrapper = CatbirdModalContainerController(child: hosting)
      wrapper.onDismissed = { [weak self, weak wrapper] in
        if let self, let wrapper, self.activeCameraController === wrapper { self.activeCameraController = nil }
      }
      return wrapper
    }

    func handleComposerDismissed(container: UIViewController, requestID: UUID?) {
      if self.activeComposerController === container {
        self.activeComposerController = nil
        self.presentedComposerRequestID = nil
      }
      if let requestID {
        SceneComposerPresentationBridge.shared.clear(requestID: requestID)
        if self.sceneContext.postComposerRequest?.id == requestID { self.sceneContext.postComposerRequest = nil }
      } else {
        self.sceneContext.postComposerRequest = nil
      }
    }

    func handleSettingsDismissed(container: UIViewController, requestID: UUID?) {
      if self.activeSettingsController === container {
        self.activeSettingsController = nil
        self.presentedSettingsRequestID = nil
      }
      if requestID == nil || self.sceneContext.settingsRequest?.id == requestID {
        self.sceneContext.settingsRequest = nil
      }
    }

    func handleAccountSwitcherDismissed(container: UIViewController) {
      if self.activeAccountSwitcherController === container { self.activeAccountSwitcherController = nil }
      self.sceneContext.showingAccountSwitcher = false
      self.notifyModalBlockedIfNeeded()
    }

    func handleCopilotDismissed(container: UIViewController, requestID: UUID?) {
      if self.activeCopilotController === container {
        self.activeCopilotController = nil
        self.presentedCopilotRequestID = nil
      }
      if requestID == nil || self.sceneContext.copilotRequest?.id == requestID {
        self.sceneContext.copilotRequest = nil
      }
    }

    func handleExternalIntentDismissed(container: UIViewController) {
      if self.activeExternalIntentController === container {
        self.activeExternalIntentController = nil
        self.presentedExternalIntent = nil
        self.sceneContext.urlHandler.externalIntentPresenter.clearActiveIntent()
      }
    }

    private func activeTransientPickerController() -> UIViewController? {
      if self.isActive(self.activeDraftsController) { return self.activeDraftsController }
      if self.isActive(self.activeCameraController) { return self.activeCameraController }
      return nil
    }

    private func clearTransientPickerReference(for controller: UIViewController) {
      if controller === self.activeDraftsController { self.activeDraftsController = nil }
      if controller === self.activeCameraController { self.activeCameraController = nil }
    }
  }
#endif
