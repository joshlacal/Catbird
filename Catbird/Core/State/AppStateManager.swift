import CatbirdMLSCore
import CatbirdShared
import Foundation
import OSLog
import Petrel
import SwiftData
import SwiftUI
import Synchronization

// MARK: - ModelContainer State
// Moved here from CatbirdApp.swift so it can be stored in AppStateManager
// and persist across App struct recreations
enum ModelContainerState {
  case loading
  case ready(ModelContainer)
  case degraded(ModelContainer, reason: String)  // In-memory fallback mode
  case failed(Error)

  /// Returns the container if available (either ready or degraded)
  var container: ModelContainer? {
    switch self {
    case .ready(let container), .degraded(let container, _):
      return container
    case .loading, .failed:
      return nil
    }
  }

  /// Whether the app is running in degraded (in-memory) mode
  var isDegraded: Bool {
    if case .degraded = self { return true }
    return false
  }
}
enum AccountSwitchError: LocalizedError, Equatable {
  case invalidDID
  case databaseDrainFailed
  case authSwitchFailed(String)
  case clientUnavailable
  case transitionInProgress
  case authenticatedAccountMismatch
  case accountRestricted
  case recoveryFailed
  /// The target account's saved session was rejected; the previous account stays active.
  case reauthenticationRequired(did: String)

  var errorDescription: String? {
    switch self {
    case .invalidDID:
      return String(localized: "Couldn’t switch accounts. Try again.", comment: "Account switch error message.")
    case .databaseDrainFailed:
      return String(
        localized: "Couldn’t safely close the previous account’s data. Restart Catbird and try again.",
        comment: "Account switch error when database drain times out.")
    case .authSwitchFailed:
      // The underlying reason is logged where the switch fails.
      return String(
        localized: "Couldn’t switch to this account. If this keeps happening, sign in to it again.",
        comment: "Account switch error when auth session switch fails.")
    case .clientUnavailable:
      return String(localized: "Couldn’t switch accounts. Try again.", comment: "Account switch error message.")
    case .transitionInProgress:
      return String(
        localized: "Another account switch is already in progress. Try again in a moment.",
        comment: "Account switch error when another switch is running.")
    case .authenticatedAccountMismatch:
      return String(
        localized: "Sign-in finished for a different account. Try again.",
        comment: "Account switch error when authenticated DID mismatches.")
    case .accountRestricted:
      return String(
        localized: "This account is deactivated or suspended, so it can’t post right now.",
        comment: "Account switch error when target account is deactivated or suspended.")
    case .recoveryFailed:
      return String(
        localized: "Restart Catbird to finish switching accounts.",
        comment: "Account switch error requiring app restart.")
    case .reauthenticationRequired:
      return String(
        localized: "Your session for this account has expired. Sign in again to switch to it.",
        comment: "Account switch error when saved session expired.")
    }
  }
}

/// Lightweight Sendable wrapper so we can hand AppState instances to async tasks safely
private struct CachedAppStateContext: @unchecked Sendable {
  let appState: AppState
}

private actor AccountSwitchSerializer {
  private var tailTask: Task<Void, Never>?

  func serialize(_ operation: @escaping @MainActor () async throws -> Void) async throws {
    let previous = tailTask
    let gate = Task<Void, Never> {
      await previous?.value
    }
    await gate.value

    var capturedError: Error?
    let current = Task<Void, Never> { @MainActor in
      do {
        try await operation()
      } catch {
        capturedError = error
      }
    }
    tailTask = current
    await current.value
    if let capturedError {
      throw capturedError
    }
  }
}

/// Manages application lifecycle and authenticated AppState instances
/// Owns the AuthenticationManager and orchestrates state transitions
@MainActor
@Observable
final class AppStateManager {
  // MARK: - Singleton

  static let shared = AppStateManager()

  // MARK: - Properties

  private let logger = Logger(subsystem: "blue.catbird", category: "AppStateManager")
  private let accountSwitchSerializer = AccountSwitchSerializer()

  /// Thread-safe active user DID box for nonisolated provider access
  nonisolated private static let activeUserDIDBox = Mutex<String?>(nil)
  /// The authentication manager (owned by AppStateManager)
  private let authManager = AuthenticationManager()

  /// App Lock state for every window. Created with the manager, which is created before
  /// the first scene, and reads the saved preference synchronously so launch fails closed.
  let appLock: AppLockCoordinator

  /// Whether the sign-in screen is replacing the loading screen, so its bird
  /// can start where the loading screen drew him instead of jumping.
  @ObservationIgnored private(set) var signInFollowsLoadingScreen = false

  /// Current application lifecycle state
  private(set) var lifecycle: AppLifecycle = .launching {
    didSet {
      signInFollowsLoadingScreen = oldValue == .launching && lifecycle == .unauthenticated
      if lifecycle.userDID != oldValue.userDID || lifecycle.isAuthenticated != oldValue.isAuthenticated {
        settingsAccountContextRevision &+= 1
      }
      if !composerSwitchQueue.isSwitching,
        !lifecycle.isAuthenticated || lifecycle.userDID != oldValue.userDID
      {
        composerSwitchQueue.invalidate()
      }
      guard lifecycle != oldValue else { return }
      let newDID = lifecycle.userDID
      Self.activeUserDIDBox.withLock { $0 = newDID }
      if let newDID {
        let cachedScopes = MLSGrantedScopeCache.load(for: newDID, defaults: AppState.grantDefaults)
        CatbirdOAuthScopes.updateActiveServerAuthorizationContext(
          accountDID: newDID,
          grantedScopes: cachedScopes.map(Set.init)
        )
        if let client = lifecycle.appState?.atProtoClient {
          Task { @MainActor in
            if let account = await client.getCurrentAccount(), account.did == newDID,
              self.lifecycle.userDID == newDID
            {
              CatbirdOAuthScopes.updateActiveServerAuthorizationContext(
                accountDID: newDID,
                appViewDID: account.bskyAppViewDID,
                chatDID: account.bskyChatDID
              )
            }
          }
        }
      } else {
        CatbirdOAuthScopes.clearActiveServerAuthorizationContext()
      }
      publishPushPresence()
      syncAppLockRoutingState()
    }
  }

  @ObservationIgnored
  private var pushPresenceDefaults: UserDefaults? = UserDefaults(suiteName: SignedOutPushSuppression.appGroupSuiteName)

  @ObservationIgnored
  var chatInboxTriageDefaults: UserDefaults = ChatInboxTriageStore.defaults

  #if DEBUG
    @ObservationIgnored private var registeredAccountDIDsForTesting: [String]?
  #endif

  /// Who may receive pushes on this device, as the notification service extension also sees it.
  var pushPresence: SignedOutPushSuppression.Presence {
    SignedOutPushSuppression.presence(
      for: lifecycle,
      registeredAccountDIDs: registeredAccountDIDsForPush,
      sessionEndedAccountDIDs: sessionEndedPushAccountDIDs
    )
  }

  /// Accounts whose session ended on this device; their pushes stay hidden until they sign in.
  var sessionEndedPushAccountDIDs: [String] {
    SignedOutPushSuppression.sessionEndedAccountDIDs(in: pushPresenceDefaults)
  }

  private var registeredAccountDIDsForPush: [String] {
    #if DEBUG
      if let registeredAccountDIDsForTesting { return registeredAccountDIDsForTesting }
    #endif
    return authManager.registeredAccountDIDs
  }

  /// Publishes push presence for the extension. It depends on the lifecycle, the stored accounts
  /// and the ended sessions, so it runs on every lifecycle change and after a logout or removal.
  private func publishPushPresence() {
    SignedOutPushSuppression.publish(pushPresence, in: pushPresenceDefaults)
  }

  #if DEBUG
    func setLifecycleForTesting(_ newLifecycle: AppLifecycle) {
      self.lifecycle = newLifecycle
    }
    @ObservationIgnored var databaseDrainOverride: (@MainActor (String, TimeInterval) async -> Bool)?

    static func isolatedForTesting(appLock: AppLockCoordinator? = nil) -> AppStateManager {
      let manager = AppStateManager(appLock: appLock)
      manager.pushPresenceDefaults = nil
      return manager
    }

    func setPushPresenceDefaultsForTesting(_ defaults: UserDefaults?) {
      self.pushPresenceDefaults = defaults
    }

    func setRegisteredAccountDIDsForTesting(_ dids: [String]?) {
      self.registeredAccountDIDsForTesting = dids
    }

    func writeAccountsToAppGroupForTesting(in defaults: UserDefaults?) {
      writeAccountsToAppGroup(in: defaults)
    }

    func retireSessionEndedAccountForTesting(_ did: String) async {
      await retireSessionEndedAccount(did)
    }
  #endif

  /// Observes auth state changes and keeps lifecycle in sync (e.g. session expiry → login/reauth)
  @ObservationIgnored
  private var authStateObservationTask: Task<Void, Never>?

  /// Pool of authenticated AppState instances, keyed by user DID
  /// NO GUEST STATES - only authenticated accounts are cached
  private var authenticatedStates: [String: AppState] = [:]

  /// Users currently undergoing MLS storage maintenance (prevents DB access)
  private var storageMaintenanceUsers: Set<String> = []

  /// Fences Settings callbacks when an account leaves and later returns.
  private(set) var settingsAccountContextRevision: UInt64 = 0
  private let composerSwitchQueue = ComposerAccountSwitchQueue()
  private let accountSwitchOperationBarrier = AccountSwitchOperationBarrier()
  private var isLoggingOut = false
  private var accountSwitchRequiresRestart = false
  private var retiredComposerSwitchAttempts: Set<UUID> = []
  /// Preserve the source while the visible lifecycle is `.launching`, including logout races.
  private var admittedSwitchSource: (attemptID: UUID, state: AppState)?

