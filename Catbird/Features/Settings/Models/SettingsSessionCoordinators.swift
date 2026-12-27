import Foundation
import Observation
import Petrel

// MARK: - Pending Settings Departure Adapter

/// Lightweight adapter around `AppState` / `AppSettings` for resolving pending changes
/// during Settings departure. Exposed so `SettingsDepartureCoordinator` can be tested
/// deterministically without a full live `AppState`.
struct SettingsDeparturePendingStore: Sendable {
  let currentUserDID: @MainActor () -> String
  let pendingAccountDID: @MainActor () -> String?
  let hasPendingChanges: @MainActor () -> Bool
  let resolvePendingChanges: @MainActor (String, AppSettings.PendingDecision) async -> AppSettings.PendingResolution

  @MainActor
  static func live(appState: AppState) -> SettingsDeparturePendingStore {
    SettingsDeparturePendingStore(
      currentUserDID: { appState.userDID },
      pendingAccountDID: { appState.appSettings.pendingChangesSummary?.accountDID },
      hasPendingChanges: { appState.appSettings.hasPendingChanges },
      resolvePendingChanges: { did, decision in
        await appState.appSettings.resolvePendingChanges(for: did, decision: decision)
      }
    )
  }
}

// MARK: - Departure Coordinator

/// Coordinates unsaved-settings departure checks across iOS and macOS Settings views,
/// guarding against stale account revisions and clearing pending state on cancellation
/// or account switches.
@MainActor
@Observable
final class SettingsDepartureCoordinator<Action> {
  var showingDeparture = false
  private(set) var pendingAction: Action?
  private(set) var pendingAccountRevision: UInt64?
  private(set) var pendingAccountDID: String?
  private(set) var resolvingDeparture = false
  var departureError: String?

  private let currentAccountRevision: @MainActor () -> UInt64
  private let isAccountCurrent: @MainActor (String, UInt64) -> Bool

  init(
    currentAccountRevision: @escaping @MainActor () -> UInt64 = {
      AppStateManager.shared.settingsAccountContextRevision
    },
    isAccountCurrent: @escaping @MainActor (String, UInt64) -> Bool = { did, revision in
      SettingsAccountBoundary.isCurrent(did, revision: revision)
    }
  ) {
    self.currentAccountRevision = currentAccountRevision
    self.isAccountCurrent = isAccountCurrent
  }

  func requestDeparture(
    _ action: Action,
    draftGuard: SettingsDraftGuard,
    appState: AppState,
    appStateManager: AppStateManager = .shared,
    onComplete: @MainActor (Action) -> Void
  ) {
    requestDeparture(
      action,
      draftGuard: draftGuard,
      pendingStore: .live(appState: appState),
      revision: appStateManager.settingsAccountContextRevision,
      onComplete: onComplete
    )
  }

  func requestDeparture(
    _ action: Action,
    draftGuard: SettingsDraftGuard,
    pendingStore: SettingsDeparturePendingStore,
    revision: UInt64? = nil,
    onComplete: @MainActor (Action) -> Void
  ) {
    let capturedRevision = revision ?? currentAccountRevision()
    if draftGuard.hasChanges, let did = draftGuard.accountDID {
      pendingAccountRevision = capturedRevision
      pendingAccountDID = did
      pendingAction = action
      showingDeparture = true
    } else if let did = pendingStore.pendingAccountDID() {
      pendingAccountRevision = capturedRevision
      pendingAccountDID = did
      pendingAction = action
      showingDeparture = true
    } else {
      pendingAccountRevision = nil
      onComplete(action)
    }
  }

  func cancelDeparture() {
    pendingAction = nil
    pendingAccountDID = nil
    pendingAccountRevision = nil
    showingDeparture = false
  }

  func resolveDeparture(
    save: Bool,
    draftGuard: SettingsDraftGuard,
    appState: AppState,
    onComplete: @escaping @MainActor (Action) -> Void
  ) {
    resolveDeparture(
      save: save,
      draftGuard: draftGuard,
      pendingStore: .live(appState: appState),
      onComplete: onComplete
    )
  }

  func resolveDeparture(
    save: Bool,
    draftGuard: SettingsDraftGuard,
    pendingStore: SettingsDeparturePendingStore,
    onComplete: @escaping @MainActor (Action) -> Void
  ) {
    guard let context = beginResolution() else { return }
    Task { @MainActor in
      await finishResolution(
        context,
        save: save,
        draftGuard: draftGuard,
        pendingStore: pendingStore,
        onComplete: onComplete
      )
    }
  }

  func resolveDeparture(
    save: Bool,
    draftGuard: SettingsDraftGuard,
    pendingStore: SettingsDeparturePendingStore,
    onComplete: @MainActor (Action) -> Void
  ) async {
    guard let context = beginResolution() else { return }
    await finishResolution(
      context,
      save: save,
      draftGuard: draftGuard,
      pendingStore: pendingStore,
      onComplete: onComplete
    )
  }

  // MARK: - Private Resolution Helpers

  private struct ResolutionContext {
    let did: String
    let revision: UInt64
    let action: Action
  }

  private func beginResolution() -> ResolutionContext? {
    guard let did = pendingAccountDID,
      let revision = pendingAccountRevision,
      let action = pendingAction,
      isAccountCurrent(did, revision)
    else {
      cancelDeparture()
      return nil
    }
    pendingAction = nil
    showingDeparture = false
    resolvingDeparture = true
    return ResolutionContext(did: did, revision: revision, action: action)
  }

