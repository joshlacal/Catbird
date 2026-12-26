import LocalAuthentication
import OSLog
import Observation
import Petrel
import SwiftUI

#if os(iOS)
  import UIKit
#elseif os(macOS)
  import AppKit
#endif

/// Owns a stable window identity independently of account content and layout.
@MainActor
@Observable
final class SceneWindowState {
  private static let logger = Logger(subsystem: "blue.catbird", category: "SceneWindowHost")
  let sceneID: UUID
  private(set) var context: SceneNavigationContext?
  var pendingLaunchURL: URL?
  var unauthenticatedStarterPackItem: SceneStarterPackLandingItem?
  private(set) var isDisconnected = false

  @ObservationIgnored private let coordinator: SceneRouteCoordinator
  @ObservationIgnored private var phase: ScenePhase = .inactive
  @ObservationIgnored private var isPresentationAttached = false
  @ObservationIgnored private let feedActivity: SceneFeedActivityRegistration
  @ObservationIgnored private weak var accountState: AppState?
  @ObservationIgnored private let claimedComposerReopen = ClaimedComposerReopen()
  private(set) var starterPackFlowID: UUID?
  @ObservationIgnored private var starterPackResolution: Task<Void, Never>?
  @ObservationIgnored private var lifetimeObservation: SceneWindowLifetimeObservation?
  #if os(iOS)
    @ObservationIgnored private(set) weak var presentingController: UIViewController?
    @ObservationIgnored private(set) weak var hostWindow: UIWindow?
    @ObservationIgnored private(set) var privacyShieldWindow: UIWindow?
    @ObservationIgnored private var privacyShieldHost: UIHostingController<AppLockOverlayWindowRoot>?
    private(set) var appLockWindowMode: SceneAppLockWindowMode = .hidden
    private(set) var isShowingLockScreenWindow = false
    @ObservationIgnored private weak var overlayAppLock: AppLockCoordinator?
    @ObservationIgnored private var overlayBiometryType: LABiometryType = .none
    @ObservationIgnored private var privacyShieldTheme: CatbirdThemeColors = .environmentDefault
  #elseif os(macOS)
    @ObservationIgnored private weak var platformWindow: NSWindow?
  #endif

  init(
    sceneID: UUID = UUID(), coordinator: SceneRouteCoordinator? = nil,
    feedActivity: SceneFeedActivityRegistration? = nil
  ) {
    self.feedActivity = feedActivity ?? SceneFeedActivityRegistration()
    self.sceneID = sceneID
    self.coordinator = coordinator ?? .shared
  }

  /// Account replacement retains the window and its explicitly targeted pending routes.
  func updateAccount(_ appState: AppState?) {
    guard !isDisconnected else { return }
    if let context, !context.isInvalidated, accountState === appState {
      return
    }
    claimedComposerReopen.reopen = nil
    accountState = appState
    guard let appState else {
      feedActivity.replace(with: nil, phase: phase)
      context?.invalidate()
      context = nil
      coordinator.setActive(sceneID: sceneID, isActive: false)
      return
    }

    let context = SceneNavigationContext(appState: appState, sceneID: sceneID)
    // Register replaces and invalidates the old account without disconnecting this window.
    coordinator.register(context)
    self.context = context
    feedActivity.replace(with: context.activityRegistrationID, phase: phase)
    #if os(iOS)
      // Wire UIKit modal dismissal and top VC registration for this scene context.
      configurePlatformContext(context)
    #endif
    refreshActivity()
  }

  func updatePhase(_ phase: ScenePhase) {
    guard !isDisconnected else { return }
    self.phase = phase
    refreshActivity()
    feedActivity.update(phase: phase)
  }

  func setPresentationAttached(_ attached: Bool) {
    isPresentationAttached = attached
    refreshActivity()
  }

  func markFocused() {
    guard !isDisconnected else { return }
    coordinator.markFocused(sceneID: sceneID)
  }

  private func refreshActivity() {
    coordinator.setActive(
      sceneID: sceneID,
      isActive: !isDisconnected && isPresentationAttached && phase == .active
    )
  }

  func retainLaunchURL(_ url: URL) {
    pendingLaunchURL = url
    starterPackResolution?.cancel()
    guard context == nil else { return }
    starterPackResolution = Task { @MainActor [weak self] in
      let handler = URLHandler()
      let uri = await handler.resolveStarterPackURI(from: url)
      guard !Task.isCancelled, let self, !self.isDisconnected,
        self.context == nil, self.pendingLaunchURL == url, let uri
      else { return }
      let item = SceneStarterPackLandingItem(uri: uri)
      self.starterPackFlowID = item.flowID
      self.unauthenticatedStarterPackItem = item
    }
  }

  func clearPendingLaunchURL() {
    starterPackResolution?.cancel()
    starterPackResolution = nil
    pendingLaunchURL = nil
    unauthenticatedStarterPackItem = nil
    starterPackFlowID = nil
  }

  /// A removed handoff stays in this window until its editing session is ready.
  func reopenTransferredComposer(using manager: AppStateManager) {
    guard !isDisconnected, let context, !context.isInvalidated,
      manager.lifecycle.isAuthenticated,
      manager.lifecycle.appState?.userDID == context.accountDID
    else { return }
    if claimedComposerReopen.reopen == nil,
      let envelope = manager.pendingComposerReopen(
        sourceSceneID: sceneID, accountDID: context.accountDID
      )
    {
      claimedComposerReopen.reopen = manager.claimComposerReopen(
        id: envelope.id, sourceSceneID: sceneID, accountDID: context.accountDID
      )
    }
    guard let envelope = claimedComposerReopen.reopen,
      envelope.sourceSceneID == sceneID, envelope.accountDID == context.accountDID
    else { return }
    do {
      let claim = try context.composerEditingSession.beginNew(draft: envelope.draft)
      context.postComposerRequest = ScenePostComposerRequest(editingClaim: claim)
      claimedComposerReopen.reopen = nil
    } catch {
      reportComposerReopenError(error)
    }
  }