  /// Observed by stable scene coordinators, including newly mounted account views.
  var pendingComposerReopenRevision: UInt64 { composerSwitchQueue.revision }

  /// Maximum number of accounts to keep in memory (LRU eviction)
  private let maxCachedAccounts = 3

  /// Track access order for LRU eviction
  private var accessOrder: [String] = []

  /// Flag indicating whether an account transition is currently in progress
  /// Used to prevent operations during the transition window
  private(set) var isTransitioning: Bool = false

  /// The account whose session ended without a logout (authenticationRequired, a catastrophic
  /// auth failure). The auth observer moved to sign-in and kept its AppState cached so the same
  /// account signing in again reuses it; a different account signing in retires it first.
  @ObservationIgnored private var sessionEndedAccountDID: String?

  // MARK: - App Initialization State
  // These flags are stored here (instead of @State in CatbirdApp) because @State in App structs
  // does not persist reliably across background/foreground cycles - iOS can recreate the App struct
  // and reset all @State to initial values, causing full re-initialization on every foreground return.

  /// ModelContainer state for SwiftData
  var modelContainerState: ModelContainerState = .loading {
    didSet {
      if case .loading = oldValue, !modelContainerContinuations.isEmpty {
        let continuations = modelContainerContinuations
        modelContainerContinuations.removeAll()
        for cont in continuations {
          cont.resume(returning: modelContainerState.container)
        }
      }
    }
  }

  @ObservationIgnored
  private var modelContainerContinuations: [CheckedContinuation<ModelContainer?, Never>] = []

  /// Waits for ModelContainer initialization to resolve (ready or degraded) before proceeding
  @MainActor
  func waitForModelContainerReady() async -> ModelContainer? {
    if case .loading = modelContainerState {
      return await withCheckedContinuation { cont in
        modelContainerContinuations.append(cont)
      }
    }
    return modelContainerState.container
  }

  /// Tracks if the app has been initialized (prevents duplicate initialization)
  var didInitialize: Bool = false

  /// Tracks if handleSceneAppear has been called (prevents duplicate scene setup)
  var hasHandledSceneAppear: Bool = false

  /// Tracks if state restoration has been performed
  var hasRestoredState: Bool = false

  /// E2E test mode flag (detected from launch arguments)
  var isE2EMode: Bool = false

  /// E2E run ID (from launch arguments)
  var e2eRunId: String?

  /// E2E user credentials (from launch arguments)
  private var e2eUser: String?
  private var e2ePass: String?

  /// E2E PDS URL (optional, for custom domains)
  private var e2ePdsURL: String?

  /// Keeps `SceneRouteCoordinator` paused while App Lock withholds content and
  /// replays any deferred notification taps once unlock succeeds and an account is active.
  func syncAppLockRoutingState() {
    let withholding = appLock.shouldWithholdContent(for: lifecycle)
    SceneRouteCoordinator.shared.setDeliveryPaused(withholding)
    #if os(iOS)
      VideoCoordinator.shared.setAppLockCovered(withholding)
    #endif
    if case .unauthenticated = lifecycle {
      DeferredNotificationTapQueue.shared.clear()
      return
    }
    guard !withholding, case .authenticated(let appState) = lifecycle else { return }
    let deferredTaps = DeferredNotificationTapQueue.shared.drain()
    for userInfo in deferredTaps {
      #if os(iOS)
        if let type = userInfo["type"] as? String,
           type == "keyPackageLowInventory" || type == "keyPackageReplenishRequested" {
          Task { @MainActor in
            if let coordinator = await appState.getOrOpenMLSCoordinator() {
              try? await coordinator.resumeFromBackground()
              _ = try? await coordinator.ensureKeyPackagesReplenishedIfNeeded(force: true)
            }
          }
          continue
        }
      #endif
      appState.notificationManager.handleNotificationTap(userInfo: userInfo) {}
    }
  }

  // MARK: - Initialization

  private init(appLock: AppLockCoordinator? = nil) {
    self.appLock = appLock ?? AppLockCoordinator.makeForApp()
    logger.info("AppStateManager initialized")
    configureAppLockEnabledObserver()
    _ = self.appLock.addLockStateObserver { [weak self] _ in
      self?.syncAppLockRoutingState()
    }

    // Test-harness launch arguments are compiled out of release builds.
    #if DEBUG
      // Detect E2E mode from launch arguments
      let args = ProcessInfo.processInfo.arguments

      // Log argument count (always, for E2E debugging)
      logger.info("[E2E-DEBUG] Launch arguments count: \(args.count)")
      for (index, arg) in args.enumerated() {
        // Log ALL args but redact potential passwords
        if arg.lowercased().contains("pass") || arg.lowercased().contains("secret") {
          logger.info("[E2E-DEBUG] arg[\(index)]: [REDACTED]")
        } else {
          logger.info("[E2E-DEBUG] arg[\(index)]: \(arg)")
        }
      }

      if args.contains("--e2e-mode") {
        isE2EMode = true
        // The harness signs in through launch arguments and cannot tap the Community Standards
        // sheet. Pre-accept through the same "accepted before sign-in" path LoginView uses, so
        // CommunityStandardsGate records it for the account that signs in. DEBUG + --e2e-mode only.
        CommunityStandards.recordAcceptanceBeforeSignIn()
        // Extract run ID
        if let runIdArg = args.first(where: { $0.hasPrefix("--run-id=") }) {
          e2eRunId = String(runIdArg.dropFirst("--run-id=".count))
        }
        // Extract E2E user
        if let userArg = args.first(where: { $0.hasPrefix("--e2e-user=") }) {
          e2eUser = String(userArg.dropFirst("--e2e-user=".count))
        }
        // Extract E2E password
        if let passArg = args.first(where: { $0.hasPrefix("--e2e-pass=") }) {
          e2ePass = String(passArg.dropFirst("--e2e-pass=".count))
        }
        // Extract E2E PDS URL (optional, for custom domains)
        if let pdsArg = args.first(where: { $0.hasPrefix("--e2e-pds=") }) {
          e2ePdsURL = String(pdsArg.dropFirst("--e2e-pds=".count))
        }
        let runIdStr = self.e2eRunId ?? "unknown"
        let userStr = self.e2eUser ?? "none"
        let pdsStr = self.e2ePdsURL ?? "default"
        logger.info("[E2E] E2E mode detected, run_id=\(runIdStr), user=\(userStr), pds=\(pdsStr)")
      } else {
        logger.info("[E2E-DEBUG] E2E mode not detected (--e2e-mode not in args)")
      }
    #endif
  }

  @ObservationIgnored
  private var initializeTask: Task<Void, Never>?

  /// Initialize the app - check for saved session and transition to appropriate state
  func initialize() async {
    if let existing = initializeTask {
      await existing.value
      return
    }
    let task = Task { @MainActor [weak self] in
      guard let self else { return }
      await self.performInitialize()
    }
    initializeTask = task
    await task.value
  }

