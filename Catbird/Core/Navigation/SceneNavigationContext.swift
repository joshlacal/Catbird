import Foundation
import Observation
import Petrel

struct ScenePostComposerRequest: Identifiable {
  let id: UUID
  let initialText: String?
  let parentPost: AppBskyFeedDefs.PostView?
  let quotedPost: AppBskyFeedDefs.PostView?
  /// The audience the composer opens locked to. A reply to a Circle post stays in that Circle.
  let destination: CircleDestination
  let editingClaim: ComposerDraftClaim?

  init(
    id: UUID = UUID(),
    initialText: String? = nil,
    parentPost: AppBskyFeedDefs.PostView? = nil,
    quotedPost: AppBskyFeedDefs.PostView? = nil,
    destination: CircleDestination = .public,
    editingClaim: ComposerDraftClaim? = nil
  ) {
    self.id = id
    self.initialText = initialText
    self.parentPost = parentPost
    self.quotedPost = quotedPost
    self.destination = destination
    self.editingClaim = editingClaim
  }
}

/// A request to open the Settings sheet at a specific screen (for example from a bsky.app/settings link).
struct SceneSettingsRequest: Identifiable {
  let id = UUID()
  let route: SettingsRoute
}

/// A unified request to present Ask Catbird inside the active scene's sheet (compact)
/// or trailing inspector (macOS / wide iPadOS).
struct SceneCopilotRequest: Identifiable {
  let id: UUID
  let context: CopilotContext
  let contextPreview: AskCatbirdContextPreview?
  /// What the person was looking at when they opened Ask Catbird, offered above the
  /// composer for them to attach. Ask Catbird starts without it.
  let offeredContext: CopilotContext?
  let initialPrompt: String?
  let autoSend: Bool
  let seedTurns: [CopilotStoredTurn]
  let imageModerationSource: CopilotImageModerationSource?
  let onConfirmedAction: ((CopilotProposal) async throws -> Void)?
  let onDedicatedAction: ((CopilotProposal) -> Void)?

  init(
    id: UUID = UUID(),
    context: CopilotContext,
    contextPreview: AskCatbirdContextPreview? = nil,
    offeredContext: CopilotContext? = nil,
    initialPrompt: String? = nil,
    autoSend: Bool = false,
    seedTurns: [CopilotStoredTurn] = [],
    imageModerationSource: CopilotImageModerationSource? = nil,
    onConfirmedAction: ((CopilotProposal) async throws -> Void)? = nil,
    onDedicatedAction: ((CopilotProposal) -> Void)? = nil
  ) {
    self.id = id
    self.context = context
    self.contextPreview = contextPreview
    self.offeredContext = offeredContext
    self.initialPrompt = initialPrompt
    self.autoSend = autoSend
    self.seedTurns = seedTurns
    self.imageModerationSource = imageModerationSource
    self.onConfirmedAction = onConfirmedAction
    self.onDedicatedAction = onDedicatedAction
  }
}

/// A pending OS-initiated route (AppIntent / Shortcut / Spotlight) asking the active
/// scene to open Ask Catbird once `SceneWindowHost` checks signed-in & age-access gates.
struct ScenePendingCopilotRoute: Identifiable, Equatable, Sendable {
  let id: UUID
  let prompt: String?
  let attachedURL: URL?

  init(id: UUID = UUID(), prompt: String? = nil, attachedURL: URL? = nil) {
    self.id = id
    self.prompt = prompt
    self.attachedURL = attachedURL
  }
}

/// Navigation and presentation state for one authenticated account in one scene.
@MainActor
@Observable
final class SceneNavigationContext {
  let accountDID: String
  let sceneID: UUID
  /// Distinguishes replacement account contexts for asynchronous service lifecycle updates.
  let activityRegistrationID = UUID()
  let navigationManager: AppNavigationManager
  let urlHandler: URLHandler
  let composerEditingSession: SceneComposerEditingSession
  let feedViewportStore: FeedViewportStore
  let activeTileCoordinator = ActiveTileCoordinator()
  let dockedThreadState = DockedThreadState()
  let pinnedDetailState = PinnedDetailPaneState()

  /// Whether the active wide container (iPadOS split or macOS window) is >= 800pt and eligible for pinning.
  var canPinDetailPane = false
  /// Whether the active container currently has a pinned detail column.
  var isDetailPanePinned = false

  var pendingSearchRequest: AppState.SearchRequest?
  var tabTappedAgain: Int?
  var postComposerRequest: ScenePostComposerRequest?
  var settingsRequest: SceneSettingsRequest?
  var copilotRequest: SceneCopilotRequest?
  var recordInspectorRequest: SceneRecordInspectorRequest?
  var showingAccountSwitcher = false
  /// Tracks locally presented `AccountSwitcherView` sheets in this scene so
  /// `isAccountSwitcherPresented` stays accurate regardless of which view presented it.
  private(set) var presentedAccountSwitcherIDs: Set<UUID> = []
  var pendingCopilotRoute: ScenePendingCopilotRoute?
  var pendingEncryptedChatDevicesRoute: UUID?