  func dismissStarterPackIfOwned() {
    if let starterPackFlowID,
      StarterPackOnboardingManager.shared.pendingContext?.flowID == starterPackFlowID
    {
      StarterPackOnboardingManager.shared.clearPendingContext()
    }
    clearPendingLaunchURL()
  }

  /// Called only by the attached platform window's actual disconnect/close signal.
  func disconnect() {
    guard !isDisconnected else { return }
    isDisconnected = true
    clearPendingLaunchURL()
    coordinator.disconnect(sceneID: sceneID)
    context?.invalidate()
    context = nil
    accountState = nil
    claimedComposerReopen.reopen = nil
    feedActivity.disconnect()
    lifetimeObservation = nil
    #if os(iOS)
      tearDownPrivacyShieldWindow()
    #endif
  }

  #if os(iOS)
    func attach(to window: UIWindow, presenter: UIViewController?) {
      guard !isDisconnected else { return }
      hostWindow = window
      presentingController = presenter
      if let presenter {
        context?.urlHandler.registerTopViewController(presenter)
      }
      if lifetimeObservation?.matches(window) != true {
        lifetimeObservation?.stopObserving()
        lifetimeObservation = SceneWindowLifetimeObservation(
          window: window, owner: self, coordinator: coordinator, feedActivity: feedActivity
        )
        let sessionID = window.windowScene?.session.persistentIdentifier ?? sceneID.uuidString
        window.restorationIdentifier = "Catbird-\(sessionID)"
        window.shouldGroupAccessibilityChildren = true
      }
      setPresentationAttached(true)
      applyPrivacyShieldWindowVisibility()
    }
  #elseif os(macOS)
    func attach(to window: NSWindow) {
      guard !isDisconnected else { return }
      platformWindow = window
      if lifetimeObservation?.matches(window) != true {
        lifetimeObservation?.stopObserving()
        lifetimeObservation = SceneWindowLifetimeObservation(
          window: window, owner: self, coordinator: coordinator, feedActivity: feedActivity
        )
      }
      setPresentationAttached(true)
    }
  #endif
}

extension SceneWindowState {
  // MARK: - App Lock

  /// The window shows a sheet, popover, alert or other presentation that would draw above
  /// an in-window lock screen. Fails closed (true) when the window is unknown.
  var hasModalPresentationForAppLock: Bool {
    #if os(iOS)
      guard let window = hostWindow ?? presentingController?.viewIfLoaded?.window else {
        return true
      }
      return window.rootViewController?.presentedViewController != nil
    #elseif os(macOS)
      guard let window = platformWindow else { return true }
      return window.attachedSheet != nil || (window.childWindows ?? []).contains { $0.isVisible }
    #else
      return true
    #endif
  }

  #if os(iOS)
    /// Shows, updates, or hides the scene-level overlay `UIWindow` above all presented
    /// modals (`UIWindow.Level.alert + 1`) for either the interactive App Lock screen or
    /// the non-interactive App Switcher privacy shield.
    func updateAppLockOverlayWindow(
      mode: SceneAppLockWindowMode,
      appLock: AppLockCoordinator?,
      biometryType: LABiometryType,
      theme: CatbirdThemeColors = .environmentDefault
    ) {
      appLockWindowMode = mode
      if let appLock {
        overlayAppLock = appLock
      }
      overlayBiometryType = biometryType
      privacyShieldTheme = theme
      applyPrivacyShieldWindowVisibility()
    }

    /// Shows or hides a non-interactive scene-level overlay `UIWindow` above all presented
    /// modals (`UIWindow.Level.alert + 1`) so iOS App Switcher snapshots cannot capture open
    /// sheets or full-screen covers during `willResignActive`.
    func updatePrivacyShieldWindow(
      visible: Bool,
      theme: CatbirdThemeColors = .environmentDefault
    ) {
      updateAppLockOverlayWindow(
        mode: visible ? .privacyShield : .hidden,
        appLock: overlayAppLock,
        biometryType: overlayBiometryType,
        theme: theme
      )
    }

    private func applyPrivacyShieldWindowVisibility() {
      guard !isDisconnected else {
        tearDownPrivacyShieldWindow()
        return
      }
      guard appLockWindowMode != .hidden else {
        let shouldRestoreHostKey = privacyShieldWindow?.isKeyWindow == true
        isShowingLockScreenWindow = false
        privacyShieldWindow?.isUserInteractionEnabled = false
        privacyShieldWindow?.isHidden = true
        hostWindow?.isUserInteractionEnabled = true
        hostWindow?.accessibilityElementsHidden = false
        if shouldRestoreHostKey {
          hostWindow?.makeKey()
        }
        return
      }
      let window = hostWindow ?? presentingController?.viewIfLoaded?.window
      guard let windowScene = window?.windowScene else { return }
      let rootView = AppLockOverlayWindowRoot(
        mode: appLockWindowMode,
        appLock: overlayAppLock,
        biometryType: overlayBiometryType,
        theme: privacyShieldTheme
      )
      let isInteractiveLockScreen = appLockWindowMode == .lockScreen
      if let existing = privacyShieldWindow, existing.windowScene === windowScene {
        privacyShieldHost?.rootView = rootView
        existing.windowLevel = .alert + 1
        existing.isUserInteractionEnabled = isInteractiveLockScreen
        configureOverlayPresentation(existing, host: window, isInteractiveLockScreen: isInteractiveLockScreen)
        existing.layoutIfNeeded()
        return
      }
      tearDownPrivacyShieldWindow(preservingRequestedMode: true)
      let shieldWindow = UIWindow(windowScene: windowScene)
      shieldWindow.windowLevel = .alert + 1
      shieldWindow.isUserInteractionEnabled = isInteractiveLockScreen
      shieldWindow.backgroundColor = .clear
      let hosting = UIHostingController(rootView: rootView)
      hosting.view.backgroundColor = .clear
      shieldWindow.rootViewController = hosting
      privacyShieldWindow = shieldWindow
      privacyShieldHost = hosting
      configureOverlayPresentation(shieldWindow, host: window, isInteractiveLockScreen: isInteractiveLockScreen)
      shieldWindow.layoutIfNeeded()
    }