  private func performInitialize() async {
    logger.info("🚀 Initializing AppStateManager")

    if isE2EMode, let runId = e2eRunId {
      logger.info("[E2E] Mode started (runId=\(runId))")
    }

    #if os(iOS)
      if isE2EMode {
        UIView.setAnimationsEnabled(false)
      }
    #endif
    #if DEBUG
      if isE2EMode, ProcessInfo.processInfo.arguments.contains("--e2e-fixture-account") {
        let fixtureDID = "did:plc:alicee2efixture"
        let bobDID = "did:plc:bobe2efixture"
        // Serve the synthetic sessions and profiles on device.
        E2EFixtureProfileProtocol.install(
          serving: [
            .init(did: fixtureDID, handle: "alice.test", displayName: "Alice"),
            .init(did: bobDID, handle: "bob.test", displayName: "Bob"),
            .init(did: E2EConstants.carolDIDString, handle: "carol.test", displayName: "Carol")
          ], activeDID: fixtureDID)
        let client = await ATProtoClient(baseURL: ATProtoClient.defaultBaseURL)
        authManager.setClientForTesting(client)
        authManager.fetchGrantedScopesHook = { did in
          guard did == fixtureDID || did == bobDID else { throw AuthError.invalidUserDID }
          return EncryptedSpacePermissions.encryptedCircle.union(["atproto", GatewayPermission.circleSpaces.rawValue])
        }
        authManager.storeHandle("alice.test", for: fixtureDID)
        authManager.storeHandle("bob.test", for: bobDID)
        authManager.cacheProfileData(for: fixtureDID, handle: "alice.test", displayName: "Alice", avatarURL: nil)
        authManager.cacheProfileData(for: bobDID, handle: "bob.test", displayName: "Bob", avatarURL: nil)
        authManager.updateAccountOrder([fixtureDID, bobDID])

        let store = E2ECircleStore()
        setAppStateFactoryForTesting { did, cli in
          // Like the app's other fixtures, the e2e accounts take a fixed passive age decision, so
          // the simulator's own age requirement cannot replace Home with the age notice.
          let state = AppState(userDID: did, client: cli, regulatoryChecker: E2EFixtureAgeChecker())
          if let targetDID = try? DID(didString: did) {
            let transport = E2ECircleTransport(accountDID: targetDID, store: store)
            state.installE2ECircleFixture(transport: transport)
          }
          let isBob = (did == bobDID)
          let author = AppBskyActorDefs.ProfileViewBasic(
            did: try! DID(didString: did),
            handle: try! Handle(handleString: isBob ? "bob.test" : "alice.test"),
            displayName: isBob ? "Bob" : "Alice",
            pronouns: nil,
            avatar: nil,
            associated: nil,
            viewer: nil,
            labels: nil,
            createdAt: nil,
            verification: nil,
            status: nil,
            debug: nil
          )
          let publicPostURI = try! ATProtocolURI(uriString: "at://\(did)/app.bsky.feed.post/publicpost1")
          let publicPost = AppBskyFeedDefs.PostView(
            uri: publicPostURI,
            cid: CIDString(CID.fromDAGCBOR(Data("publicpost1-cid".utf8))),
            author: author,
            record: .record(
              AppBskyFeedPost(
                text: isBob ? "Hello public world from Bob" : "Hello public world from Alice",
                entities: nil,
                facets: nil,
                reply: nil,
                embed: nil,
                langs: [LanguageCodeContainer(languageCode: "en")],
                labels: nil,
                tags: nil,
                createdAt: ATProtocolDate(date: Date())
              )
            ),
            embed: nil,
            bookmarkCount: nil,
            replyCount: 0,
            repostCount: 0,
            likeCount: 0,
            quoteCount: nil,
            indexedAt: ATProtocolDate(date: Date()),
            viewer: nil,
            labels: nil,
            threadgate: nil,
            debug: nil
          )
          let publicFeedViewPost = AppBskyFeedDefs.FeedViewPost(
            post: publicPost, reply: nil, reason: nil, feedContext: nil, reqId: nil)
          if let cachedPublicPost = CachedFeedViewPost(feedViewPost: publicFeedViewPost) {
            let timelineModel = FeedModelContainer.shared.getModel(for: .timeline, appState: state)
            timelineModel.posts = [cachedPublicPost]
            let stateManager = FeedStateStore.shared.stateManager(for: .timeline, appState: state)
            Task { @MainActor in
              await stateManager.restorePersistedPosts([cachedPublicPost], cursor: nil)
            }
          }
          return state
        }

        AuthenticationManager.switchAccountOverride = { targetDID in
          let account = try E2EFixtureProfileProtocol.switchSession(to: targetDID)
          return (account.did, account.handle)
        }

        let appState = makeAppState(userDID: fixtureDID, client: client)
        authenticatedStates[fixtureDID] = appState
        updateAccessOrder(fixtureDID)
        authManager.updateState(.authenticated(userDID: fixtureDID))
        lifecycle = .authenticated(appState)
        startAuthStateObservationIfNeeded()
        await authManager.refreshAvailableAccounts()
        return
      }
    #endif

    #if DEBUG
      // E2E mode with credentials: prioritize fresh login over saved sessions
      // This ensures deterministic test behavior regardless of keychain state
      if isE2EMode, let user = e2eUser, let pass = e2ePass {
        await CatbirdLexiconRegistration.ensureRegistered()
        logger.info("[E2E] E2E mode with credentials - performing fresh login for: \(user)")
        do {
          // Pass PDS URL if specified (for custom domains)
          let pdsURL = e2ePdsURL.flatMap { URL(string: $0) }
          try await authManager.loginWithPasswordForE2E(identifier: user, password: pass, pdsURL: pdsURL)
          if case .authenticated(let userDID) = authManager.state {
            logger.info("[E2E] Auto-login successful for: \(userDID)")
            do {
              try await transitionToAuthenticated(userDID: userDID)
            } catch {
              logger.error("[E2E] Transition failed: \(error)")
              lifecycle = .unauthenticated
            }
          } else {
            logger.error("[E2E] Login completed but auth state is not authenticated")
            lifecycle = .unauthenticated
          }
        } catch {
          logger.error("[E2E] Auto-login failed: \(error)")
          lifecycle = .unauthenticated
        }

        startAuthStateObservationIfNeeded()
        return
      }
    #endif

    // Normal mode: Initialize auth manager (checks for saved session, attempts token refresh)
    await authManager.initialize()
    await CatbirdLexiconRegistration.ensureRegistered()

    // Retry any post-deletion Labyrinth backup erasure receipts persisted in Keychain.
    Task { @MainActor in
      await AccountDeletionCoordinator.retryPendingRemoteErasures()
    }

    // Check if we have an authenticated session
    if case .authenticated(let userDID) = authManager.state {
      logger.info("✅ Found authenticated session for: \(userDID)")
      // Wait for ModelContainer before building AppState, as AppState requires modelContext
      guard (await waitForModelContainerReady()) != nil else {
        // No auth observation here on purpose: the app shows ErrorRecoveryView, whose retry
        // reloads the container and runs initialize() again (initializeTask is cleared), and
        // that run subscribes. Subscribing now would replay this authenticated state and
        // build an AppState with no model container.
        logger.error("ModelContainer unavailable or failed; deferring AppState construction")
        initializeTask = nil
        return
      }
      do {
        try await transitionToAuthenticated(userDID: userDID)
      } catch {
        logger.error("Failed to transition to authenticated state: \(error.localizedDescription)")
        await recoverFromSwitchFailure()
      }
    } else {
      logger.info("ℹ️ No authenticated session - transitioning to unauthenticated")
      lifecycle = .unauthenticated
    }

    startAuthStateObservationIfNeeded()
  }

  private func startAuthStateObservationIfNeeded() {
    guard authStateObservationTask == nil else { return }

    // Subscribe now rather than when the task first runs, and start from the current state:
    // launch only subscribes after initialize() and its own transition, so a sign-out that
    // happened during those awaits (session expiry, a catastrophic auth failure) was already
    // emitted. Replaying it moves the screen to sign-in. Replaying the state launch just
    // published is a no-op (the lifecycle guards below). Both reads are main-actor isolated,
    // like updateState, so no change can fall between them.
    let authStates = authManager.currentAndFutureStates
    authStateObservationTask = Task { @MainActor [weak self] in
      guard let self else { return }

      for await state in authStates {
        // Explicit switches own authentication and recovery until their outcome is final.
        guard state == self.authManager.state,
          !self.isTransitioning,
          !self.isLoggingOut,
          !self.accountSwitchRequiresRestart,
          !self.composerSwitchQueue.isSwitching
        else { continue }
        switch state {
        case .authenticated(let userDID):
          guard self.lifecycle.userDID != userDID else { continue }
          self.logger.info("🔔 Auth became authenticated for: \(userDID) - transitioning")
          do {
            try await self.transitionToAuthenticated(userDID: userDID)
          } catch AccountSwitchError.transitionInProgress {
            continue
          } catch {
            self.logger.error("🔔 Failed to transition: \(error.localizedDescription)")
            await self.recoverFromSwitchFailure()
          }

        case .unauthenticated:
          guard self.lifecycle != .unauthenticated else { continue }
          self.logger.info("🔔 Auth became unauthenticated - transitioning")
          if let endedDID = self.lifecycle.userDID {
            self.sessionEndedAccountDID = endedDID
            SignedOutPushSuppression.recordSessionEndedAccount(endedDID, in: self.pushPresenceDefaults)
          }
          self.composerSwitchQueue.invalidate()
          withAnimation(.snappy(duration: 0.32, extraBounce: 0.0)) {
            self.lifecycle = .unauthenticated
          }

        default:
          continue
        }
      }
    }
  }

  // MARK: - State Transitions

  private func normalizedUserDID(_ rawUserDID: String) -> String? {
    let userDID = rawUserDID.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !userDID.isEmpty, userDID.hasPrefix("did:") else {
      return nil
    }
    return userDID
  }

