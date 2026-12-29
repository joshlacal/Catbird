import CatbirdShared
import Foundation
import OSLog
import Petrel

// MARK: - ProfileScreenCoordinator

/// Shared business logic and menu descriptor factory for `ProfileViewController` (iOS)
/// and `UnifiedProfileView` (macOS).
@MainActor
enum ProfileScreenCoordinator {
  struct LabelsOnMeData {
    let labels: [ComAtprotoLabelDefs.Label]
    let targetDescription: String
    let viewerDID: String
    let reportingService: ReportingService
  }

  /// Whether the Mute/Unmute item should say Unmute. `viewer.muted` is also true for a mute
  /// that comes from a subscribed mute list (the AppView ORs the two), and unmuteActor cannot
  /// remove that, so only list-muted profiles ask the graph's direct-mute cache. Every other
  /// profile answers from its viewer state without a lookup.
  static func directMuteState(
    muted: Bool?,
    isListMuted: Bool,
    directMuteLookup: () async -> Bool
  ) async -> Bool {
    guard isListMuted else { return muted == true }
    return await directMuteLookup()
  }

  static func profileShareURL(for profile: AppBskyActorDefs.ProfileViewDetailed) -> URL? {
    URL(string: "https://bsky.app/profile/\(profile.handle.description)")
  }

  static func searchPostsForProfile(
    _ profile: AppBskyActorDefs.ProfileViewDetailed,
    sceneContext: SceneNavigationContext
  ) {
    let queryHandle = "from:\(profile.handle.description) "
    sceneContext.navigationManager.clearPath(for: 1)
    if let selectTab = sceneContext.navigationManager.tabSelection {
      selectTab(1)
    } else {
      sceneContext.navigationManager.updateCurrentTab(1)
    }
    sceneContext.pendingSearchRequest = AppState.SearchRequest(
      query: queryHandle,
      focus: .posts,
      originProfileDID: profile.did.didString()
    )
  }

  static func toggleMutedReposts(
    for did: String,
    handle: String,
    currentlyMuted: Bool,
    appState: AppState
  ) {
    let nextMuted = !currentlyMuted
    appState.feedFilterSettings.setRepostMuted(nextMuted, for: did)
    appState.toastManager.show(
      ToastItem(
        message: nextMuted
          ? String(
            localized: "Hiding reposts from @\(handle)",
            comment: "Toast shown when hiding reposts from an account in feeds — %1$@ is the handle (without @)."
          )
          : String(
            localized: "Showing reposts from @\(handle)",
            comment:
              "Toast shown when showing reposts from an account in feeds again — %1$@ is the handle (without @)."
          ),
        icon: "arrow.2.squarepath"
      )
    )
  }

  @discardableResult
  static func toggleLabelerSubscription(
    viewModel: ProfileViewModel,
    wasSubscribed: Bool,
    appState: AppState,
    logger: Logger
  ) async -> Bool {
    do {
      if wasSubscribed {
        try await viewModel.unsubscribeFromLabeler()
      } else {
        try await viewModel.subscribeToLabeler()
      }
      return true
    } catch {
      logger.error("Error toggling labeler subscription: \(error.localizedDescription)")
      appState.toastManager.showError(
        error,
        action: wasSubscribed
          ? String(
            localized: "unsubscribe",
            comment: "Action phrase when unsubscribing from a moderation labeler fails."
          )
          : String(
            localized: "subscribe",
            comment: "Action phrase when subscribing to a moderation labeler fails."
          )
      )
      return false
    }
  }

