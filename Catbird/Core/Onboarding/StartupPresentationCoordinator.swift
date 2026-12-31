import AuthenticationServices
import OSLog
import SwiftUI
import UserNotifications

/// Ordered post-login startup modal queue:
/// 1. Community Standards agreement
/// 2. Welcome Onboarding (including Signup Queue when active)
/// 3. First-Install Setup (Push, Encrypted Chat, Circles)
/// 4. Feature NUX announcements
///
/// Presenting all four from a single `.sheet(item:)` guarantees startup sheets never collide,
/// never deadlock across iOS/macOS, and never fire over an active post composer, Settings sheet,
/// or external URL intent.
@MainActor
@Observable
final class StartupPresentationCoordinator {
  enum ActiveSheet: Identifiable, Equatable {
    case communityStandards(accountDID: String)
    case welcomeOnboarding(accountDID: String)
    case firstInstallSetup(accountDID: String, options: FirstInstallSetupOptions)
    case nuxAnnouncement(accountDID: String, nuxID: NuxID)

    var id: String {
      switch self {
      case .communityStandards(let did):
        return "communityStandards.\(did)"
      case .welcomeOnboarding(let did):
        return "welcomeOnboarding.\(did)"
      case .firstInstallSetup(let did, _):
        return "firstInstallSetup.\(did)"
      case .nuxAnnouncement(let did, let nuxID):
        return "nux.\(did).\(nuxID.rawValue)"
      }
    }

    var accountDID: String {
      switch self {
      case .communityStandards(let did),
           .welcomeOnboarding(let did),
           .firstInstallSetup(let did, _),
           .nuxAnnouncement(let did, _):
        return did
      }
    }
  }

  var activeSheet: ActiveSheet?
  private(set) var evaluationRevision: UInt64 = 0

  @ObservationIgnored private var evaluatedWelcomeAccountDID: String?
  @ObservationIgnored private var pendingReevaluationTask: Task<Void, Never>?
  @ObservationIgnored private let logger = Logger(
    subsystem: "blue.catbird",
    category: "StartupPresentationCoordinator"
  )

  func resetForAccountSwitch(to newDID: String) {
    pendingReevaluationTask?.cancel()
    pendingReevaluationTask = nil
    if activeSheet?.accountDID != newDID {
      activeSheet = nil
    }
    if evaluatedWelcomeAccountDID != newDID {
      evaluatedWelcomeAccountDID = nil
    }
    evaluationRevision &+= 1
  }

  func scheduleReevaluation(delayMilliseconds: Int = 350) {
    pendingReevaluationTask?.cancel()
    pendingReevaluationTask = Task { @MainActor [weak self] in
      try? await Task.sleep(for: .milliseconds(delayMilliseconds))
      guard !Task.isCancelled, let self else { return }
      self.evaluationRevision &+= 1
    }
  }

  func dismissActiveSheet(
    appState: AppState,
    requeueAfterDismiss: Bool = true
  ) {
    guard let dismissed = activeSheet else { return }
    activeSheet = nil
    handleSheetDismissed(dismissed, appState: appState, requeueAfterDismiss: requeueAfterDismiss)
  }

  func handleSheetDismissed(
    _ dismissed: ActiveSheet,
    appState: AppState,
    requeueAfterDismiss: Bool = true
  ) {
    switch dismissed {
    case .communityStandards:
      break
    case .welcomeOnboarding(let did):
      if appState.userDID == did,
         appState.onboardingManager.showWelcomeSheet,
         appState.ageAccess.allows(.generalContent) {
        appState.onboardingManager.completeWelcomeOnboarding(for: did)
      }
    case .firstInstallSetup:
      break
    case .nuxAnnouncement(_, let nuxID):
      if appState.nuxPresenter.activeAnnouncement == nuxID {
        appState.nuxPresenter.dismissActiveAnnouncement()
      }
    }
    if requeueAfterDismiss {
      scheduleReevaluation(delayMilliseconds: 350)
    }
  }