  /// Transition to authenticated state with a specific user
  /// Creates or retrieves AppState for the user and updates lifecycle
  /// - Parameter userDID: The DID of the user to authenticate as
  func transitionToAuthenticated(
    userDID: String,
    previousUserDID: String? = nil,
    composerSwitchAttemptID: UUID? = nil
  ) async throws {
    guard !isTransitioning, !isLoggingOut else { throw AccountSwitchError.transitionInProgress }
    guard !accountSwitchRequiresRestart else { throw AccountSwitchError.recoveryFailed }
    try validateSwitchAttempt(composerSwitchAttemptID)
    try checkSwitchTaskCancellation(composerSwitchAttemptID)
    guard let userDID = normalizedUserDID(userDID) else {
      logger.critical(
        "🚨 Refusing authenticated transition for invalid DID: \(userDID, privacy: .private)")
      authManager.pendingAuthAlert = AuthenticationManager.AuthAlert(
        title: String(localized: "Couldn’t Sign In", comment: "Alert title when sign-in cannot confirm account DID."),
        message: String(
          localized:
            "Catbird couldn’t confirm which account you signed in to, so it stopped to keep your data safe. Try signing in again.",
          comment: "Alert message when sign-in cannot confirm account DID."
        )
      )
      lifecycle = .unauthenticated
      throw AccountSwitchError.invalidDID
    }

    logger.info("🔐 Transitioning to authenticated state for: \(userDID)")

    // Set transition flag to prevent operations during switch
    // Using defer ensures cleanup on ALL exit paths (normal return, early return, throw)
    isTransitioning = true
    accountSwitchOperationBarrier.begin()
    defer {
      isTransitioning = false
      accountSwitchOperationBarrier.end()
    }

    let effectivePreviousDID = previousUserDID ?? lifecycle.userDID
    // Stop source polling before the shared client's account changes, preserving its editor/storage.
    // Suspension also stops the source account's MLS streams and closes its MLS context.
    if let previousDID = effectivePreviousDID, previousDID != userDID {
      try await authenticatedStates[previousDID]?.suspendForAccountSwitch()
      try validateSwitchAttempt(composerSwitchAttemptID)
      try checkSwitchTaskCancellation(composerSwitchAttemptID)

      // OOM FIX: Close the previous account's database BEFORE switching
      // This prevents the race condition where two databases are open simultaneously
      // with potential key mismatch or WAL corruption
      logger.info("🔒 Closing previous account's MLS database before switch: \(previousDID.prefix(20))")
      #if DEBUG
        let closeSuccess: Bool
        if let override = databaseDrainOverride {
          closeSuccess = await override(previousDID, 5.0)
        } else {
          closeSuccess = true
        }
      #else
        let closeSuccess = true
      #endif
      if !closeSuccess {
        logger.critical("🚨 Previous database drain failed - aborting account transition to prevent corruption")
        authManager.pendingAuthAlert = AuthenticationManager.AuthAlert(
          title: String(
            localized: "Restart Required",
            comment: "Alert title when app restart is required after account switch failure."),
          message: String(
            localized:
              "Catbird couldn’t safely close the encrypted database for the previous account. Please restart the app and try switching again.",
            comment: "Alert message when previous account encrypted database could not close safely."
          )
        )
        throw AccountSwitchError.databaseDrainFailed
      }
    }

    // CRITICAL: Switch AuthManager to the target account FIRST before getting client
    do {
      logger.info("🔄 Switching AuthManager to account: \(userDID)")
      try await authManager.switchToAccount(did: userDID)
      logger.info("✅ AuthManager switched successfully")
    } catch {
      logger.error("❌ Failed to switch AuthManager: \(error.localizedDescription)")
      if Self.isReauthenticationFailure(error) {
        authManager.markAccountNeedsReauthentication(did: userDID)
        throw AccountSwitchError.reauthenticationRequired(did: userDID)
      }
      throw AccountSwitchError.authSwitchFailed(error.localizedDescription)
    }

    try validateSwitchAttempt(composerSwitchAttemptID)
    try checkSwitchTaskCancellation(composerSwitchAttemptID)
    guard case .authenticated(let authenticatedDID) = authManager.state,
      authenticatedDID == userDID
    else {
      throw AccountSwitchError.authenticatedAccountMismatch
    }

    // Now get the client for the target account
    guard let client = authManager.client else {
      logger.error("❌ Cannot transition to authenticated - no client available after switch")
      throw AccountSwitchError.clientUnavailable
    }
    // A switch must read status first so a rejected or restricted target can roll back. With no
    // account to roll back to (launch, fresh sign-in), the feed mounts now and status is checked after.
    let checksStatusAfterPublish = effectivePreviousDID == nil
    let targetStatus: AccountStatus =
      checksStatusAfterPublish ? .active : await readAccountStatus(client: client, userDID: userDID)
    try validateSwitchAttempt(composerSwitchAttemptID)
    try checkSwitchTaskCancellation(composerSwitchAttemptID)
    if targetStatus == .reauthRequired,
      let previousDID = effectivePreviousDID, previousDID != userDID
    {
      // The saved session was rejected. Fail before the previous account is retired so the
      // switch rolls back to it, and remember the target so the sign-in prompt can name it.
      logger.warning("Target account needs to sign in again; rolling back the switch")
      authManager.markAccountNeedsReauthentication(did: userDID)
      throw AccountSwitchError.reauthenticationRequired(did: userDID)
    }
    guard case .authenticated(let checkedDID) = authManager.state, checkedDID == userDID else {
      throw AccountSwitchError.authenticatedAccountMismatch
    }
    if targetStatus == .deactivated || targetStatus == .takendown {
      // A composer switch rolls back without ever publishing a restricted destination.
      if let previousDID = effectivePreviousDID, previousDID != userDID {
        throw AccountSwitchError.accountRestricted
      }
      let restrictedState = authenticatedStates[userDID] ?? makeAppState(userDID: userDID, client: client)
      authenticatedStates[userDID] = restrictedState
      setLifecycle(targetStatus == .deactivated ? .deactivated(restrictedState) : .takendown(restrictedState))
      throw AccountSwitchError.accountRestricted
    }
    try checkSwitchTaskCancellation(composerSwitchAttemptID)
    if let composerSwitchAttemptID,
      !composerSwitchQueue.beginCommit(id: composerSwitchAttemptID)
    {
      throw CancellationError()
    }
    if let previousDID = effectivePreviousDID, previousDID != userDID {
      // Once admitted, retirement settles independently of the requesting picker's cancellation.
      try await Task { @MainActor in
        try await self.retireAccountAfterVerifiedSwitch(
          previousDID, targetDID: userDID, composerSwitchAttemptID: composerSwitchAttemptID
        )
      }.value
      try validateSwitchAttempt(composerSwitchAttemptID)
      try checkSwitchTaskCancellation(composerSwitchAttemptID)
      guard case .authenticated(let retiredDID) = authManager.state, retiredDID == userDID else {
        throw AccountSwitchError.authenticatedAccountMismatch
      }
    }

    // An account whose session ended without a logout stayed cached for its own sign-in.
    // A different account signing in retires it, with logout's cleanups that need no session.
    if let endedDID = sessionEndedAccountDID {
      sessionEndedAccountDID = nil
      if endedDID != userDID, endedDID != effectivePreviousDID {
        await retireSessionEndedAccount(endedDID)
        try validateSwitchAttempt(composerSwitchAttemptID)
        try checkSwitchTaskCancellation(composerSwitchAttemptID)
        guard case .authenticated(let currentDID) = authManager.state, currentDID == userDID else {
          throw AccountSwitchError.authenticatedAccountMismatch
        }
      }
    }

    // Ensure ModelContainer is ready before building or updating AppState
    _ = await waitForModelContainerReady()

    let appState: AppState
    let isCachedAccount: Bool
    if let existing = authenticatedStates[userDID] {
      logger.debug("♻️ Using existing AppState for: \(userDID)")
      appState = existing
      isCachedAccount = true
      updateAccessOrder(userDID)

      logger.debug("♻️ Updating cached AppState client reference")
      appState.updateClient(client)

      if let container = modelContainerState.container {
        appState.composerDraftManager.setModelContext(container.mainContext)
        appState.notificationManager.setModelContext(container.mainContext)
        appState.configureDataServices(modelContainer: container)
        appState.initializePreferencesManager(with: container.mainContext)
      }

      if case .authenticated = lifecycle {
        appState.isTransitioningAccounts = true
      }

    } else {
      logger.info("🆕 Creating new AppState for: \(userDID)")
      appState = makeAppState(userDID: userDID, client: client)
      authenticatedStates[userDID] = appState
      isCachedAccount = false
      updateAccessOrder(userDID)

      await evictLRUIfNeeded()

      if let container = modelContainerState.container {
        appState.composerDraftManager.setModelContext(container.mainContext)
        appState.notificationManager.setModelContext(container.mainContext)
        appState.configureDataServices(modelContainer: container)
        appState.initializePreferencesManager(with: container.mainContext)
      }

      if case .authenticated = lifecycle {
        appState.isTransitioningAccounts = true
      }
    }

    var authenticatedStatePublished = false
    defer {
      if !authenticatedStatePublished, !isCachedAccount,
        authenticatedStates[userDID] === appState
      {
        appState.cleanup()
        authenticatedStates.removeValue(forKey: userDID)
        accessOrder.removeAll { $0 == userDID }
      }
    }

    setLifecycle(.authenticated(appState))
    authenticatedStatePublished = true
    accountSwitchRequiresRestart = false

    // Ensure active account is published before async AppState init
    Self.activeUserDIDBox.withLock { $0 = userDID }
    if !isCachedAccount {
      logger.info("🔄 Initializing new AppState asynchronously")
      let initLogger = logger
      Task(priority: .userInitiated) { [weak appState] in
        guard let appState else { return }

        let timeoutTask = Task {
          try? await Task.sleep(for: .seconds(15))
          await MainActor.run {
            if appState.isTransitioningAccounts {
              initLogger.warning("⚠️ Account transition timed out after 15s - clearing overlay")
              appState.isTransitioningAccounts = false
            }
          }
        }

        await appState.initialize()
        timeoutTask.cancel()

        await MainActor.run {
          appState.isTransitioningAccounts = false
        }
        initLogger.info("✅ New AppState initialized")
      }
    }

    if isCachedAccount {
      logger.info("✨ Refreshing cached AppState after immediate switch")
      let refreshContext = CachedAppStateContext(appState: appState)
      let targetAccountDID = userDID
      let transitionLogger = logger

      let timeoutTask = Task {
        try? await Task.sleep(for: .seconds(15))
        await MainActor.run {
          if appState.isTransitioningAccounts {
            transitionLogger.warning("⚠️ Cached account refresh timed out after 15s - clearing overlay")
            appState.isTransitioningAccounts = false
          }
        }
      }

      Task(priority: .userInitiated) {
        await refreshContext.appState.refreshAfterAccountSwitch()
        timeoutTask.cancel()

        await MainActor.run {
          if appState.isTransitioningAccounts {
            appState.isTransitioningAccounts = false
            transitionLogger.info("✅ Cleared transition state after cached account refresh")
          }
        }
        transitionLogger.info("✅ Cached AppState refresh finished for: \(targetAccountDID)")
      }
    }

    if checksStatusAfterPublish {
      Task { [weak self, weak appState] in
        guard let self, let appState else { return }
        await self.applyRestrictedStatusAfterPublish(appState, client: client)
      }
    }

    // Configure widget data provider with active account DID
    FeedWidgetDataProvider.shared.configure(accountDID: userDID)
    writeAccountsToAppGroup()
    ThreadManager.clearPrefillCache()
    logger.info("✅ Transitioned to authenticated state")
  }