  var isAccountSwitcherPresented: Bool {
    showingAccountSwitcher || !presentedAccountSwitcherIDs.isEmpty
  }

  /// Preserves multi-window ownership of an active starter pack join flow after the launch URL is routed.
  var ownedStarterPackFlowID: UUID?
  /// Non-destructive context offer published by the main pane when Ask Catbird is open
  /// in a trailing inspector on macOS or wide iPadOS.
  var inspectorOfferedContext: (context: CopilotContext, preview: AskCatbirdContextPreview?)?
  private(set) var isInvalidated = false

  @ObservationIgnored private weak var appState: AppState?
  /// Hook supplied by `SceneWindowState` to dismiss blocking UIKit modals (e.g. `MediaPagerViewController`,
  /// `UIActivityViewController`, `SFSafariViewController`) before presenting an external composer route.
  @ObservationIgnored var modalDismissalHandler: ((@escaping @MainActor () -> Void) -> Void)?
  @ObservationIgnored var openInPinnedPaneHandler: (@MainActor (CatbirdRoute, String?) -> Void)?
  @ObservationIgnored var togglePinDetailPaneHandler: (@MainActor () -> Void)?
  @ObservationIgnored var dockedThreadRestoreHandler: (@MainActor (DockedThreadDescriptor) -> Void)?
  @ObservationIgnored private var pendingImportedComposerClaim: ComposerDraftClaim?

  init(
    appState: AppState,
    sceneID: UUID,
    composerEditingSession: SceneComposerEditingSession? = nil
  ) {
    if let composerEditingSession {
      precondition(composerEditingSession.sceneID == sceneID)
      precondition(composerEditingSession.accountDID == appState.userDID)
    }
    self.appState = appState
    self.accountDID = appState.userDID
    self.sceneID = sceneID
    self.feedViewportStore = FeedViewportStore(sceneID: sceneID)
    self.composerEditingSession = composerEditingSession
      ?? SceneComposerEditingSession(appState: appState, sceneID: sceneID)
    self.navigationManager = AppNavigationManager()
    self.urlHandler = URLHandler()
    self.urlHandler.configure(with: appState, navigationManager: self.navigationManager)
    // Settings destinations open the Settings sheet rather than being pushed into a tab's stack.
    self.navigationManager.settingsPresenter = { [weak self] route in
      self?.presentSettings(route)
    }
    self.urlHandler.recordInspectorAction = { [weak self] target in
      self?.presentRecordInspector(target)
    }
  }

  func presentSettings(_ route: SettingsRoute) {
    guard !isInvalidated, let appState, appState.userDID == accountDID else { return }
    settingsRequest = SceneSettingsRequest(route: route)
  }

  func presentRecordInspector(_ target: ATProtoInspectorTarget) {
    guard !isInvalidated, let appState, appState.userDID == accountDID else { return }
    recordInspectorRequest = SceneRecordInspectorRequest(target: target)
  }

  func presentAccountSwitcher() {
    guard !isInvalidated, let appState, appState.userDID == accountDID else { return }
    showingAccountSwitcher = true
  }

  func registerPresentedAccountSwitcher(_ id: UUID) {
    guard !isInvalidated else { return }
    presentedAccountSwitcherIDs.insert(id)
  }

  func unregisterPresentedAccountSwitcher(_ id: UUID) {
    presentedAccountSwitcherIDs.remove(id)
  }

  func presentPostComposer(
    initialText: String? = nil,
    parentPost: AppBskyFeedDefs.PostView? = nil,
    quotedPost: AppBskyFeedDefs.PostView? = nil,
    destination: CircleDestination = .public
  ) {
    guard !isInvalidated, let appState, appState.userDID == accountDID else { return }
    if case .circle = destination, appState.isCatbirdAccountRestricted {
      appState.toastManager.show(
        ToastItem(
          message: CircleError.accountRestricted.userFacingMessage(),
          icon: "exclamationmark.octagon"
        )
      )
      return
    }
    pendingImportedComposerClaim = nil
    postComposerRequest = ScenePostComposerRequest(
      initialText: initialText,
      parentPost: parentPost,
      quotedPost: quotedPost,
      destination: destination
    )
  }

  /// Presents an externally imported draft (Share Extension / App Intent) in the composer,
  /// clearing competing scene sheets and dismissing any blocking UIKit modal first.
  func presentImportedPostComposer(editingClaim claim: ComposerDraftClaim) {
    guard !isInvalidated, let appState, appState.userDID == accountDID else { return }
    pendingImportedComposerClaim = claim
    settingsRequest = nil
    showingAccountSwitcher = false
    copilotRequest = nil
    recordInspectorRequest = nil
    postComposerRequest = nil

    let presentNow: @MainActor () -> Void = { [weak self] in
      guard let self,
        !self.isInvalidated,
        self.pendingImportedComposerClaim == claim,
        self.composerEditingSession.activeClaim == claim
      else { return }
      self.pendingImportedComposerClaim = nil
      self.postComposerRequest = ScenePostComposerRequest(editingClaim: claim)
    }

    if let modalDismissalHandler {
      modalDismissalHandler(presentNow)
    } else {
      presentNow()
    }
  }