  func evaluateIfNeeded(
    appState: AppState,
    sceneContext: SceneNavigationContext,
    isBlockedByOtherModal: Bool
  ) async {
    let did = appState.userDID
    guard !did.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }

    // Drop any sheet belonging to a previous account immediately.
    if let current = activeSheet, current.accountDID != did {
      activeSheet = nil
    }

    // If platform age access withdrew general content while Welcome or NUX was up,
    // close it without marking Welcome completed.
    if let current = activeSheet {
      switch current {
      case .welcomeOnboarding, .nuxAnnouncement:
        if !appState.ageAccess.allows(.generalContent) {
          activeSheet = nil
        }
      case .communityStandards, .firstInstallSetup:
        break
      }
    }

    // Never stack or replace an active startup sheet.
    guard activeSheet == nil else { return }

    // Never fire over a composer (from any host), Settings, account switcher, external intent, or account transition.
    guard !isBlockedByOtherModal,
          sceneContext.postComposerRequest == nil,
          sceneContext.settingsRequest == nil,
          !sceneContext.isAccountSwitcherPresented,
          !appState.isTransitioningAccounts,
          !sceneContext.isInvalidated else {
      return
    }

    // 1. Community Standards Gate (highest priority).
    if !CommunityStandards.applyPendingAcceptanceIfNeeded(for: did) {
      activeSheet = .communityStandards(accountDID: did)
      return
    }

    // 2. Welcome Onboarding (includes SignupQueuedView).
    if evaluatedWelcomeAccountDID != did {
      evaluatedWelcomeAccountDID = did
      await evaluateWelcomeOnboarding(for: appState)
      guard !Task.isCancelled, Self.isAccountActive(appState, expectedDID: did),
            activeSheet == nil, !isBlockedByOtherModal,
            sceneContext.postComposerRequest == nil,
            sceneContext.settingsRequest == nil,
            !sceneContext.isAccountSwitcherPresented else {
        return
      }
    }

    if appState.onboardingManager.showWelcomeSheet {
      if appState.ageAccess.allows(.generalContent) {
        activeSheet = .welcomeOnboarding(accountDID: did)
      }
      return
    }

    // 3. First-Install Setup Sheet (before NUX so macOS & iOS never deadlock).
    if !FirstInstallSetupPolicy.isAutomatedLaunch() {
      let accountHash = ExperimentalSettings.shared.accountHash(for: did)
      if !FirstInstallSetupPolicy.hasCompleted(for: did, accountHash: accountHash) {
        let completedOnDevice = FirstInstallSetupPolicy.hasCompletedOnDevice()
        if !completedOnDevice {
          try? await Task.sleep(for: .milliseconds(350))
          guard !Task.isCancelled, Self.isAccountActive(appState, expectedDID: did),
                activeSheet == nil, !isBlockedByOtherModal,
                sceneContext.postComposerRequest == nil,
                sceneContext.settingsRequest == nil,
                !sceneContext.isAccountSwitcherPresented else {
            return
          }

          if appState.circleCapabilityProbeState == .running {
            try? await Task.sleep(for: .milliseconds(900))
            guard !Task.isCancelled, Self.isAccountActive(appState, expectedDID: did),
                  activeSheet == nil, !isBlockedByOtherModal,
                  sceneContext.postComposerRequest == nil,
                  sceneContext.settingsRequest == nil,
                  !sceneContext.isAccountSwitcherPresented else {
              return
            }
          }
        }

        let notificationStatus = completedOnDevice
          ? .notDetermined
          : await currentNotificationAuthorizationStatus()
        guard !Task.isCancelled, Self.isAccountActive(appState, expectedDID: did),
              activeSheet == nil, !isBlockedByOtherModal,
              sceneContext.postComposerRequest == nil,
              sceneContext.settingsRequest == nil,
              !sceneContext.isAccountSwitcherPresented else {
          return
        }

        let input = FirstInstallSetupEligibilityInput(
          accountDID: did,
          alreadyCompleted: FirstInstallSetupPolicy.hasCompleted(for: did, accountHash: accountHash),
          hasCompletedOnDevice: completedOnDevice,
          isWelcomeOnboardingShowing: appState.onboardingManager.showWelcomeSheet,
          hasCompletedWelcomeOnboarding: appState.onboardingManager.hasCompletedWelcome(for: did),
          hasAcceptedCommunityStandards: CommunityStandards.hasAcceptedCurrentVersion(for: did),
          isAutomatedTest: FirstInstallSetupPolicy.isAutomatedLaunch(),
          isTransitioningAccounts: appState.isTransitioningAccounts,
          allowsGeneralContent: appState.ageAccess.allows(.generalContent),
          hasActiveNuxAnnouncement: false,
          isCircleProbeFinished: appState.circleCapabilityProbeState != .running,
          notificationAuthorizationStatus: notificationStatus,
          isMLSRuntimeAllowed: appState.isMLSRuntimeAllowed,
          shouldPresentMLSIntro: ExperimentalSettings.shared.shouldPresentMLSIntro(for: did),
          circlesEnabled: appState.circlesEnabled,
          circleSetupOffered: appState.circleSetupOffered
        )

        switch FirstInstallSetupPolicy.evaluate(input) {
        case .present(let options):
          activeSheet = .firstInstallSetup(accountDID: did, options: options)
          return
        case .skipAndMarkCompleted:
          FirstInstallSetupPolicy.markCompleted(for: did, accountHash: accountHash)
        case .deferPresentation:
          return
        case .alreadyCompleted:
          break
        }
      }
    }