  /// Log out the current user and transition to unauthenticated state.
  ///
  /// A sign-out keeps this device's encrypted chat identity, so signing back in here resumes the
  /// same chats. `erasingChats` retires this device from encrypted chat and erases its chat
  /// database and keys instead: the user's choice when handing off the device, and the path
  /// account removal takes.
  func logout(isManual: Bool = true, erasingChats: Bool = false) async {
    guard !isLoggingOut else { return }
    isLoggingOut = true
    defer { isLoggingOut = false }
    logger.info("🚪 Logging out (isManual: \(isManual), erasingChats: \(erasingChats))")
    let interruptedSwitchSource = admittedSwitchSource?.state
    let loggingOutState = lifecycle.appState ?? interruptedSwitchSource
    let loggingOutDID = loggingOutState?.userDID
    if let loggingOutDID {
      SignedOutPushSuppression.recordSessionEndedAccount(loggingOutDID, in: pushPresenceDefaults)
      NotificationCenter.default.post(
        name: .circleAccountInvalidated,
        object: nil,
        userInfo: ["accountDID": loggingOutDID]
      )
    }
    composerSwitchQueue.invalidate()
    ThreadManager.clearPrefillCache()
    await MLSInviteLinkPreviewCache.shared.invalidateAll()
    lifecycle = .unauthenticated
    // An older switch/rollback must settle before its retained source is retired.
    await accountSwitchOperationBarrier.waitUntilIdle()
    // Clear the outgoing account's app badge and push registration while its services still exist.
    await loggingOutState?.notificationManager.cleanupNotifications(
      previousClient: authManager.client,
      departingDID: loggingOutDID
    )
    if let currentUserDID = loggingOutDID {
      if let currentState = loggingOutState ?? authenticatedStates[currentUserDID] {
        if erasingChats {
          await currentState.eraseMLSFromThisDevice()
        } else {
          await currentState.closeMLSForSignOut()
        }
        if currentState === interruptedSwitchSource {
          do {
            try await currentState.retireAfterAccountSwitch()
          } catch {
            logger.error("Could not retire the interrupted switch source during logout: \(error.localizedDescription)")
            accountSwitchRequiresRestart = true
          }
        } else {
          currentState.cleanup()
        }
      }
      authenticatedStates.removeValue(forKey: currentUserDID)
      accessOrder.removeAll { $0 == currentUserDID }
      await AccountLocalDataPurger.purge(accountDID: currentUserDID, scope: .allLocalData)
      ChatComposerDraftStore.shared.removeAll(accountDID: currentUserDID)
      await ChatPendingSendStore.shared.removeAllAndWait(accountDID: currentUserDID)
      MLSRequestClassificationStore.shared.removeAll(accountDID: currentUserDID)
      if erasingChats {
        ChatInboxTriageStore.removeAll(accountDID: currentUserDID, in: chatInboxTriageDefaults)
      }
      NotificationCenter.default.post(
        name: .circleAccountInvalidated,
        object: self,
        userInfo: ["did": currentUserDID]
      )
    }
    SensitiveTempFileStore.purgeAll()
    await authManager.logout(isManual: isManual)
    lifecycle = .unauthenticated

    // Transition to unauthenticated
    Self.activeUserDIDBox.withLock { $0 = nil }
    writeAccountsToAppGroup()
    publishPushPresence()
    // Stop showing the signed-out account's posts in widgets and Spotlight
    if let loggingOutDID {
      LabelerDefinitionsDiskCache.remove(accountDID: loggingOutDID)
      TrendingTopicsDiskCache.remove(accountDID: loggingOutDID)
      FeedWidgetDataProvider.shared.clearWidgetData(for: loggingOutDID)
      IncomingSharedDraftHandler.clearStagedDrafts(for: loggingOutDID)
      WidgetHandoffStore.purgeTokens(forAccountDID: loggingOutDID)
      await IntentClientProvider.shared.invalidateClient(for: loggingOutDID)
      await MultiAccountSessionClientProvider.shared.invalidate(accountDID: loggingOutDID)
      await SpotlightEntityDonator.shared.removeAll()
    }

    logger.info("✅ Logged out successfully")
  }

  /// What logout() does for the outgoing account that needs no session, for an account whose
  /// session ended on its own and that another account is now replacing: stop its services,
  /// drop it from the cache, and clear its widget data, labeler definitions and the Spotlight
  /// index and App Intents stores, which would otherwise show it under the next account. Nest stops
  /// delivery when it rejects the session, and SignedOutPushSuppression hides its pushes until then.
  /// The account stays listed and can sign back in, so only rebuildable caches are purged: its
  /// Ask Catbird history and its encrypted chats stay on the device.
  private func retireSessionEndedAccount(_ did: String) async {
    logger.info("Retiring an account whose session ended, before another account signs in")
    SignedOutPushSuppression.recordSessionEndedAccount(did, in: pushPresenceDefaults)
    if let endedState = authenticatedStates.removeValue(forKey: did) {
      await endedState.closeMLSForSignOut()
      endedState.cleanup()
    }
    accessOrder.removeAll { $0 == did }
    await ChatPendingSendStore.shared.settleInterruptedSends(accountDID: did)
    await AccountLocalDataPurger.purge(accountDID: did, scope: .rebuildableCachesOnly)
    LabelerDefinitionsDiskCache.remove(accountDID: did)
    TrendingTopicsDiskCache.remove(accountDID: did)
    FeedWidgetDataProvider.shared.clearWidgetData(for: did)
    IncomingSharedDraftHandler.clearStagedDrafts(for: did)
    WidgetHandoffStore.purgeTokens(forAccountDID: did)
    await IntentClientProvider.shared.invalidateClient(for: did)
    ThreadManager.clearPrefillCache()
    await MLSInviteLinkPreviewCache.shared.invalidateAll()
    await SpotlightEntityDonator.shared.removeAll()
  }

  // MARK: - Account Restriction & Reactivation

  enum AccountStatus: Equatable {
    case active
    case deactivated
    case takendown
    /// The server rejected the saved session; the account must sign in again.
    case reauthRequired
  }

  /// This preflight performs no target AppState construction or service initialization.
  private func readAccountStatus(client: ATProtoClient?, userDID: String) async -> AccountStatus {
    guard let client else { return .active }
    do {
      let (code, session) = try await client.com.atproto.server.getSession()
      let status = Self.accountStatus(
        responseCode: code, isActive: session?.active, status: session?.status
      )
      switch status {
      case .deactivated: logger.warning("Account is deactivated for DID: \(userDID)")
      case .takendown: logger.warning("Account is taken down for DID: \(userDID)")
      case .reauthRequired: logger.warning("Session check was rejected for DID: \(userDID)")
      case .active: break
      }
      return status
    } catch {
      let status = Self.accountStatus(forSessionCheckError: error)
      logger.debug("Session check failed (\(String(describing: status))): \(error.localizedDescription)")
      return status
    }
  }

  /// Maps a completed `getSession` response to an account status.
  nonisolated static func accountStatus(responseCode: Int, isActive: Bool?, status: String?) -> AccountStatus {
    if responseCode == 401 { return .reauthRequired }
    guard (200..<300).contains(responseCode) else { return .active }
    if isActive == false || status == "deactivated" { return .deactivated }
    if status == "takendown" || status == "suspended" { return .takendown }
    return .active
  }

  /// A failed session check only blocks a switch when the server rejected the session.
  /// Offline and server errors keep the old behavior so switching still works without a network.
  nonisolated static func accountStatus(forSessionCheckError error: Error) -> AccountStatus {
    isReauthenticationFailure(error) ? .reauthRequired : .active
  }

  /// True when `error` means the account's saved session is no longer accepted.
  nonisolated static func isReauthenticationFailure(_ error: Error) -> Bool {
    if let networkError = error as? Petrel.NetworkError {
      switch networkError {
      case .authenticationRequired, .expiredToken, .unauthorized, .authenticationFailed:
        return true
      case .responseError(let statusCode):
        return statusCode == 401
      default:
        return false
      }
    }
    if let xrpcError = error as? ATProtoXRPCError {
      return ["ExpiredToken", "InvalidToken", "AuthenticationRequired", "AuthMissing"]
        .contains(xrpcError.error)
    }
    if let petrelAuthError = error as? Petrel.AuthError {
      switch petrelAuthError {
      case .noActiveAccount, .invalidCredentials:
        return true
      default:
        // tokenRefreshFailed also covers circuit-breaker and transient failures.
        return false
      }
    }
    if let authError = error as? AuthError {
      if case .invalidSession = authError { return true }
      return false
    }
    if let accountSwitchError = error as? AccountSwitchError {
      if case .reauthenticationRequired = accountSwitchError { return true }
      return false
    }
    // Petrel keeps its gateway error type internal; match the cases that mean the nest
    // session itself is gone, not the upstream-service 401s it reports as `authenticationRequired`.
    if String(describing: type(of: error)).contains("GatewayError") {
      let description = String(describing: error)
      return ["sessionExpired", "invalidSession", "missingSession"].contains { description.contains($0) }
    }
    return false
  }

  /// Moves an already-published account to its restriction screen when the deferred status check
  /// finds it deactivated or taken down, pausing its services first as a switch would.
  private func applyRestrictedStatusAfterPublish(_ appState: AppState, client: ATProtoClient) async {
    let status = await readAccountStatus(client: client, userDID: appState.userDID)
    guard status == .deactivated || status == .takendown else { return }
    func stillCurrent() -> Bool {
      guard !isTransitioning, !isLoggingOut, case .authenticated(let current) = lifecycle else { return false }
      return current === appState && authManager.client === client
    }
    guard stillCurrent() else { return }
    do {
      try await appState.suspendForAccountSwitch()
    } catch {
      logger.error("Could not pause restricted account services: \(error.localizedDescription)")
    }
    guard stillCurrent() else { return }
    setLifecycle(status == .deactivated ? .deactivated(appState) : .takendown(appState))
  }

  func checkAccountStatus(for appState: AppState) async -> AppLifecycle {
    switch await readAccountStatus(client: appState.atProtoClient, userDID: appState.userDID) {
    case .active: return .authenticated(appState)
    case .deactivated: return .deactivated(appState)
    case .takendown: return .takendown(appState)
    case .reauthRequired: return .authenticated(appState)
    }
  }