    private func configureOverlayPresentation(
      _ overlayWindow: UIWindow,
      host: UIWindow?,
      isInteractiveLockScreen: Bool
    ) {
      if isInteractiveLockScreen {
        host?.endEditing(true)
        host?.isUserInteractionEnabled = false
        host?.accessibilityElementsHidden = true
        overlayWindow.makeKeyAndVisible()
        isShowingLockScreenWindow = true
      } else {
        let shouldRestoreHostKey = overlayWindow.isKeyWindow
        isShowingLockScreenWindow = false
        overlayWindow.isHidden = false
        host?.isUserInteractionEnabled = true
        host?.accessibilityElementsHidden = false
        if shouldRestoreHostKey {
          host?.makeKey()
        }
      }
    }

    private func tearDownPrivacyShieldWindow(preservingRequestedMode: Bool = false) {
      if !preservingRequestedMode {
        appLockWindowMode = .hidden
        overlayAppLock = nil
      }
      isShowingLockScreenWindow = false
      let shouldRestoreHostKey = privacyShieldWindow?.isKeyWindow == true
      privacyShieldWindow?.isHidden = true
      privacyShieldWindow?.rootViewController = nil
      privacyShieldWindow = nil
      privacyShieldHost = nil
      hostWindow?.isUserInteractionEnabled = true
      hostWindow?.accessibilityElementsHidden = false
      if shouldRestoreHostKey {
        hostWindow?.makeKey()
      }
    }
  #endif

  /// Drops keyboard focus so typing cannot reach content concealed under the lock screen.
  func resignKeyboardFocusForAppLock() {
    #if os(iOS)
      (hostWindow ?? presentingController?.viewIfLoaded?.window)?.endEditing(true)
    #elseif os(macOS)
      platformWindow?.makeFirstResponder(nil)
    #endif
  }
}

extension SceneWindowState {
  fileprivate func reportComposerReopenError(_ error: Error) {
    Self.logger.error(
      "Failed to reopen transferred composer draft: \(error.localizedDescription, privacy: .public)"
    )
    if let message = UserFacingError.message(
      for: error,
      action: String(
        localized: "open your draft",
        comment: "Action phrase when reopening a transferred composer draft fails"
      )
    ) {
      accountState?.toastManager.show(
        ToastItem(message: message, icon: "exclamationmark.triangle.fill")
      )
    }
  }
}

enum SceneAppLockWindowMode: Equatable {
  case hidden
  case privacyShield
  case lockScreen
}

#if os(iOS)
  private struct AppLockOverlayWindowRoot: View {
    let mode: SceneAppLockWindowMode
    let appLock: AppLockCoordinator?
    let biometryType: LABiometryType
    let theme: CatbirdThemeColors

    var body: some View {
      Group {
        if mode == .lockScreen, let appLock {
          AppLockOverlay(appLock: appLock, biometryType: biometryType)
        } else {
          AppLockPrivacyShield()
        }
      }
      .environment(\.catbirdTheme, theme)
    }
  }
#endif

struct SceneStarterPackLandingItem: Identifiable {
  let flowID = UUID()
  let uri: ATProtocolURI
  var id: UUID { flowID }
}

/// SwiftUI can reevaluate its Scene modifier more than once for a single phase.
/// The shared lifecycle owner must not restart the same resume/suspension generation.
@MainActor
final class SceneApplicationPhaseObservation {
  static let shared = SceneApplicationPhaseObservation()
  private var lastPhase: ScenePhase?

  func accept(_ phase: ScenePhase) -> Bool {
    guard lastPhase != phase else { return false }
    lastPhase = phase
    return true
  }
}

/// SceneStorage preserves each window's draft-recovery identity across app launches.
struct CatbirdWindowRoot<Content: View>: View {
  let appStateManager: AppStateManager
  let onOpenURL: (URL, SceneWindowState) -> Void
  let onAccountReady: (SceneWindowState) -> Void
  @ViewBuilder var content: (SceneWindowState) -> Content
  @SceneStorage("catbird.sceneID.v1") private var storedSceneID = UUID().uuidString
  @State private var invalidStorageFallback = UUID()

  private var sceneID: UUID { UUID(uuidString: storedSceneID) ?? invalidStorageFallback }

  var body: some View {
    CatbirdWindowContentRoot(
      sceneID: sceneID, appStateManager: appStateManager,
      onOpenURL: onOpenURL, onAccountReady: onAccountReady, content: content
    )
    .id(sceneID)
    .modifier(WindowThemeModifier(account: appStateManager.lifecycle.appState))
    .onAppear {
      if UUID(uuidString: storedSceneID) == nil {
        storedSceneID = invalidStorageFallback.uuidString
      }
    }
  }
}