    // 4. Feature NUX Announcements (lowest priority, after onboarding & setup).
    guard appState.ageAccess.allows(.generalContent) else { return }
    appState.nuxPresenter.evaluateAndPresentIfNeeded(
      isWelcomeShowing: appState.onboardingManager.showWelcomeSheet,
      isComposerShowing: sceneContext.postComposerRequest != nil
    )
    if let nuxID = appState.nuxPresenter.activeAnnouncement {
      logger.info("Presenting queued NUX announcement: \(nuxID.rawValue, privacy: .public)")
      activeSheet = .nuxAnnouncement(accountDID: did, nuxID: nuxID)
    }
  }

  static func shouldPresentWelcomeOnboarding(
    isPendingReplay: Bool,
    isNewAccount: Bool,
    pendingContext: StarterPackPendingContext?
  ) -> Bool {
    isPendingReplay || isNewAccount || pendingContext?.entryIntent == .signup
  }

  private func evaluateWelcomeOnboarding(for appState: AppState) async {
    let did = appState.userDID
    let onboarding = appState.onboardingManager
    guard Self.prepareWelcome(for: did, onboarding: onboarding, packs: .shared) else { return }
    await onboarding.checkForWelcomeOnboarding(
      client: appState.client, for: did, isFirstLogin: onboarding.isManualWelcomeReplay)
  }

  static func prepareWelcome(
    for did: String, onboarding: OnboardingManager, packs: StarterPackOnboardingManager,
    defaults: UserDefaults = .standard
  ) -> Bool {
    guard !did.isEmpty, onboarding.accountDID == did else { return false }
    let replay = onboarding.consumePendingWelcomeReplay(for: did)
    // An unbound starter pack may have been saved for a different login.
    let signup = shouldPresentWelcomeOnboarding(
      isPendingReplay: false, isNewAccount: NewAccountOnboardingMarker.consumeRecentSignup(defaults: defaults),
      pendingContext: packs.joinAccountDID == did ? packs.pendingContext : nil)
    guard replay || !onboarding.hasCompletedWelcome(for: did) else { return false }
    onboarding.isManualWelcomeReplay = replay
    if replay || onboarding.beginOrResumeWelcome(for: did, isSignup: signup) { return true }
    // Existing accounts skip setup without affecting an accepted starter pack.
    onboarding.completeWelcomeOnboarding(for: did)
    return false
  }

  private func currentNotificationAuthorizationStatus() async -> UNAuthorizationStatus {
    guard Bundle.main.bundleIdentifier != nil else { return .notDetermined }
    let settings = await UNUserNotificationCenter.current().notificationSettings()
    return settings.authorizationStatus
  }

  private static func isAccountActive(_ appState: AppState, expectedDID: String) -> Bool {
    AppStateManager.shared.lifecycle.appState === appState
      && !appState.isTransitioningAccounts
      && appState.userDID == expectedDID
  }
}