  /// Attempts to reactivate a deactivated account and verifies confirmed active status
  func reactivateAccount(appState: AppState) async throws {
    guard let client = appState.atProtoClient else {
      throw GatewayPermissionError.clientUnavailable
    }

    guard !isTransitioning, !isLoggingOut, !composerSwitchQueue.isSwitching,
      !accountSwitchRequiresRestart
    else { throw AccountSwitchError.transitionInProgress }
    guard lifecycle.appState === appState,
      case .authenticated(let sourceDID) = authManager.state,
      sourceDID == appState.userDID,
      authManager.client === client
    else { throw AccountSwitchError.authenticatedAccountMismatch }
    // Reactivation owns source readiness until resume settles; logout waits for this operation.
    isTransitioning = true
    accountSwitchOperationBarrier.begin()
    defer {
      isTransitioning = false
      accountSwitchOperationBarrier.end()
    }

    // Call com.atproto.server.activateAccount
    let statusCode = try await client.com.atproto.server.activateAccount()
    guard statusCode >= 200 && statusCode < 300 else {
      throw NSError(
        domain: "blue.catbird.server",
        code: statusCode,
        userInfo: [
          NSLocalizedDescriptionKey: "Failed to reactivate account (server responded with code \(statusCode))."
        ]
      )
    }

    // Verify session status after activation - require 2xx, non-nil session with explicit active status and no restricted status
    let (getSessionCode, session) = try await client.com.atproto.server.getSession()
    guard getSessionCode >= 200 && getSessionCode < 300,
      let session = session,
      session.active == true,
      session.status == nil || session.status?.lowercased() == "active"
    else {
      let failureCode = (getSessionCode >= 200 && getSessionCode < 300) ? -1 : getSessionCode
      throw NSError(
        domain: "blue.catbird.server",
        code: failureCode,
        userInfo: [
          NSLocalizedDescriptionKey: "Account is not confirmed active after reactivation request."
        ]
      )
    }
    guard !isLoggingOut, lifecycle.appState === appState,
      case .authenticated(let verifiedDID) = authManager.state,
      verifiedDID == appState.userDID,
      authManager.client === client
    else { throw AccountSwitchError.authenticatedAccountMismatch }
    try await appState.resumeAfterInterruptedAccountSwitch(using: client)
    guard !isLoggingOut, lifecycle.appState === appState,
      case .authenticated(let resumedDID) = authManager.state,
      resumedDID == appState.userDID,
      authManager.client === client
    else { throw AccountSwitchError.authenticatedAccountMismatch }
    // Transition to active authenticated lifecycle only after its retained services resume.
    setLifecycle(.authenticated(appState))

    // Initialize the app state now that the account is active
    await appState.initialize()
  }

  /// Updates lifecycle state directly for testing or explicit restriction handling
  func setLifecycle(_ newLifecycle: AppLifecycle) {
    withAnimation(.snappy(duration: 0.32, extraBounce: 0.0)) {
      self.lifecycle = newLifecycle
    }
  }

  // MARK: - Account Management

  private func retireAccountAfterVerifiedSwitch(
    _ previousDID: String, targetDID: String, composerSwitchAttemptID: UUID?
  ) async throws {
    accountSwitchRequiresRestart = true
    if let composerSwitchAttemptID { retiredComposerSwitchAttempts.insert(composerSwitchAttemptID) }
    guard let previousState = authenticatedStates[previousDID] else {
      throw AccountSwitchError.recoveryFailed
    }
    try await previousState.retireAfterAccountSwitch()
    authenticatedStates.removeValue(forKey: previousDID)
    ChatComposerDraftStore.shared.removeAll(accountDID: previousDID)
    await ChatPendingSendStore.shared.settleInterruptedSends(accountDID: previousDID)
    MLSRequestClassificationStore.shared.removeAll(accountDID: previousDID)
    accessOrder.removeAll { $0 == previousDID }
  }

  private func markAccountSwitchRestartRequired(
    message: String = String(
      localized:
        "Catbird couldn’t finish switching accounts. Your draft is saved. Quit and reopen Catbird to continue.",
      comment: "Alert message when account switching requires restarting the app."
    )
  ) {
    accountSwitchRequiresRestart = true
    authManager.pendingAuthAlert = AuthenticationManager.AuthAlert(
      title: String(
        localized: "Restart Required", comment: "Alert title when app restart is required after account switch failure."
      ),
      message: message
    )
    lifecycle = .unauthenticated
  }

  /// Switch admission is synchronous, before lifecycle or pending handoffs change.
  @discardableResult
  func switchAccount(
    to userDID: String,
    composerTransfer: ComposerEditingSnapshot? = nil
  ) async -> AccountSwitchOutcome {
    let outcome = await performAccountSwitch(to: userDID, composerTransfer: composerTransfer)
    await reconcileAuthenticationAfterSwitch()
    return outcome
  }

  private func performAccountSwitch(
    to userDID: String,
    composerTransfer: ComposerEditingSnapshot?
  ) async -> AccountSwitchOutcome {
    guard !isTransitioning, !isLoggingOut, !composerSwitchQueue.isSwitching else { return .busy }
    guard !Task.isCancelled else { return .cancelled }
    guard !accountSwitchRequiresRestart else {
      return .failed("Restart Catbird before switching accounts again. Your draft has been preserved.")
    }
    guard let userDID = normalizedUserDID(userDID) else {
      return .failed(
        UserFacingError.message(
          for: AccountSwitchError.invalidDID,
          action: String(localized: "switch accounts", comment: "Action phrase when switching accounts fails")
        )
          ?? String(
            localized: "Invalid account identifier.", comment: "Error when account DID is invalid during account switch"
          )
      )
    }

    guard SettingsAccountOperationGate.activeAccountDID == nil else { return .busy }

    let admission = composerSwitchQueue.begin(
      to: userDID,
      transfer: composerTransfer,
      authenticatedAccountDID: readyAuthenticatedAccountDID,
      isTransitioning: isTransitioning
    )
    guard case .accepted(let attempt) = admission else {
      if case .rejected(let outcome) = admission { return outcome }
      return .busy
    }
    // A 401 seen while probing the target belongs to this switch's outcome, not to the
    // account that ends up active; it is replayed or dropped once the switch settles.
    authManager.beginDeferringAutoLogout()
    defer { authManager.endDeferringAutoLogout() }
    defer { retiredComposerSwitchAttempts.remove(attempt.id) }
    let previousLifecycle = lifecycle
    if let source = previousLifecycle.appState {
      admittedSwitchSource = (attempt.id, source)
    }
    defer {
      if admittedSwitchSource?.attemptID == attempt.id { admittedSwitchSource = nil }
    }
    lifecycle = .launching

    do {
      let attemptID = attempt.id
      let previousUserDID = previousLifecycle.userDID
      try await withTaskCancellationHandler {
        try await self.accountSwitchSerializer.serialize { [weak self] in
          guard let self = self else { return }
          try await self.performSwitchAccount(
            to: userDID,
            previousUserDID: previousUserDID,
            composerSwitchAttemptID: attemptID
          )
        }
      } onCancel: {
        Task { @MainActor in self.composerSwitchQueue.requestCancellation(id: attemptID) }
      }
      try checkSwitchTaskCancellation(attempt.id)
      guard readyAuthenticatedAccountDID == userDID else {
        throw AccountSwitchError.authenticatedAccountMismatch
      }
      return composerSwitchQueue.finish(id: attempt.id, authenticatedAccountDID: userDID)
    } catch {
      logger.error("Failed to switch account: \(error.localizedDescription)")
      // Logout or explicit invalidation may revoke this attempt while authentication suspends.
      guard composerSwitchQueue.isCurrent(id: attempt.id) else { return .cancelled }
      if accountSwitchRequiresRestart || retiredComposerSwitchAttempts.contains(attempt.id) {
        markAccountSwitchRestartRequired()
        composerSwitchQueue.fail(id: attempt.id)
        return .failed(
          "Catbird could not finish switching accounts safely. Restart the app; your draft has been preserved.")
      }
      // Recovery must finish even when the requesting picker task was cancelled.
      await Task { @MainActor in
        await self.recoverFromSwitchFailure(
          previousLifecycle: previousLifecycle, switchAttemptID: attempt.id
        )
      }.value
      guard composerSwitchQueue.isCurrent(id: attempt.id) else { return .cancelled }
      composerSwitchQueue.fail(id: attempt.id)
      if accountSwitchRequiresRestart {
        return .failed(
          "Catbird could not restore the previous account safely. Restart the app; your draft has been preserved.")
      }
      if case .reauthenticationRequired(let expiredDID) = error as? AccountSwitchError {
        // The rollback kept the previous account; the target is remembered for the sign-in prompt.
        authManager.markAccountNeedsReauthentication(did: expiredDID)
        return .needsReauthentication(accountDID: expiredDID)
      }
      // Any other failure is not a sign-in problem, so a later sign-out must not start
      // signing in to the account this switch was aiming at.
      authManager.discardExpiredAccountInfo(for: userDID)
      if error is SettingsAccountSwitchError {
        return .blockedBySettings(error.localizedDescription)
      }
      if error is CancellationError {
        return .cancelled
      }
      let message =
        UserFacingError.message(
          for: error,
          action: String(localized: "switch accounts", comment: "Action phrase when switching accounts fails")
        )
        ?? String(
          localized: "Couldn’t switch accounts. Try again.", comment: "Fallback error when switching accounts fails")
      return .failed(message)
    }
  }