  static func labelsOnMeData(
    for profile: AppBskyActorDefs.ProfileViewDetailed,
    appState: AppState
  ) -> LabelsOnMeData? {
    guard let client = appState.atProtoClient else { return nil }
    let reportingService = ReportingService(client: client)
    let localLabelers =
      (try? appState.preferencesManager.getLocalPreferences())?.labelers.map { $0.did.didString() } ?? []
    let subscribed = Set(localLabelers)
      .union([ReportingService.officialBlueskyDID])
      .union(AutomatedFunnelLabelPolicy.defaultTrustedLabelerDIDs)
    let labels = AccountLabelPresentation.accountLabels(
      profile.labels ?? [],
      subjectDID: profile.did.didString(),
      subscribedIssuers: subscribed
    )
    return LabelsOnMeData(
      labels: labels,
      targetDescription: String(
        localized: "Account @\(profile.handle.description)",
        comment: "Target description in the account moderation labels sheet — %1$@ is the account handle (without @)."
      ),
      viewerDID: appState.userDID,
      reportingService: reportingService
    )
  }

  static func germAction(
    for profile: AppBskyActorDefs.ProfileViewDetailed,
    loadedForViewerDID: String?,
    appState: AppState,
    sceneContext: SceneNavigationContext,
    platform: String
  ) -> GermProfileAction? {
    guard !sceneContext.isInvalidated,
      sceneContext.accountDID == appState.userDID,
      AppStateManager.shared.lifecycle.appState === appState,
      !AppStateManager.shared.authentication.isSwitchingAccount,
      let loadedForViewerDID, loadedForViewerDID == appState.userDID
    else { return nil }
    return GermProfileAction.make(
      metadata: profile.associated?.germ,
      profileDID: profile.did.didString(),
      viewerDID: appState.userDID,
      loadedForViewerDID: loadedForViewerDID,
      profileFollowsViewer: profile.viewer?.followedBy != nil,
      isBlocked: profile.viewer?.blocking != nil
        || profile.viewer?.blockedBy == true
        || profile.viewer?.blockingByList != nil,
      platform: platform
    )
  }

  static func currentUserMenuDescriptor(
    profile: AppBskyActorDefs.ProfileViewDetailed?,
    appState: AppState,
    isSignOutBusy: Bool
  ) -> ProfileMenuDescriptor {
    ProfileMenuDescriptor.currentUser(
      context: ProfileCurrentUserMenuContext(
        did: profile?.did.didString() ?? (appState.userDID.isEmpty ? nil : appState.userDID),
        shareURL: profile.flatMap(Self.profileShareURL(for:)),
        isLiveFeatureEnabled: CatbirdFeatures.live,
        hasActiveLiveStatus: appState.liveStatusManager.hasActiveLiveStatus,
        isSignOutBusy: isSignOutBusy,
        isDeveloperModeEnabled: appState.appSettings.atprotoDeveloperMode
      )
    )
  }

  struct OtherUserMenuInput {
    let profile: AppBskyActorDefs.ProfileViewDetailed
    let viewModel: ProfileViewModel
    let appState: AppState
    let hasGermAction: Bool
    let verificationAction: ProfileVerificationAction?
    let isMuting: Bool
    let muteRemainingDescription: String?
    let isBlocking: Bool
  }

  static func otherUserMenuDescriptor(input: OtherUserMenuInput) -> ProfileMenuDescriptor {
    let did = input.profile.did.didString()
    return ProfileMenuDescriptor.otherUser(
      context: ProfileOtherUserMenuContext(
        did: did,
        handle: input.profile.handle.description,
        shareURL: Self.profileShareURL(for: input.profile),
        hasGermAction: input.hasGermAction,
        verificationAction: input.verificationAction,
        isLabeler: input.viewModel.isLabeler,
        isSubscribedToLabeler: input.viewModel.isSubscribedToLabeler,
        isCopilotAvailable: CopilotAvailability.isAvailable,
        areRepostsMuted: input.appState.feedFilterSettings.isRepostMuted(for: did),
        isMuting: input.isMuting,
        muteRemainingDescription: input.muteRemainingDescription,
        isBlocking: input.isBlocking,
        isDeveloperModeEnabled: input.appState.appSettings.atprotoDeveloperMode
      )
    )
  }
}
