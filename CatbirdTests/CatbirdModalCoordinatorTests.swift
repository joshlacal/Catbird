#if DEBUG && os(iOS)
  import Petrel
  import SwiftUI
  import Testing
  import UIKit
  import UniformTypeIdentifiers
  @testable import Catbird

  @Suite("CatbirdModalCoordinator", .serialized)
  @MainActor
  struct CatbirdModalCoordinatorTests {
    @Test func presentingComposerWhileDraftsIsPresentedDismissesPickerFirst() async throws {
      let harness = try await ModalCoordinatorTestHarness.make()
      defer { harness.cleanup() }

      harness.coordinator.presentDrafts { _ in }
      await harness.waitUntil {
        harness.hostViewController.presentedViewController != nil
          && harness.coordinator.activeDraftsController?.isBeingPresented == false
      }
      let draftsVC = try #require(harness.coordinator.activeDraftsController)
      #expect(draftsVC.presentingViewController === harness.hostViewController)

      let request = ScenePostComposerRequest(initialText: "From drafts")
      harness.coordinator.presentPostComposer(request)

      await harness.waitUntil {
        harness.coordinator.activeComposerController?.presentingViewController != nil
          && harness.coordinator.activeComposerController?.isBeingPresented == false
      }

      #expect(draftsVC.presentingViewController == nil)
      #expect(harness.coordinator.activeComposerController?.presentingViewController === harness.hostViewController)
      #expect(harness.sceneContext.postComposerRequest?.id == request.id)
    }

    @Test func presentingComposerWhileCameraIsPresentedDismissesCameraFirst() async throws {
      let harness = try await ModalCoordinatorTestHarness.make()
      defer { harness.cleanup() }

      harness.coordinator.cameraCapabilities = CameraCaptureCapabilities(
        isCameraSourceAvailable: { true },
        availableCameraMediaTypes: { [UTType.image.identifier] },
        isCameraDeviceAvailable: { _ in true },
        availableCaptureModes: { _ in [.photo] }
      )

      harness.coordinator.presentCamera(mode: .photo) { _ in }
      await harness.waitUntil {
        harness.hostViewController.presentedViewController != nil
          && harness.coordinator.activeCameraController?.isBeingPresented == false
      }
      let cameraVC = try #require(harness.coordinator.activeCameraController)
      #expect(cameraVC.presentingViewController === harness.hostViewController)

      let request = ScenePostComposerRequest(initialText: "Captured")
      harness.coordinator.presentPostComposer(request)

      await harness.waitUntil {
        harness.coordinator.activeComposerController?.presentingViewController != nil
          && harness.coordinator.activeComposerController?.isBeingPresented == false
      }

      #expect(cameraVC.presentingViewController == nil)
      #expect(harness.coordinator.activeComposerController?.presentingViewController === harness.hostViewController)
    }

    @Test func presentingComposerWhileCompactCopilotIsPresentedStacksOnTopMostPresenter() async throws {
      let harness = try await ModalCoordinatorTestHarness.make()
      defer { harness.cleanup() }

      let copilotRequest = SceneCopilotRequest(context: .general)
      harness.coordinator.presentCompactCopilot(copilotRequest)
      await harness.waitUntil {
        harness.coordinator.activeCopilotController?.presentingViewController != nil
          && harness.coordinator.activeCopilotController?.isBeingPresented == false
      }
      let copilotVC = try #require(harness.coordinator.activeCopilotController)

      let composerRequest = ScenePostComposerRequest(initialText: "Draft from Ask Catbird")
      harness.coordinator.presentPostComposer(composerRequest)
      await harness.waitUntil {
        harness.coordinator.activeComposerController?.presentingViewController != nil
          && harness.coordinator.activeComposerController?.isBeingPresented == false
      }
      let composerVC = try #require(harness.coordinator.activeComposerController)

      #expect(copilotVC.presentingViewController === harness.hostViewController)
      #expect(composerVC.presentingViewController === copilotVC)
    }

    @Test func interactiveSwipeDismissClearsSceneContextRequests() async throws {
      let harness = try await ModalCoordinatorTestHarness.make()
      defer { harness.cleanup() }

      // 1. Composer
      let composerRequest = ScenePostComposerRequest()
      harness.coordinator.presentPostComposer(composerRequest)
      await harness.waitUntil {
        harness.coordinator.activeComposerController?.presentingViewController != nil
      }
      let composerVC = try #require(harness.coordinator.activeComposerController)
      let composerPresentation = try #require(composerVC.presentationController)
      harness.coordinator.presentationControllerDidDismiss(composerPresentation)
      #expect(harness.sceneContext.postComposerRequest == nil)
      await harness.dismissAllPresented()

      // 2. Settings
      let settingsRequest = SceneSettingsRequest(route: .home)
      harness.coordinator.presentSettings(settingsRequest)
      await harness.waitUntil {
        harness.coordinator.activeSettingsController?.presentingViewController != nil
      }
      let settingsVC = try #require(harness.coordinator.activeSettingsController)
      let settingsPresentation = try #require(settingsVC.presentationController)
      harness.coordinator.presentationControllerDidDismiss(settingsPresentation)
      #expect(harness.sceneContext.settingsRequest == nil)
      await harness.dismissAllPresented()

      // 3. Account switcher
      harness.coordinator.presentAccountSwitcher()
      await harness.waitUntil {
        harness.coordinator.activeAccountSwitcherController?.presentingViewController != nil
      }
      let switcherVC = try #require(harness.coordinator.activeAccountSwitcherController)
      let switcherPresentation = try #require(switcherVC.presentationController)
      harness.coordinator.presentationControllerDidDismiss(switcherPresentation)
      #expect(!harness.sceneContext.showingAccountSwitcher)
      await harness.dismissAllPresented()

      // 4. Compact copilot
      let copilotRequest = SceneCopilotRequest(context: .general)
      harness.coordinator.presentCompactCopilot(copilotRequest)
      await harness.waitUntil {
        harness.coordinator.activeCopilotController?.presentingViewController != nil
      }
      let copilotVC = try #require(harness.coordinator.activeCopilotController)
      let copilotPresentation = try #require(copilotVC.presentationController)
      harness.coordinator.presentationControllerDidDismiss(copilotPresentation)
      #expect(harness.sceneContext.copilotRequest == nil)
    }

    @Test func zoomTransitionConfiguresPreferredTransitionWithVisibleFABSource() async throws {
      let harness = try await ModalCoordinatorTestHarness.make()
      defer { harness.cleanup() }

      let request = ScenePostComposerRequest()
      SceneComposerPresentationBridge.shared.markZoomTransition(for: request.id)
      defer { SceneComposerPresentationBridge.shared.clear(requestID: request.id) }

      harness.coordinator.presentPostComposer(request)
      await harness.waitUntil {
        harness.coordinator.activeComposerController != nil
      }

      let composerVC = try #require(harness.coordinator.activeComposerController)
      if #available(iOS 26.0, *), !CatbirdUIMotion.isReduceMotionEnabled {
        #expect(composerVC.preferredTransition != nil)
      }
    }

    @Test("a composer grows out of the button that asked for it, even next to the page's own")
    func composerGrowsFromAskingButton() async throws {
      let harness = try await ModalCoordinatorTestHarness.make()
      defer { harness.cleanup() }

      let bridge = SceneComposerPresentationBridge.shared
      let button = UIView()
      let anchor = ComposeZoomSource.Anchor()
      anchor.view = button
      let fromButton = ScenePostComposerRequest()
      bridge.markZoomTransition(for: fromButton.id, from: anchor)
      let fromPage = ScenePostComposerRequest()
      bridge.markZoomTransition(for: fromPage.id)
      defer { bridge.clear(requestID: fromPage.id) }

      let source = try #require(harness.coordinator.composerZoomSource(for: fromButton.id))
      #expect(source() === button)
      // On its way back into the button, the composer asks again after the request is gone.
      bridge.clear(requestID: fromButton.id)
      #expect(source() === button)

      #expect(harness.coordinator.composerZoomSource(for: fromPage.id)?() === harness.fabSourceView)
      #expect(harness.coordinator.composerZoomSource(for: UUID()) == nil)
    }

    @Test(
      "a sheet opened by a link starts at half height",
      arguments: [
        ExternalURLIntent.verifyEmail(code: "code"), .groupChatJoin(code: "code"),
        .encryptedGroupJoin(rawFragment: "code")
      ])
    func linkSheetsStartAtHalfHeight(_ intent: ExternalURLIntent) async throws {
      let harness = try await ModalCoordinatorTestHarness.make()
      defer { harness.cleanup() }

      harness.coordinator.presentExternalIntent(intent)

      let sheet = try #require(harness.coordinator.activeExternalIntentController?.sheetPresentationController)
      #expect(sheet.detents.map(\.identifier) == [.medium, .large])
      #expect(sheet.prefersGrabberVisible)
    }

    @Test func teardownForDismantleDismissesPresentedModalAndClearsRequests() async throws {
      let harness = try await ModalCoordinatorTestHarness.make()
      defer { harness.cleanup() }

      let request = ScenePostComposerRequest(initialText: "Dismiss me")
      harness.coordinator.presentPostComposer(request)
      await harness.waitUntil {
        harness.hostViewController.presentedViewController != nil
          && harness.coordinator.activeComposerController?.isBeingPresented == false
      }

      #expect(harness.sceneContext.postComposerRequest?.id == request.id)
      #expect(!harness.coordinator.isAppLockWithholdingContent)

      harness.coordinator.teardownForDismantle()
      await harness.waitUntil {
        harness.hostViewController.presentedViewController == nil
      }

      #expect(harness.coordinator.activeComposerController == nil)
      #expect(harness.sceneContext.postComposerRequest == nil)
    }
  }

  @MainActor
  private final class ModalCoordinatorTestHarness {
    let window: UIWindow
    let hostViewController: UIViewController
    let fabSourceView: UIView
    let appState: AppState
    let sceneContext: SceneNavigationContext
    let coordinator: CatbirdModalCoordinator

    private init(
      window: UIWindow,
      hostViewController: UIViewController,
      fabSourceView: UIView,
      appState: AppState,
      sceneContext: SceneNavigationContext,
      coordinator: CatbirdModalCoordinator
    ) {
      self.window = window
      self.hostViewController = hostViewController
      self.fabSourceView = fabSourceView
      self.appState = appState
      self.sceneContext = sceneContext
      self.coordinator = coordinator
    }

    static func make() async throws -> ModalCoordinatorTestHarness {
      let scene = try #require(
        UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
      )
      let client = await ATProtoClient(baseURL: ATProtoClient.defaultBaseURL)
      let appState = AppState(
        userDID: "did:plc:modalcoord-\(UUID().uuidString.lowercased())",
        client: client
      )
      let sceneContext = SceneNavigationContext(appState: appState, sceneID: UUID())
      let hostVC = UIViewController()
      let fabSource = UIView(frame: CGRect(x: 310, y: 720, width: 56, height: 56))
      hostVC.view.addSubview(fabSource)

      let window = UIWindow(windowScene: scene)
      window.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
      window.rootViewController = hostVC
      window.isHidden = false
      hostVC.view.layoutIfNeeded()

      let coordinator = CatbirdModalCoordinator(
        hostViewController: hostVC,
        appState: appState,
        appStateManager: AppStateManager.isolatedForTesting(),
        sceneContext: sceneContext,
        environment: CatbirdShellEnvironment(),
        activeFABZoomSource: { [weak fabSource] in fabSource }
      )

      return ModalCoordinatorTestHarness(
        window: window,
        hostViewController: hostVC,
        fabSourceView: fabSource,
        appState: appState,
        sceneContext: sceneContext,
        coordinator: coordinator
      )
    }

    func waitUntil(
      timeoutMilliseconds: Int = 3000,
      condition: @MainActor () -> Bool
    ) async {
      let steps = max(1, timeoutMilliseconds / 20)
      for _ in 0..<steps {
        if condition() {
          return
        }
        try? await Task.sleep(for: .milliseconds(20))
      }
    }

    func dismissAllPresented() async {
      guard self.hostViewController.presentedViewController != nil else { return }
      self.hostViewController.dismiss(animated: false)
      await self.waitUntil {
        self.hostViewController.presentedViewController == nil
      }
    }

    func cleanup() {
      self.hostViewController.dismiss(animated: false)
      self.sceneContext.invalidate()
      self.appState.cleanup()
      self.window.isHidden = true
      self.window.rootViewController = nil
    }
  }
#endif