  /// Runs once an explicit switch has settled. Auth changes raised during the switch were
  /// ignored by the auth observer, so they are applied here against the account now active.
  private func reconcileAuthenticationAfterSwitch() async {
    guard !isTransitioning, !isLoggingOut, !composerSwitchQueue.isSwitching,
      !accountSwitchRequiresRestart
    else { return }
    await authManager.reconcileDeferredGatewaySessionFailure()
    // Proof validation crosses actors; a newer switch may have started while awaiting it.
    guard !isTransitioning, !isLoggingOut, !composerSwitchQueue.isSwitching,
      !accountSwitchRequiresRestart
    else { return }
    if let deferred = authManager.takeDeferredAutoLogout() {
      if let deferredDID = deferred.did, deferredDID == authManager.state.userDID {
        logger.warning("Applying a sign-out that arrived during the account switch")
        await authManager.handleAutoLogoutFromPetrel(did: deferredDID, reason: deferred.reason)
      } else {
        logger.info("Dropping a sign-out from the account switch that isn’t for the active account")
      }
    }
    guard !isTransitioning, !isLoggingOut, !composerSwitchQueue.isSwitching,
      !accountSwitchRequiresRestart
    else { return }
    // Lifecycle still shows an account but authentication was lost: hand off to the
    // sign-in screen, which signs in to the expired account again automatically.
    if lifecycle.appState != nil, case .unauthenticated = authManager.state {
      logger.warning("Authentication was lost during the account switch; showing sign-in")
      composerSwitchQueue.invalidate()
      setLifecycle(.unauthenticated)
    }
  }

  // MARK: - Re-authentication Prompt

  /// Asks to sign in again to an account whose saved session expired.
  struct ReauthenticationPrompt: Identifiable, Equatable {
    let id = UUID()
    let did: String
    /// "@handle", or nil when no handle is known yet.
    let accountLabel: String?

    var message: String {
      let account = accountLabel ?? "this account"
      return "Your session for \(account) has expired. Sign in again to switch to this account."
    }
  }

  /// What a switch started outside the account picker should show the person.
  enum AccountSwitchFeedback: Equatable {
    case promptReauthentication(did: String)
    case toast(String)
  }

  /// Presented at the scene root while an account is still shown.
  var pendingReauthenticationPrompt: ReauthenticationPrompt?

  nonisolated static func feedback(for outcome: AccountSwitchOutcome) -> AccountSwitchFeedback? {
    switch outcome {
    case .needsReauthentication(let did):
      return .promptReauthentication(did: did)
    case .failed(let message), .blockedBySettings(let message):
      return .toast(message)
    case .busy:
      return .toast("Another account is still switching. Try again in a moment.")
    case .switched, .unchanged, .cancelled:
      return nil
    }
  }

  /// Shows the outcome of a switch started from the toolbar, a notification or a widget.
  func presentAccountSwitchOutcome(_ outcome: AccountSwitchOutcome) {
    switch Self.feedback(for: outcome) {
    case .promptReauthentication(let did):
      requestReauthenticationPrompt(for: did)
    case .toast(let message):
      lifecycle.appState?.toastManager.show(
        ToastItem(message: message, icon: "exclamationmark.triangle.fill")
      )
    case nil:
      break
    }
  }

  func requestReauthenticationPrompt(for did: String) {
    authManager.markAccountNeedsReauthentication(did: did)
    let handle = authManager.loginHandle(forAccount: did)
    pendingReauthenticationPrompt = ReauthenticationPrompt(
      did: did, accountLabel: handle.map { "@\($0)" }
    )
  }

  /// The person declined to sign in again; forget the expired target so nothing
  /// starts signing in to it later.
  func cancelReauthenticationPrompt() {
    guard let prompt = pendingReauthenticationPrompt else { return }
    pendingReauthenticationPrompt = nil
    discardExpiredAccountIfInactive(prompt.did)
  }

  /// Forgets an expired target only while a different account is active, so the sign-in
  /// screen's automatic re-sign-in for the active account is never disturbed.
  func discardExpiredAccountIfInactive(_ did: String) {
    guard lifecycle.appState != nil, lifecycle.userDID != did else { return }
    authManager.discardExpiredAccountInfo(for: did)
  }

  /// Puts authentication back on the active account after a sign-in attempt was abandoned.
  /// Starting OAuth leaves the auth state "authenticating"; without this the next switch
  /// would find no ready account.
  func restoreActiveAccountAfterAbandonedSignIn() async {
    guard !isTransitioning, !isLoggingOut, !composerSwitchQueue.isSwitching,
      let activeDID = lifecycle.appState?.userDID,
      authManager.state.userDID != activeDID
    else { return }
    do {
      try await authManager.switchToAccount(did: activeDID)
    } catch {
      logger.error("Could not restore the active account after sign-in was abandoned: \(error.localizedDescription)")
    }
  }

  private var readyAuthenticatedAccountDID: String? {
    guard !isTransitioning,
      case .authenticated(let appState) = lifecycle,
      case .authenticated(let authDID) = authManager.state,
      appState.userDID == authDID
    else { return nil }
    return authDID
  }

  private func validateSwitchAttempt(_ id: UUID?) throws {
    guard !isLoggingOut else { throw CancellationError() }
    if let id, !composerSwitchQueue.canContinue(id: id) { throw CancellationError() }
  }

  private func checkSwitchTaskCancellation(_ id: UUID?) throws {
    if let id, composerSwitchQueue.hasBegunCommit(id: id) { return }
    try Task.checkCancellation()
  }

  private func recoverFromSwitchFailure(
    previousLifecycle: AppLifecycle? = nil,
    switchAttemptID: UUID? = nil
  ) async {
    guard !isLoggingOut else { return }
    guard !accountSwitchRequiresRestart else {
      markAccountSwitchRestartRequired()
      return
    }
    if let switchAttemptID, !composerSwitchQueue.isCurrent(id: switchAttemptID) { return }
    accountSwitchOperationBarrier.begin()
    defer { accountSwitchOperationBarrier.end() }
    if let previousLifecycle, let previousState = previousLifecycle.appState {
      if authManager.state.userDID != previousState.userDID {
        do {
          try await authManager.switchToAccount(did: previousState.userDID)
        } catch {
          logger.error("Could not restore the previous account: \(error.localizedDescription)")
        }
      }
      if let switchAttemptID, !composerSwitchQueue.isCurrent(id: switchAttemptID) { return }
      if case .authenticated(let authDID) = authManager.state,
        authDID == previousState.userDID,
        let client = authManager.client,
        previousState.atProtoClient === client
      {
        previousState.isTransitioningAccounts = false
        authenticatedStates[authDID] = previousState
        updateAccessOrder(authDID)
        // Restricted source accounts retain their interstitial and cannot resume normal services.
        lifecycle = previousLifecycle
        if previousLifecycle.isAuthenticated {
          do {
            try await previousState.resumeAfterInterruptedAccountSwitch(using: client)
          } catch {
            markAccountSwitchRestartRequired(
              message:
                "Catbird could not safely resume the previous account's services. Your draft has been preserved. Restart the app to continue."
            )
          }
        }
        return
      }
      markAccountSwitchRestartRequired(
        message:
          "Catbird could not restore the original account after the switch failed. Your draft has been preserved. Restart the app to continue."
      )
      return
    }
    if case .authenticated(let authDID) = authManager.state, let client = authManager.client {
      // Do not turn a restricted session into an unrestricted one during recovery.
      if lifecycle.isRestricted, lifecycle.userDID == authDID { return }
      authenticatedStates.removeValue(forKey: authDID)
      let newAppState = makeAppState(userDID: authDID, client: client)
      if let container = modelContainerState.container {
        newAppState.composerDraftManager.setModelContext(container.mainContext)
        newAppState.notificationManager.setModelContext(container.mainContext)
      }
      authenticatedStates[authDID] = newAppState
      updateAccessOrder(authDID)
      lifecycle = .authenticated(newAppState)
    } else {
      lifecycle = .unauthenticated
    }
  }

  /// Runs one explicit switch with the MLS coordination the NSE and storage layers rely on.
  private func performSwitchAccount(
    to userDID: String,
    previousUserDID: String?,
    composerSwitchAttemptID: UUID
  ) async throws {
    logger.info("🔄 Switching to account: \(userDID)")
    defer {
      if let currentActive = self.lifecycle.userDID {
        Self.activeUserDIDBox.withLock { $0 = currentActive }
      }
    }

    if let oldUserDID = previousUserDID, oldUserDID != userDID {
      beginStorageMaintenance(for: oldUserDID)
      defer { endStorageMaintenance(for: oldUserDID) }
      logger.info("MLS: SQLite storage for previous user \(oldUserDID) is automatically persisted")
      NotificationCenter.default.post(
        name: .circleAccountInvalidated,
        object: self,
        userInfo: ["did": oldUserDID, "accountSwitch": true]
      )
    }

    try await transitionToAuthenticated(
      userDID: userDID,
      previousUserDID: previousUserDID,
      composerSwitchAttemptID: composerSwitchAttemptID
    )
  }

  func pendingComposerReopen(sourceSceneID: UUID, accountDID: String) -> PendingComposerReopen? {
    composerSwitchQueue.pendingReopen(
      sourceSceneID: sourceSceneID,
      accountDID: accountDID,
      authenticatedAccountDID: readyAuthenticatedAccountDID
    )
  }

  func claimComposerReopen(
    id: UUID, sourceSceneID: UUID, accountDID: String
  ) -> PendingComposerReopen? {
    composerSwitchQueue.claim(
      id: id,
      sourceSceneID: sourceSceneID,
      accountDID: accountDID,
      authenticatedAccountDID: readyAuthenticatedAccountDID
    )
  }