/// Hosts the unified post-login startup modal queue on both iOS and macOS.
struct StartupPresentationQueueModifier: ViewModifier {
  @Environment(AppState.self) private var appState
  @Environment(AppStateManager.self) private var appStateManager
  @Environment(SceneNavigationContext.self) private var sceneContext
  @Environment(\.webAuthenticationSession) private var webAuthenticationSession

  let isBlockedByOtherModal: Bool

  @State private var coordinator = StartupPresentationCoordinator()

  private struct EvaluationKey: Equatable {
    let accountDID: String
    let isTransitioningAccounts: Bool
    let allowsGeneralContent: Bool
    let showWelcomeSheet: Bool
    let hasCompletedWelcome: Bool
    let isCircleProbeFinished: Bool
    let circlesEnabled: Bool
    let circleSetupOffered: Bool
    let activeNuxAnnouncement: NuxID?
    let hasActiveComposer: Bool
    let hasActiveSettings: Bool
    let isAccountSwitcherPresented: Bool
    let isBlockedByOtherModal: Bool
    let evaluationRevision: UInt64
  }

  private var evaluationKey: EvaluationKey {
    EvaluationKey(
      accountDID: appState.userDID,
      isTransitioningAccounts: appState.isTransitioningAccounts,
      allowsGeneralContent: appState.ageAccess.allows(.generalContent),
      showWelcomeSheet: appState.onboardingManager.showWelcomeSheet,
      hasCompletedWelcome: appState.onboardingManager.hasCompletedWelcome,
      isCircleProbeFinished: appState.circleCapabilityProbeState != .running,
      circlesEnabled: appState.circlesEnabled,
      circleSetupOffered: appState.circleSetupOffered,
      activeNuxAnnouncement: appState.nuxPresenter.activeAnnouncement,
      hasActiveComposer: sceneContext.postComposerRequest != nil,
      hasActiveSettings: sceneContext.settingsRequest != nil,
      isAccountSwitcherPresented: sceneContext.isAccountSwitcherPresented,
      isBlockedByOtherModal: isBlockedByOtherModal,
      evaluationRevision: coordinator.evaluationRevision
    )
  }

  func body(content: Content) -> some View {
    content
      .onChange(of: appState.userDID) { _, newDID in
        coordinator.resetForAccountSwitch(to: newDID)
      }
      .onChange(of: sceneContext.postComposerRequest != nil) { wasShowing, isShowing in
        if wasShowing && !isShowing {
          coordinator.scheduleReevaluation(delayMilliseconds: 300)
        }
      }
      .onChange(of: sceneContext.settingsRequest != nil) { wasShowing, isShowing in
        if wasShowing && !isShowing {
          coordinator.scheduleReevaluation(delayMilliseconds: 300)
        }
      }
      .onChange(of: sceneContext.isAccountSwitcherPresented) { wasShowing, isShowing in
        if wasShowing && !isShowing {
          coordinator.scheduleReevaluation(delayMilliseconds: 300)
        }
      }
      .onChange(of: isBlockedByOtherModal) { wasBlocked, isBlocked in
        if wasBlocked && !isBlocked {
          coordinator.scheduleReevaluation(delayMilliseconds: 300)
        }
      }
      .task(id: evaluationKey) {
        await coordinator.evaluateIfNeeded(
          appState: appState,
          sceneContext: sceneContext,
          isBlockedByOtherModal: isBlockedByOtherModal
        )
      }
      .sheet(
        item: Binding(
          get: { coordinator.activeSheet },
          set: { next in
            if next == nil {
              coordinator.dismissActiveSheet(appState: appState)
            }
          }
        )
      ) { sheet in
        sheetContent(for: sheet)
      }
  }