/// The theme a window starts from: the one its account chose or, while nobody is signed in, Catbird's own in the
/// phone's look. The sign-in, loading and lock screens get theirs from nowhere else.
private struct WindowThemeModifier: ViewModifier {
  let account: AppState?
  @Environment(\.colorScheme) private var colorScheme
  @Environment(\.colorSchemeContrast) private var colorSchemeContrast

  func body(content: Content) -> some View {
    let accessibilityPolicy = account?.appSettings.accessibilityPolicy ?? .systemDefault
    let theme = CatbirdThemeColors.resolve(
      themeManager: account?.themeManager,
      colorScheme: colorScheme,
      contrast: accessibilityPolicy.effectiveColorSchemeContrast(systemContrast: colorSchemeContrast)
    )
    content.environment(\.catbirdTheme, theme)
  }
}

/// The @State owner is created inside the persisted window identity boundary.
private struct CatbirdWindowContentRoot<Content: View>: View {
  let appStateManager: AppStateManager
  let onOpenURL: (URL, SceneWindowState) -> Void
  let onAccountReady: (SceneWindowState) -> Void
  @ViewBuilder var content: (SceneWindowState) -> Content
  @State private var scene: SceneWindowState
  /// A link opened while App Lock hides this window, handled after unlock.
  @State private var urlDeferredByAppLock: URL?
  @Environment(\.scenePhase) private var scenePhase
  @Environment(\.catbirdTheme) private var catbirdTheme

  init(
    sceneID: UUID,
    appStateManager: AppStateManager,
    onOpenURL: @escaping (URL, SceneWindowState) -> Void,
    onAccountReady: @escaping (SceneWindowState) -> Void,
    @ViewBuilder content: @escaping (SceneWindowState) -> Content
  ) {
    self.appStateManager = appStateManager
    self.onOpenURL = onOpenURL
    self.onAccountReady = onAccountReady
    self.content = content
    self._scene = State(initialValue: SceneWindowState(sceneID: sceneID))
  }

  var body: some View {
    lockGatedContent
      .environment(appStateManager)
      .background {
        SceneWindowAnchor(owner: scene)
          .frame(width: 0, height: 0)
          .accessibilityHidden(true)
      }
      .onChange(of: appStateManager.lifecycle.appState.map(ObjectIdentifier.init), initial: true) { _, _ in
        // Lifecycle equality compares DIDs; a fresh service container for the same
        // account must still replace the context that captured the previous one.
        scene.updateAccount(appStateManager.lifecycle.appState)
        guard !isContentLocked else { return }
        onAccountReady(scene)
        scene.reopenTransferredComposer(using: appStateManager)
        // A share-extension or Siri draft saved while signed out (or before restore) opens now.
        IncomingSharedDraftHandler.importIfAvailable(preferredSceneID: scene.sceneID)
      }
      .onChange(of: appStateManager.pendingComposerReopenRevision, initial: true) { _, _ in
        guard !isContentLocked else { return }
        scene.reopenTransferredComposer(using: appStateManager)
      }
      .onChange(of: scenePhase, initial: true) { oldPhase, phase in
        scene.updatePhase(phase)
        if oldPhase != .background && phase == .background,
          let accountDID = scene.context?.accountDID, !accountDID.isEmpty
        {
          AskCatbirdSettings.shared.recordFeedVisit(for: accountDID)
        }
        if phase == .active, !isContentLocked {
          scene.reopenTransferredComposer(using: appStateManager)
          // Drafts handed over by the share extension while Catbird was in the background.
          IncomingSharedDraftHandler.importIfAvailable(preferredSceneID: scene.sceneID)
        }
      }
      .onOpenURL { url in
        scene.markFocused()
        // A link must not route (and present sheets) into content hidden by App Lock.
        // It is handled once the app is unlocked.
        if isContentLocked {
          urlDeferredByAppLock = url
        } else {
          onOpenURL(url, scene)
        }
      }
      .onChange(of: isContentLocked, initial: true) { oldLocked, locked in
        if locked {
          scene.resignKeyboardFocusForAppLock()
        } else {
          if oldLocked {
            onAccountReady(scene)
          }
          if let url = urlDeferredByAppLock {
            urlDeferredByAppLock = nil
            onOpenURL(url, scene)
          }
          scene.reopenTransferredComposer(using: appStateManager)
          IncomingSharedDraftHandler.importIfAvailable(preferredSceneID: scene.sceneID)
        }
      }
      .onChange(of: desiredAppLockWindowMode, initial: true) { _, mode in
        #if os(iOS)
          scene.updateAppLockOverlayWindow(
            mode: mode,
            appLock: appStateManager.appLock,
            biometryType: appStateManager.authentication.biometricType,
            theme: catbirdTheme
          )
        #endif
      }
      .onChange(of: catbirdTheme) { _, theme in
        #if os(iOS)
          scene.updateAppLockOverlayWindow(
            mode: desiredAppLockWindowMode,
            appLock: appStateManager.appLock,
            biometryType: appStateManager.authentication.biometricType,
            theme: theme
          )
        #endif
      }
      .onChange(of: appStateManager.authentication.biometricType) { _, biometryType in
        #if os(iOS)
          scene.updateAppLockOverlayWindow(
            mode: desiredAppLockWindowMode,
            appLock: appStateManager.appLock,
            biometryType: biometryType,
            theme: catbirdTheme
          )
        #endif
      }
  }