  private func finishResolution(
    _ context: ResolutionContext,
    save: Bool,
    draftGuard: SettingsDraftGuard,
    pendingStore: SettingsDeparturePendingStore,
    onComplete: @MainActor (Action) -> Void
  ) async {
    if draftGuard.hasChanges {
      guard draftGuard.accountDID == context.did,
        let resolve = draftGuard.resolve,
        await resolve(save)
      else {
        resolvingDeparture = false
        pendingAccountDID = nil
        pendingAccountRevision = nil
        departureError = String(
          localized: "The staged changes could not be saved. Stay in Settings and review them.",
          comment: "Error alert message when staged settings changes fail to save before leaving."
        )
        return
      }
    }

    guard pendingStore.currentUserDID() == context.did,
      isAccountCurrent(context.did, context.revision)
    else {
      resolvingDeparture = false
      pendingAccountDID = nil
      pendingAccountRevision = nil
      departureError = String(
        localized: "The originating account has changed. Review the current account before leaving.",
        comment: "Error alert message when the active account changed while resolving settings."
      )
      return
    }

    guard pendingStore.hasPendingChanges() else {
      resolvingDeparture = false
      pendingAccountDID = nil
      pendingAccountRevision = nil
      onComplete(context.action)
      return
    }

    let result = await pendingStore.resolvePendingChanges(
      context.did,
      save ? .save : .discard
    )
    resolvingDeparture = false
    pendingAccountDID = nil
    pendingAccountRevision = nil
    applyPendingResolution(result, action: context.action, onComplete: onComplete)
  }

  private func applyPendingResolution(
    _ result: AppSettings.PendingResolution,
    action: Action,
    onComplete: @MainActor (Action) -> Void
  ) {
    switch result {
    case .resolved:
      onComplete(action)
    case .saveFailed:
      departureError = String(
        localized: "Your changes are still pending. Try saving again or discard them to continue.",
        comment: "Error alert message when pending settings changes fail to save."
      )
    case .accountChanged, .unavailable:
      departureError = String(
        localized: "The originating account is no longer available. Stay in Settings and review the current account.",
        comment: "Error alert message when the originating account becomes unavailable."
      )
    }
  }
}

// MARK: - Profile Loader

/// Loads and caches the active account's profile for Settings headers while guarding
/// against account switches and task cancellation.
@MainActor
@Observable
final class SettingsProfileLoader {
  struct AccountContext: Sendable {
    let did: String
    let revision: UInt64
    let currentUserDID: @MainActor () -> String
  }

  private(set) var profile: AppBskyActorDefs.ProfileViewDetailed?
  private(set) var profileError: String?
  private(set) var isLoadingProfile = false

  private let isAccountCurrent: @MainActor (String, UInt64) -> Bool

  init(
    isAccountCurrent: @escaping @MainActor (String, UInt64) -> Bool = { did, revision in
      SettingsAccountBoundary.isCurrent(did, revision: revision)
    }
  ) {
    self.isAccountCurrent = isAccountCurrent
  }

  func reset() {
    profile = nil
    profileError = nil
    isLoadingProfile = false
  }

  func loadProfile(
    for did: String,
    appState: AppState,
    appStateManager: AppStateManager = .shared
  ) async {
    let revision = appStateManager.settingsAccountContextRevision
    guard isAccountCurrent(did, revision),
      let client = appState.atProtoClient
    else {
      return
    }
    let context = AccountContext(
      did: did,
      revision: revision,
      currentUserDID: { appState.userDID }
    )
    await loadProfile(
      context: context,
      fetch: {
        try await appState.performSettingsAccountOperation {
          try Task.checkCancellation()
          let parameters = try AppBskyActorGetProfile.Parameters(actor: ATIdentifier(string: did))
          let (_, fetched) = try await client.app.bsky.actor.getProfile(input: parameters)
          return fetched
        }
      },
      cacheProfile: { fetched in
        appStateManager.authentication.cacheProfileData(
          for: did,
          handle: fetched.handle.description,
          displayName: fetched.displayName,
          avatarURL: fetched.finalAvatarURL()
        )
      }
    )
  }

  func loadProfile(
    context: AccountContext,
    fetch: @MainActor () async throws -> AppBskyActorDefs.ProfileViewDetailed?,
    cacheProfile: @MainActor (AppBskyActorDefs.ProfileViewDetailed) -> Void = { _ in }
  ) async {
    guard isAccountCurrent(context.did, context.revision) else { return }
    isLoadingProfile = true
    defer {
      if isAccountCurrent(context.did, context.revision) {
        isLoadingProfile = false
      }
    }
    do {
      try Task.checkCancellation()
      let fetched = try await fetch()
      try Task.checkCancellation()
      guard context.currentUserDID() == context.did,
        isAccountCurrent(context.did, context.revision)
      else {
        return
      }
      profile = fetched
      profileError = nil
      if let fetched {
        cacheProfile(fetched)
      }
    } catch is CancellationError {
      return
    } catch {
      guard context.currentUserDID() == context.did,
        isAccountCurrent(context.did, context.revision)
      else {
        return
      }
      profileError = String(
        localized: "Couldn’t refresh account details.",
        comment: "Error caption when loading account profile in Settings fails."
      )
    }
  }
}