  @ViewBuilder
  private func sheetContent(for sheet: StartupPresentationCoordinator.ActiveSheet) -> some View {
    switch sheet {
    case .communityStandards(let accountDID):
      CommunityStandardsAgreementView(
        declineTitle: "Sign Out",
        onAgree: {
          CommunityStandards.recordAcceptance(for: accountDID)
          coordinator.dismissActiveSheet(appState: appState)
        },
        onCancel: {
          coordinator.dismissActiveSheet(appState: appState, requeueAfterDismiss: false)
          Task { await appStateManager.logout() }
        }
      )
      .applyAppStateEnvironment(appState)
      .environment(sceneContext)

    case .welcomeOnboarding:
      WelcomeOnboardingView(
        isReplay: appState.onboardingManager.isManualWelcomeReplay,
        initialStep: appState.onboardingManager.requestedWelcomeStartStep,
        onDismissOverride: {
          coordinator.dismissActiveSheet(appState: appState)
        }
      )
      .applyAppStateEnvironment(appState)
      .environment(sceneContext)

    case .firstInstallSetup(let accountDID, let options):
      FirstInstallSetupSheet(
        options: options,
        onContinue: { selection, executor in
          let result = await executor.performContinue(
            options: options,
            selection: selection,
            actions: makeFirstInstallActions(
              for: accountDID,
              alsoAuthorizeCircles: selection.enableCircles && options.circlesMode == .needsAuthorization
            )
          )
          if case .finished = result, coordinator.activeSheet?.accountDID == accountDID {
            coordinator.dismissActiveSheet(appState: appState)
          }
          return result
        },
        onNotNow: { executor in
          _ = executor.performNotNow(
            actions: makeFirstInstallActions(for: accountDID, alsoAuthorizeCircles: false)
          )
          if coordinator.activeSheet?.accountDID == accountDID {
            coordinator.dismissActiveSheet(appState: appState)
          }
        },
        onFinishBackup: {
          if coordinator.activeSheet?.accountDID == accountDID {
            coordinator.dismissActiveSheet(appState: appState)
          }
        }
      )
      .applyAppStateEnvironment(appState)
      .environment(sceneContext)
      .fontManager(appState.fontManager)

    case .nuxAnnouncement(_, let nuxID):
      NuxAnnouncementView(nuxID: nuxID) {
        appState.nuxPresenter.dismissActiveAnnouncement()
        coordinator.dismissActiveSheet(appState: appState)
      }
      .applyAppStateEnvironment(appState)
      .environment(sceneContext)
    }
  }

  /// - Parameter alsoAuthorizeCircles: Ask for the Circles permission on the same consent page
  ///   as encrypted chat, so the person grants everything Continue needs at once.
  private func makeFirstInstallActions(
    for accountDID: String,
    alsoAuthorizeCircles: Bool
  ) -> FirstInstallSetupActions {
    let accountHash = ExperimentalSettings.shared.accountHash(for: accountDID)
    let activeAppState = appState
    let session = webAuthenticationSession

    return FirstInstallSetupActions(
      enablePushNotifications: {
        await activeAppState.notificationManager.enableNotifications(expectedAccountDID: accountDID)
      },
      optInToMLSChat: {
        try await activeAppState.setUpEncryptedChatFromSetup(
          additionalScopes: alsoAuthorizeCircles ? [GatewayPermission.circleSpaces.scopeString] : [],
          present: { authURL in
            try await session.presentEncryptedChatConsent(authURL)
          }
        )
      },
      optOutOfMLSChat: {
        try await activeAppState.optOutOfMLSChat()
      },
      persistShowCirclesEntry: { enabled in
        UserDefaults.standard.set(enabled, forKey: FeedsDrawerPreferences.showCirclesEntryKey)
      },
      enableCircles: {
        try await CircleEnablement.enable(appState: activeAppState, using: session)
      },
      markSetupCompleted: {
        FirstInstallSetupPolicy.markCompleted(for: accountDID, accountHash: accountHash)
      },
      isCurrentAccountStillActive: {
        AppStateManager.shared.lifecycle.appState === activeAppState
          && !activeAppState.isTransitioningAccounts
          && activeAppState.userDID == accountDID
      }
    )
  }
}