  private var isContentLocked: Bool {
    appStateManager.appLock.shouldWithholdContent(for: appStateManager.lifecycle)
  }

  private var isPrivacyShieldActive: Bool {
    appStateManager.appLock.shouldShowPrivacyShield(for: appStateManager.lifecycle)
  }

  private var shouldShowPrivacyShieldWindow: Bool {
    let appLock = appStateManager.appLock
    guard appLock.isEnabled, appLock.isPrivacyShieldActive else { return false }
    if case .unauthenticated = appStateManager.lifecycle { return false }
    return true
  }

  private var desiredAppLockWindowMode: SceneAppLockWindowMode {
    if isContentLocked {
      return .lockScreen
    }
    if shouldShowPrivacyShieldWindow {
      return .privacyShield
    }
    return .hidden
  }

  /// App Lock is enforced here, at the root of every window (main, compose, settings),
  /// so no scene can show account content while the app is locked. Before the first
  /// unlock of the process the content is never mounted (no data loads, no first-frame
  /// leak). After that a relock keeps it mounted, with the same identity, but concealed
  /// under the lock screen, so text typed in a compose or settings window survives.
  private var lockGatedContent: some View {
    #if os(iOS)
      let windowHasModalPresentation = false
    #else
      let windowHasModalPresentation = isContentLocked && scene.hasModalPresentationForAppLock
    #endif
    let presentation = appStateManager.appLock.contentPresentation(
      for: appStateManager.lifecycle,
      windowHasModalPresentation: windowHasModalPresentation
    )
    let showPrivacyShield = presentation == .visible && isPrivacyShieldActive
    return ZStack {
      if presentation != .withheld {
        content(scene)
          .appLockConcealed(presentation == .concealed || showPrivacyShield)
      }
      if presentation != .visible {
        #if os(iOS)
          if scene.isShowingLockScreenWindow {
            AppLockPrivacyShield()
          } else {
            AppLockOverlay(
              appLock: appStateManager.appLock,
              biometryType: appStateManager.authentication.biometricType
            )
          }
        #else
          AppLockOverlay(
            appLock: appStateManager.appLock,
            biometryType: appStateManager.authentication.biometricType
          )
        #endif
      } else if showPrivacyShield {
        AppLockPrivacyShield()
      }
    }
  }
}

/// Transient presentation metadata for `ScenePostComposerRequest` (captured camera media and
/// FAB zoom-transition participation) so all composer entry points share one `.sheet` host.
@MainActor
final class SceneComposerPresentationBridge {
  static let shared = SceneComposerPresentationBridge()

  #if os(iOS)
    private var capturedMediaByRequestID: [UUID: CapturedMedia] = [:]
    private var zoomAnchorsByRequestID: [UUID: ComposeZoomSource.Anchor] = [:]
  #endif
  private var zoomTransitionRequestIDs: Set<UUID> = []

  #if os(iOS)
    func registerCapturedMedia(_ media: CapturedMedia, for requestID: UUID) {
      capturedMediaByRequestID[requestID] = media
    }

    func capturedMedia(for requestID: UUID) -> CapturedMedia? {
      capturedMediaByRequestID[requestID]
    }

    /// The composer grows out of the button at `anchor`, not out of the page's own compose button.
    func markZoomTransition(for requestID: UUID, from anchor: ComposeZoomSource.Anchor) {
      markZoomTransition(for: requestID)
      zoomAnchorsByRequestID[requestID] = anchor
    }

    func zoomAnchor(for requestID: UUID) -> ComposeZoomSource.Anchor? {
      zoomAnchorsByRequestID[requestID]
    }
  #endif

  func markZoomTransition(for requestID: UUID) {
    zoomTransitionRequestIDs.insert(requestID)
  }

  func usesZoomTransition(for requestID: UUID) -> Bool {
    zoomTransitionRequestIDs.contains(requestID)
  }

  func clear(requestID: UUID) {
    #if os(iOS)
      capturedMediaByRequestID.removeValue(forKey: requestID)
      zoomAnchorsByRequestID.removeValue(forKey: requestID)
    #endif
    zoomTransitionRequestIDs.remove(requestID)
  }
}

/// Account services remain shared; only the navigation/presentation environment is local.
struct SceneNavigationHost<Content: View>: View {
  let appState: AppState
  let appStateManager: AppStateManager
  @Bindable var context: SceneNavigationContext
  var usesSwiftUIModalSheets: Bool = true
  @ViewBuilder var content: () -> Content
  @State private var composerDetent: PresentationDetent = .large
  @Namespace private var composeTransitionNamespace

  var body: some View {
    content()
      .id(context.activityRegistrationID)
      .applyAppStateEnvironment(appState)
      .environment(appStateManager)
      .environment(context)
      .environment(\.composerTransitionNamespace, composeTransitionNamespace)
      .modifier(
        SceneSwiftUIModalSheetsModifier(
          enabled: usesSwiftUIModalSheets,
          appState: appState,
          appStateManager: appStateManager,
          context: context,
          composerDetent: $composerDetent,
          composeTransitionNamespace: composeTransitionNamespace,
          composerSheetContent: composerSheetContent
        )
      )
      .task(id: pendingCopilotTaskID) {
        guard !isContentLocked else { return }
        guard context.pendingCopilotRoute != nil else { return }
        guard let pending = context.consumePendingCopilotRoute() else { return }
        guard
          AskCatbirdSceneRoutePolicy.canDeliverCopilotRoute(
            isCopilotAvailable: CopilotAvailability.isAvailable,
            appStateUserDID: appState.userDID,
            sceneAccountDID: context.accountDID,
            isAccountSwitchSuspended: appState.isAccountSwitchSuspended,
            allowsGeneralContent: appState.ageAccess.allows(.generalContent)
          )
        else { return }
        switch AskCatbirdSceneRoutePolicy.deliveryPlan(
          prompt: pending.prompt,
          attachedURL: pending.attachedURL
        ) {
        case .present(let initialPrompt, let autoSend):
          context.presentCopilot(
            context: .general,
            initialPrompt: initialPrompt,
            autoSend: autoSend
          )
        case .reject:
          break
        }
      }
      .platformAgePresentation(appState: appState, manager: appStateManager, context: context)
  }