  func presentCopilot(
    context: CopilotContext,
    contextPreview: AskCatbirdContextPreview? = nil,
    offeredContext: CopilotContext? = nil,
    initialPrompt: String? = nil,
    autoSend: Bool = false,
    seedTurns: [CopilotStoredTurn] = [],
    imageModerationSource: CopilotImageModerationSource? = nil,
    onConfirmedAction: ((CopilotProposal) async throws -> Void)? = nil,
    onDedicatedAction: ((CopilotProposal) -> Void)? = nil
  ) {
    guard !isInvalidated, let appState, appState.userDID == accountDID else { return }
    copilotRequest = SceneCopilotRequest(
      context: context,
      contextPreview: contextPreview,
      offeredContext: offeredContext,
      initialPrompt: initialPrompt,
      autoSend: autoSend,
      seedTurns: seedTurns,
      imageModerationSource: imageModerationSource,
      onConfirmedAction: onConfirmedAction,
      onDedicatedAction: onDedicatedAction
    )
  }

  func enqueueCopilotRoute(id: UUID = UUID(), prompt: String?, attachedURL: URL?) {
    guard !isInvalidated, let appState, appState.userDID == accountDID else { return }
    pendingCopilotRoute = ScenePendingCopilotRoute(id: id, prompt: prompt, attachedURL: attachedURL)
  }

  @discardableResult
  func consumePendingCopilotRoute() -> ScenePendingCopilotRoute? {
    let current = pendingCopilotRoute
    pendingCopilotRoute = nil
    return current
  }

  /// Opens or replaces the active scene's pinned detail pane at >= 800pt.
  func openInPinnedPane(_ route: CatbirdRoute, authorHandle: String? = nil) {
    guard !isInvalidated else { return }
    if let openInPinnedPaneHandler {
      openInPinnedPaneHandler(route, authorHandle)
    } else if pinnedDetailState.canSplitForCurrentWidth {
      pinnedDetailState.pin(route: route, authorHandle: authorHandle)
      isDetailPanePinned = pinnedDetailState.isPinned
    }
  }

  /// Toggles the active scene's pinned detail pane via toolbar button or Cmd+Shift+P.
  func togglePinDetailPane() {
    guard !isInvalidated else { return }
    togglePinDetailPaneHandler?()
  }

  /// Restores the currently docked thread pill into the active navigation stack.
  func restoreDockedThread() {
    guard !isInvalidated, let descriptor = dockedThreadState.beginRestore() else { return }
    if let dockedThreadRestoreHandler {
      dockedThreadRestoreHandler(descriptor)
      return
    }
    let destination: NavigationDestination
    switch descriptor.visibilityContext {
    case .public:
      destination = .post(descriptor.postURI)
    case .circle(let circle):
      destination = .circlePost(descriptor.postURI, circle)
    }
    navigationManager.navigate(to: destination, in: descriptor.sourceTabIndex)
  }

  func enqueueEncryptedChatDevicesRoute(id: UUID = UUID()) {
    guard !isInvalidated, let appState, appState.userDID == accountDID else { return }
    pendingEncryptedChatDevicesRoute = id
  }

  @discardableResult
  func consumePendingEncryptedChatDevicesRoute() -> UUID? {
    let current = pendingEncryptedChatDevicesRoute
    pendingEncryptedChatDevicesRoute = nil
    return current
  }

  /// Retire an account's scene context before replacing or disconnecting it.
  func invalidate() {
    guard !isInvalidated else { return }
    isInvalidated = true
    composerEditingSession.invalidate()
    dockedThreadState.dismiss()
    pinnedDetailState.clear()
    canPinDetailPane = false
    isDetailPanePinned = false
    openInPinnedPaneHandler = nil
    togglePinDetailPaneHandler = nil
    dockedThreadRestoreHandler = nil
    PendingChatShareStore.shared.discard(sceneID: sceneID, accountDID: accountDID)
    ChatMessageJumpTargetStore.shared.discard(sceneID: sceneID, accountDID: accountDID)
    ChatDraftHandoff.shared.invalidate(sceneID: sceneID, accountDID: accountDID)
    activeTileCoordinator.clear()
    urlHandler.invalidate()
    navigationManager.tabSelection = nil
    navigationManager.settingsPresenter = nil
    settingsRequest = nil
    copilotRequest = nil
    recordInspectorRequest = nil
    showingAccountSwitcher = false
    presentedAccountSwitcherIDs.removeAll()
    pendingCopilotRoute = nil
    pendingEncryptedChatDevicesRoute = nil
    inspectorOfferedContext = nil
    pendingSearchRequest = nil
    tabTappedAgain = nil
    pendingImportedComposerClaim = nil
    modalDismissalHandler = nil
    postComposerRequest = nil
    appState = nil
  }
}