  /// Remove a specific account from local state.
  ///
  /// Keeps encrypted chats, MLS keys, Circle keys, and on-device Ask Catbird history by default
  /// so signing back in resumes them. Pass `erasingChats: true` to retire the MLS device and wipe
  /// all local data for this account.
  func removeAccount(_ userDID: String, erasingChats: Bool = false) async throws {
    logger.info("🗑️ Removing account state: \(userDID) (erasingChats: \(erasingChats))")

    if let appState = authenticatedStates[userDID] {
      if erasingChats {
        await appState.eraseMLSFromThisDevice()
      } else {
        await appState.closeMLSForSignOut()
      }
      appState.cleanup()
    } else if erasingChats {
      await AppState.retireAndWipeSecondaryAccountIfPossible(did: userDID)
    }

    let purgeScope: AccountLocalDataPurgeScope = erasingChats ? .allLocalData : .rebuildableCachesOnly
    await AccountLocalDataPurger.purge(accountDID: userDID, scope: purgeScope)
    SensitiveTempFileStore.purgeAll()
    ChatComposerDraftStore.shared.removeAll(accountDID: userDID)
    await ChatPendingSendStore.shared.removeAllAndWait(accountDID: userDID)
    MLSRequestClassificationStore.shared.removeAll(accountDID: userDID)
    ChatInboxTriageStore.removeAll(accountDID: userDID, in: chatInboxTriageDefaults)
    // Before the throwing reset below: a removal that fails there must still drop cached trends.
    TrendingTopicsDiskCache.remove(accountDID: userDID)

    authenticatedStates.removeValue(forKey: userDID)
    accessOrder.removeAll { $0 == userDID }

    NotificationCenter.default.post(
      name: .circleAccountInvalidated,
      object: self,
      userInfo: ["did": userDID]
    )
    SignedOutPushSuppression.recordSessionEndedAccount(userDID, in: pushPresenceDefaults)

    // Update widget account list after removal
    writeAccountsToAppGroup()
    publishPushPresence()
    // Stop showing the removed account's posts in widgets and Spotlight
    FeedWidgetDataProvider.shared.clearWidgetData(for: userDID)
    IncomingSharedDraftHandler.clearStagedDrafts(for: userDID)
    WidgetHandoffStore.purgeTokens(forAccountDID: userDID)
    await IntentClientProvider.shared.invalidateClient(for: userDID)
    await SpotlightEntityDonator.shared.removeAll()
  }

  /// Get AppState for a specific account without switching to it
  func getState(for userDID: String) -> AppState? {
    return authenticatedStates[userDID]
  }

  /// Check if an account has cached state
  func hasState(for userDID: String) -> Bool {
    return authenticatedStates[userDID] != nil
  }

  /// All DIDs that have cached authenticated state
  var authenticatedDIDs: [String] {
    return Array(authenticatedStates.keys)
  }

  /// The signed-in account a push's `recipient_account` hash names: the active account, one
  /// whose state is already in memory, or any other account signed in on this device.
  ///
  /// State exists in memory only for accounts opened since launch. A notification for an
  /// account that has not been opened yet must still resolve, or tapping it does nothing.
  func signedInAccountDID(matchingPushAccountHash hash: String) -> String? {
    var candidates: [String] = []
    if let activeDID = lifecycle.userDID { candidates.append(activeDID) }
    candidates.append(contentsOf: authenticatedDIDs)
    candidates.append(contentsOf: authManager.availableAccounts.map(\.did))
    candidates.append(contentsOf: PushAccountMatching.publishedAccountDIDs())
    return PushAccountMatching.accountDID(matchingHash: hash, among: candidates)
  }

  // MARK: - MLS Storage Maintenance

  func beginStorageMaintenance(for userDID: String) {
    storageMaintenanceUsers.insert(userDID)
  }

  func endStorageMaintenance(for userDID: String) {
    storageMaintenanceUsers.remove(userDID)
  }

  func isUserUnderStorageMaintenance(_ userDID: String) -> Bool {
    storageMaintenanceUsers.contains(userDID)
  }

  func prepareMLSStorageReset(for userDID: String) async {
    logger.info("MLS: Preparing AppState for storage reset: \(userDID)")
    guard let state = authenticatedStates[userDID] else {
      logger.info("MLS: No cached AppState for \(userDID) - nothing to reset")
      return
    }
    await state.prepareMLSStorageReset()
  }

  // MARK: - Memory Management

  private func updateAccessOrder(_ userDID: String) {
    accessOrder.removeAll { $0 == userDID }
    accessOrder.append(userDID)
  }

  private func evictLRUIfNeeded() async {
    guard authenticatedStates.count > maxCachedAccounts else { return }
    let toEvict = authenticatedStates.count - maxCachedAccounts

    for _ in 0..<toEvict {
      guard let lruDID = accessOrder.first else { break }
      if lifecycle.userDID == lruDID {
        continue
      }

      logger.debug("♻️ Evicting LRU account: \(lruDID)")
      if let appState = authenticatedStates[lruDID] {
        await appState.prepareMLSStorageReset()
        appState.cleanup()
      }

      authenticatedStates.removeValue(forKey: lruDID)
      accessOrder.removeFirst()
    }
  }

  private func scheduleEvictLRUIfNeeded() {
    Task {
      await evictLRUIfNeeded()
    }
  }

  func clearInactiveAccounts() async {
    let activeUserDID = lifecycle.userDID
    let inactiveAccounts = authenticatedStates.keys.filter { $0 != activeUserDID }

    for did in inactiveAccounts {
      if let appState = authenticatedStates[did] {
        await appState.prepareMLSStorageReset()
        appState.cleanup()
      }

      authenticatedStates.removeValue(forKey: did)
      accessOrder.removeAll { $0 == did }
    }

    logger.info("🗑️ Cleared \(inactiveAccounts.count) inactive account(s)")
  }

  // MARK: - Public Accessors

  /// The auth client can switch before the departing account's views unmount.
  /// Do not let those views ask for a grant for the incoming account.
  func allowsPermissionRequest(for did: String) -> Bool {
    !isTransitioning && !isLoggingOut && lifecycle.userDID == did
  }

  /// Access the authentication manager (for login flows, account management)
  var authentication: AuthenticationManager {
    authManager
  }

  // MARK: - E2E Re-login

  #if DEBUG
    /// Perform a fresh login for E2E mode when tokens have expired
    /// This is needed for PDSs with very short token lifetimes where refresh tokens also expire
    /// - Returns: true if re-login succeeded, false otherwise
    func e2eRelogin() async -> Bool {
      guard isE2EMode, let user = e2eUser, let pass = e2ePass else {
        logger.error("[E2E-RELOGIN] Not in E2E mode or missing credentials")
        return false
      }

      logger.info("[E2E-RELOGIN] Performing fresh login for: \(user) (token refresh only, no state transition)")
      do {
        let pdsURL = e2ePdsURL.flatMap { URL(string: $0) }
        try await authManager.loginWithPasswordForE2E(identifier: user, password: pass, pdsURL: pdsURL)

        if case .authenticated(let userDID) = authManager.state {
          logger.info("[E2E-RELOGIN] Re-login successful for: \(userDID)")

          // CRITICAL: Update the cached AppState's client with the fresh one from authManager
          // This ensures subsequent API calls use the new session tokens
          if let cachedAppState = authenticatedStates[userDID], let freshClient = authManager.client {
            cachedAppState.updateClient(freshClient)
            logger.info("[E2E-RELOGIN] Updated cached AppState with fresh client")
          }

          return true
        } else {
          logger.error("[E2E-RELOGIN] Re-login completed but auth state is not authenticated")
          return false
        }
      } catch {
        logger.error("[E2E-RELOGIN] Re-login failed: \(error)")
        return false
      }
    }
  #endif

  // MARK: - Widget Data

  /// Write current account list to App Group for widget extension
  private func writeAccountsToAppGroup(
    in defaults: UserDefaults? = AppGroupConstants.sharedDefaults
  ) {
    let accounts = authManager.availableAccounts.map { info in
      WidgetAccount(
        did: info.did,
        handle: info.cachedHandle ?? info.handle ?? info.did,
        displayName: info.cachedDisplayName ?? info.cachedHandle ?? info.handle ?? info.did,
        avatarURL: info.cachedAvatarURL?.absoluteString
      )
    }

    if let data = SharedIPCSerialization.encode(accounts, context: "AppStateManager.writeAccountsToAppGroup") {
      defaults?.set(data, forKey: AppGroupConstants.UserDefaultsKeys.widgetAccounts)
    }

    // Published for the Notification Service Extension: it matches the
    // `recipient_account` push-payload hash against these DIDs to target the
    // right account on notification tap (covers accounts without an MLS DB).
    defaults?.set(accounts.map { $0.did }, forKey: AppGroupConstants.UserDefaultsKeys.knownAccountDIDs)

    // The widgets and App Intents read this as "an account is signed in".
    if let activeDID = lifecycle.userDID {
      defaults?.set(activeDID, forKey: AppGroupConstants.UserDefaultsKeys.activeAccountDID)
    } else {
      defaults?.removeObject(forKey: AppGroupConstants.UserDefaultsKeys.activeAccountDID)
    }
  }

  // MARK: - Debugging

  /// Get statistics about cached accounts
  var stats: String {
    """
    AppStateManager Stats:
    - Lifecycle: \(lifecycle)
    - Total cached accounts: \(authenticatedStates.count)
    - Access order: \(accessOrder.joined(separator: ", "))
    """
  }

  #if DEBUG
    /// The e2e fixture's passive age check: no requirement, and it never prompts.
    private struct E2EFixtureAgeChecker: AgeRegulatoryChecking {
      func preflight() async -> PlatformAgeSignal { PlatformAgeSignal(requirement: .none) }
      #if canImport(UIKit)
        @MainActor
        func requestAgeBand(from viewController: UIViewController) async throws -> AgeBand? { nil }
      #endif
    }

    @ObservationIgnored
    private var appStateFactoryForTesting: (@MainActor (String, ATProtoClient) -> AppState)?

    func setAppStateFactoryForTesting(_ factory: (@MainActor (String, ATProtoClient) -> AppState)?) {
      self.appStateFactoryForTesting = factory
    }
  #endif

  @MainActor
  private func makeAppState(userDID: String, client: ATProtoClient) -> AppState {
    #if DEBUG
      if let factory = appStateFactoryForTesting {
        return factory(userDID, client)
      }
    #endif
    return AppState(userDID: userDID, client: client)
  }
}