  private var isContentLocked: Bool {
    appStateManager.appLock.shouldWithholdContent(for: appStateManager.lifecycle)
  }

  private var pendingCopilotTaskID: String {
    "\(context.pendingCopilotRoute?.id.uuidString ?? "none")-\(isContentLocked)"
  }

  @ViewBuilder
  private func composerSheetContent(for request: ScenePostComposerRequest) -> some View {
    PlatformAgeProtectedContent(operation: .generalContent) {
      #if os(iOS)
        if let media = SceneComposerPresentationBridge.shared.capturedMedia(for: request.id) {
          PostComposerViewUIKit(
            initialCapturedMedia: media,
            appState: appState,
            editingSession: context.composerEditingSession,
            editingClaim: request.editingClaim
          )
        } else {
          PostComposerViewUIKit(
            parentPost: request.parentPost,
            quotedPost: request.quotedPost,
            destination: request.destination,
            initialText: request.initialText,
            appState: appState,
            editingSession: context.composerEditingSession,
            editingClaim: request.editingClaim
          )
        }
      #else
        PostComposerViewUIKit(
          parentPost: request.parentPost,
          quotedPost: request.quotedPost,
          destination: request.destination,
          initialText: request.initialText,
          appState: appState,
          editingSession: context.composerEditingSession,
          editingClaim: request.editingClaim
        )
      #endif
    }
  }
}

private struct SceneComposerZoomTransitionModifier: ViewModifier {
  let enabled: Bool
  let sourceID: String
  let namespace: Namespace.ID

  func body(content: Content) -> some View {
    content.applyComposerNavigationTransition(
      enabled: enabled,
      sourceID: sourceID,
      namespace: namespace
    )
  }
}

private struct SceneSwiftUIModalSheetsModifier<ComposerContent: View>: ViewModifier {
  let enabled: Bool
  let appState: AppState
  let appStateManager: AppStateManager
  @Bindable var context: SceneNavigationContext
  @Binding var composerDetent: PresentationDetent
  let composeTransitionNamespace: Namespace.ID
  let composerSheetContent: (ScenePostComposerRequest) -> ComposerContent

  @ViewBuilder func body(content: Content) -> some View {
    if enabled {
      content
        .sheet(item: $context.postComposerRequest) { request in
          composerSheetContent(request)
            .id(request.id)
            .applyAppStateEnvironment(appState).environment(appStateManager).environment(context)
            .toastContainer(using: appState.toastManager).presentationDragIndicator(.visible)
            .presentationDetents(request.parentPost == nil ? [.large] : [.medium, .large], selection: $composerDetent)
            .modifier(
              SceneComposerZoomTransitionModifier(
                enabled: SceneComposerPresentationBridge.shared.usesZoomTransition(for: request.id),
                sourceID: "compose",
                namespace: composeTransitionNamespace
              )
            )
            .modifier(SceneComposerSheetFrameModifier())
        }
        .onChange(of: context.postComposerRequest?.id) { oldID, _ in
          composerDetent = .large
          if let oldID { SceneComposerPresentationBridge.shared.clear(requestID: oldID) }
        }
        .sheet(item: $context.settingsRequest) {
          SettingsView(initialTarget: $0.route.target)
            .applyAppStateEnvironment(appState)
            .environment(appStateManager)
            .environment(context)
        }
        .sheet(isPresented: $context.showingAccountSwitcher) {
          AccountSwitcherView()
            .applyAppStateEnvironment(appState)
            .environment(appStateManager)
            .environment(context)
            .catbirdSheetChrome(detents: [.medium, .large])
        }
        .modifier(
          SceneCopilotPresentationModifier(
            appState: appState,
            appStateManager: appStateManager,
            context: context
          )
        )
    } else {
      content
    }
  }
}

private struct SceneComposerSheetFrameModifier: ViewModifier {
  func body(content: Content) -> some View {
    #if os(macOS)
      content.frame(minWidth: 520, idealWidth: 620, minHeight: 420, idealHeight: 520)
    #else
      content
    #endif
  }
}

/// Pure policy for delivering OS-initiated Ask Catbird routes (`AskCatbirdIntent`,
/// `AskCatbirdAboutURLIntent`) inside an authenticated scene.
enum AskCatbirdSceneRoutePolicy {
  enum DeliveryPlan: Equatable, Sendable {
    case present(initialPrompt: String?, autoSend: Bool)
    case reject
  }

  static func canDeliverCopilotRoute(
    isCopilotAvailable: Bool,
    appStateUserDID: String,
    sceneAccountDID: String,
    isAccountSwitchSuspended: Bool,
    allowsGeneralContent: Bool
  ) -> Bool {
    isCopilotAvailable
      && !appStateUserDID.isEmpty
      && appStateUserDID == sceneAccountDID
      && !isAccountSwitchSuspended
      && allowsGeneralContent
  }

  static func deliveryPlan(prompt: String?, attachedURL: URL?) -> DeliveryPlan {
    let trimmedPrompt = prompt?.trimmingCharacters(in: .whitespacesAndNewlines)
    let normalizedPrompt = trimmedPrompt?.isEmpty == false ? trimmedPrompt : nil

    let validatedURL: URL?
    if let attachedURL {
      guard let safeURL = try? WebFetchURLPolicy.validate(attachedURL) else {
        return .reject
      }
      validatedURL = safeURL
    } else {
      validatedURL = nil
    }

    if let validatedURL {
      let composed: String
      if let normalizedPrompt {
        composed = "\(normalizedPrompt)\n\n\(validatedURL.absoluteString)"
      } else {
        composed = String(
          localized: "Tell me about \(validatedURL.absoluteString)",
          comment: "Initial Ask Catbird prompt when opened with a link from Shortcuts or Siri."
        )
      }
      return .present(initialPrompt: composed, autoSend: true)
    }

    if let normalizedPrompt {
      return .present(initialPrompt: normalizedPrompt, autoSend: true)
    }

    return .present(initialPrompt: nil, autoSend: false)
  }
}

/// Hosts Ask Catbird once per scene on iOS/iPadOS:
/// - Wide iPadOS (`horizontalSizeClass == .regular && width >= 800`): native trailing `.inspector` + hardware `⌘K`.
/// - Compact iOS / narrow iPad Split View: `.sheet` with `.catbirdSheetChrome(detents: [.medium, .large])`.
/// On macOS, `MacOSMainView` hosts the native window `.inspector` directly.
private struct SceneCopilotPresentationModifier: ViewModifier {
  let appState: AppState
  let appStateManager: AppStateManager
  @Bindable var context: SceneNavigationContext

  #if os(iOS)
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @State private var hasInspectorWidth = false

    private var usesInspector: Bool {
      horizontalSizeClass == .regular && hasInspectorWidth
    }

    private var canOpenAskCatbird: Bool {
      CopilotAvailability.isAvailable
        && !appState.userDID.isEmpty
        && appState.ageAccess.allows(.generalContent)
        && !appStateManager.appLock.shouldWithholdContent(for: appStateManager.lifecycle)
    }

    private var sheetRequestBinding: Binding<SceneCopilotRequest?> {
      Binding(
        get: { usesInspector ? nil : context.copilotRequest },
        set: { newValue in
          if !usesInspector {
            context.copilotRequest = newValue
          }
        }
      )
    }

    private var inspectorPresentedBinding: Binding<Bool> {
      Binding(
        get: { usesInspector && context.copilotRequest != nil },
        set: { isPresented in
          if !isPresented && usesInspector {
            context.copilotRequest = nil
          }
        }
      )
    }
  #endif

  func body(content: Content) -> some View {
    #if os(iOS)
      let isRegularHorizontalSizeClass = horizontalSizeClass == .regular
      content
        .onGeometryChange(for: Bool.self) { proxy in
          isRegularHorizontalSizeClass
            && AdaptiveDetailLayout.usesCopilotInspector(
              horizontalSizeClass: .regular,
              width: proxy.size.width
            )
        } action: { newValue in
          if hasInspectorWidth != newValue {
            hasInspectorWidth = newValue
          }
        }
        .background {
          if canOpenAskCatbird {
            Button("Ask Catbird") {
              if context.copilotRequest != nil {
                context.copilotRequest = nil
              } else {
                context.presentCopilot(context: .general)
              }
            }
            .keyboardShortcut("k", modifiers: .command)
            .opacity(0)
            .frame(width: 0, height: 0)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
          }
        }
        .sheet(item: sheetRequestBinding) { request in
          copilotContent(for: request, isInspector: false)
            .catbirdSheetChrome(detents: [.medium, .large], prefersLiquidGlass: true)
        }
        .inspector(isPresented: inspectorPresentedBinding) {
          Group {
            if let request = context.copilotRequest {
              copilotContent(for: request, isInspector: true)
            }
          }
          .inspectorColumnWidth(min: 340, ideal: 380, max: 480)
        }
    #else
      content
    #endif
  }

  #if os(iOS)
    @ViewBuilder
    private func copilotContent(for request: SceneCopilotRequest, isInspector: Bool) -> some View {
      PlatformAgeProtectedContent(operation: .generalContent) {
        CatbirdCopilotSheet(
          requestID: request.id,
          context: request.context,
          contextPreview: request.contextPreview,
          offeredContext: request.offeredContext,
          initialPrompt: request.initialPrompt,
          autoSend: request.autoSend,
          seedTurns: request.seedTurns,
          isInspector: isInspector,
          onCloseInspector: isInspector ? { context.copilotRequest = nil } : nil,
          imageModerationSource: request.imageModerationSource,
          onConfirmedAction: request.onConfirmedAction,
          onDedicatedAction: request.onDedicatedAction
        )
      }
      .applyAppStateEnvironment(appState)
      .environment(appStateManager)
      .environment(context)
      .toastContainer(using: appState.toastManager)
    }
  #endif
}

#if os(iOS)
  struct SceneWindowAnchor: UIViewRepresentable {
    let owner: SceneWindowState

    func makeUIView(context: Context) -> SceneWindowAnchorView {
      let view = SceneWindowAnchorView()
      view.isUserInteractionEnabled = false
      view.owner = owner
      return view
    }

    func updateUIView(_ uiView: SceneWindowAnchorView, context: Context) {
      uiView.owner = owner
      uiView.scheduleAttachToWindow()
    }
  }

  final class SceneWindowAnchorView: UIView {
    weak var owner: SceneWindowState?
    private var isAttachUpdateScheduled = false
    private var didAttachToWindow = false

    override func didMoveToWindow() {
      super.didMoveToWindow()
      scheduleAttachToWindow()
    }

    /// Defer attachment off SwiftUI's view-update pass so draining queued routes
    /// never mutates `@State` or `@Observable` state during `updateUIView` or
    /// `didMoveToWindow`.
    func scheduleAttachToWindow() {
      guard !isAttachUpdateScheduled else { return }
      isAttachUpdateScheduled = true
      let capturedOwner = owner
      let wasAttached = didAttachToWindow
      Task { @MainActor [weak self, weak capturedOwner] in
        if let self {
          self.isAttachUpdateScheduled = false
          self.attachToWindow()
        } else if wasAttached {
          capturedOwner?.setPresentationAttached(false)
        }
      }
    }

    private func attachToWindow() {
      guard let window else {
        didAttachToWindow = false
        owner?.setPresentationAttached(false)
        return
      }
      var responder: UIResponder? = self
      var presenter: UIViewController?
      while let current = responder {
        if let controller = current as? UIViewController,
          controller.viewIfLoaded?.window === window
        {
          presenter = controller
          break
        }
        responder = current.next
      }
      didAttachToWindow = true
      owner?.attach(to: window, presenter: presenter ?? window.rootViewController)
    }
  }
#elseif os(macOS)
  struct SceneWindowAnchor: NSViewRepresentable {
    let owner: SceneWindowState

    func makeNSView(context: Context) -> SceneWindowAnchorView {
      let view = SceneWindowAnchorView()
      view.owner = owner
      return view
    }

    func updateNSView(_ nsView: SceneWindowAnchorView, context: Context) {
      nsView.owner = owner
      nsView.scheduleAttachToWindow()
    }
  }

  final class SceneWindowAnchorView: NSView {
    weak var owner: SceneWindowState?
    private var isAttachUpdateScheduled = false
    private var didAttachToWindow = false

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      scheduleAttachToWindow()
    }

    /// Defer attachment off SwiftUI's view-update pass so draining queued routes
    /// never mutates `@State` or `@Observable` state during `updateNSView` or
    /// `viewDidMoveToWindow`.
    func scheduleAttachToWindow() {
      guard !isAttachUpdateScheduled else { return }
      isAttachUpdateScheduled = true
      let capturedOwner = owner
      let wasAttached = didAttachToWindow
      Task { @MainActor [weak self, weak capturedOwner] in
        if let self {
          self.isAttachUpdateScheduled = false
          self.attachToWindow()
        } else if wasAttached {
          capturedOwner?.setPresentationAttached(false)
        }
      }
    }

    private func attachToWindow() {
      guard let window else {
        didAttachToWindow = false
        owner?.setPresentationAttached(false)
        return
      }
      didAttachToWindow = true
      owner?.attach(to: window)
    }
  }
#endif

/// Survives transient view detachment; only the platform close event disconnects a scene.
/// The close observer retains this object until that event, then removes its own tokens.
@MainActor
private final class SceneWindowLifetimeObservation {
  private weak var owner: SceneWindowState?
  private let sceneID: UUID
  private let coordinator: SceneRouteCoordinator
  private let feedActivity: SceneFeedActivityRegistration
  private var observers: [NSObjectProtocol] = []
  #if os(iOS)
    private weak var window: UIWindow?

    init(
      window: UIWindow, owner: SceneWindowState, coordinator: SceneRouteCoordinator,
      feedActivity: SceneFeedActivityRegistration
    ) {
      self.window = window
      self.owner = owner
      self.sceneID = owner.sceneID
      self.coordinator = coordinator
      self.feedActivity = feedActivity
      if let windowScene = window.windowScene {
        observers.append(
          NotificationCenter.default.addObserver(
            forName: UIScene.didDisconnectNotification, object: windowScene, queue: .main
          ) { [self] _ in
            MainActor.assumeIsolated { self.didDisconnect() }
          })
      }
      observers.append(
        NotificationCenter.default.addObserver(
          forName: UIWindow.didBecomeKeyNotification, object: window, queue: .main
        ) { [weak owner] _ in
          MainActor.assumeIsolated { owner?.markFocused() }
        })
    }

    func matches(_ window: UIWindow) -> Bool { self.window === window }
  #elseif os(macOS)
    private weak var window: NSWindow?

    init(
      window: NSWindow, owner: SceneWindowState, coordinator: SceneRouteCoordinator,
      feedActivity: SceneFeedActivityRegistration
    ) {
      self.window = window
      self.owner = owner
      self.sceneID = owner.sceneID
      self.coordinator = coordinator
      self.feedActivity = feedActivity
      observers.append(
        NotificationCenter.default.addObserver(
          forName: NSWindow.willCloseNotification, object: window, queue: .main
        ) { [self] _ in
          MainActor.assumeIsolated { self.didDisconnect() }
        })
      observers.append(
        NotificationCenter.default.addObserver(
          forName: NSWindow.didBecomeKeyNotification, object: window, queue: .main
        ) { [weak owner] _ in
          MainActor.assumeIsolated { owner?.markFocused() }
        })
    }

    func matches(_ window: NSWindow) -> Bool { self.window === window }
  #endif

  private func didDisconnect() {
    if let owner {
      owner.disconnect()
    } else {
      coordinator.disconnect(sceneID: sceneID)
      feedActivity.disconnect()
    }
    stopObserving()
  }

  func stopObserving() {
    for observer in observers {
      NotificationCenter.default.removeObserver(observer)
    }
    observers.removeAll()
  }
}
