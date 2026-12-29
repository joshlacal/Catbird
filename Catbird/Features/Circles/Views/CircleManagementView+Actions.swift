import OSLog
import Petrel
import PetrelCatbird
import SwiftUI

extension CircleManagementView {
  @MainActor
  func resolveOwnerHandle() async {
    if let resolved = await CircleOwnerSubtitleHelper.resolveOwnerHandle(for: circle, appState: appState) {
      ownerHandle = resolved
    }
  }

  func ensurePermission(for model: CircleManagementViewModel, encrypted: Bool) async throws {
    try await CircleEnablement.ensurePermission(
      encrypted: encrypted, accountDID: model.userDID, appState: appState,
      manager: appStateManager, using: webAuthenticationSession
    )
  }

  /// The member check itself needs mailbox access, before the Space is changed.
  func authorizeEncryption(for model: CircleManagementViewModel) async -> Bool {
    guard activeViewModel === model, !isAuthorizingActivation else { return false }
    isAuthorizingActivation = true
    defer { isAuthorizingActivation = false }
    do {
      try await ensurePermission(for: model, encrypted: true)
      return activeViewModel === model
    } catch is CancellationError, GatewayPermissionError.cancelled, GatewayPermissionError.stateChanged {
      return false
    } catch {
      if let message = UserFacingError.message(for: error, action: String(localized: "authorize Circles")) {
        model.state = .failed(message: message)
      }
      return false
    }
  }

  // MARK: - Add Members

  /// Encrypted: says first what the people picked will see. Plaintext: adds
  /// them straight away.
  func confirmPendingMembers() {
    guard let model = viewModel, !membersToAdd.isEmpty else { return }
    for profile in membersToAdd {
      model.knownHandles[profile.did.didString()] = "\(profile.handle)"
    }
    let dids = membersToAdd.map(\.did)
    membersToAdd = []
    guard model.circle.isEncrypted else {
      addMembers(dids, includeMissedPosts: false)
      return
    }
    Task {
      await hydrateProfiles(of: dids)
      guard activeViewModel === model else { return }
      pendingAdd = CirclePendingAdd(dids: dids)
    }
  }

  /// Adds everyone in `dids`. Failures surface through `viewModel.state` in
  /// `CircleManagementOperationStateSection`. On an encrypted Circle, people
  /// without keys to wrap to are listed and skipped.
  func addMembers(_ dids: [DID], includeMissedPosts: Bool) {
    guard let model = viewModel, !dids.isEmpty else { return }
    ineligibleAddMessages = []
    Task {
      guard activeViewModel === model else { return }
      if model.circle.isEncrypted, !(await authorizeEncryption(for: model)) { return }
      var skipped: [String] = []
      for did in dids {
        guard activeViewModel === model, appStateManager.lifecycle.userDID == model.userDID else { return }
        do {
          try await model.addMember(did: did, includeMissedPosts: includeMissedPosts)
        } catch CircleError.ineligibleMember(let reason) {
          skipped.append(reason)
          continue
        } catch {
          // State already carries the failure; remaining adds would repeat it.
          break
        }
      }
      ineligibleAddMessages = skipped
      await reloadMemberList(for: model)
    }
  }

  // MARK: - Member list

  /// One owner decision about the member list, after the mailbox permission.
  func changeMembers(
    for model: CircleManagementViewModel, _ change: @escaping (CircleManagementViewModel) async -> Void
  ) {
    Task {
      guard await authorizeEncryption(for: model) else { return }
      await change(model)
      await noteAttention(for: model)
    }
  }

  func reloadMemberList(for model: CircleManagementViewModel) async {
    await model.loadMembers()
    await noteAttention(for: model)
  }

  /// Keeps the Circle's row badge in step with what this screen shows.
  func noteAttention(for model: CircleManagementViewModel) async {
    guard activeViewModel === model else { return }
    if let roster = model.verifiedRoster ?? model.rosterToConfirm {
      appState.noteCircleAttention(CircleAttention(circle: model.circle, roster: roster))
    }
    await hydrateMemberProfiles()
  }

  // MARK: - Activation & Upgrade

  func retryActivation(for model: CircleManagementViewModel) {
    guard !isAuthorizingActivation else { return }
    isAuthorizingActivation = true
    Task {
      defer { isAuthorizingActivation = false }
      var startedRetry = false
      do {
        try await authorizeAppViewSession(for: model, encrypted: model.circle.isEncrypted)
        startedRetry = true
        try await model.retryActivation()
      } catch is CancellationError, GatewayPermissionError.cancelled, GatewayPermissionError.stateChanged {
        // Keep the existing Space available for another authorization attempt.
      } catch {
        if !startedRetry {
          reportActivationRetryError(error, for: model)
        }
      }
    }
  }

  /// Runs (or resumes) the D17 upgrade after the encrypted-Space scope and
  /// AppView consent are in place. Failures surface through `viewModel.state`.
  func runUpgrade(for model: CircleManagementViewModel) {
    guard !isAuthorizingActivation else { return }
    isAuthorizingActivation = true
    Task {
      defer { isAuthorizingActivation = false }
      var started = false
      do {
        try await authorizeAppViewSession(for: model, encrypted: true)
        started = true
        try await model.upgradeToEncrypted()
        await hydrateMemberProfiles()
      } catch is CancellationError, GatewayPermissionError.cancelled {
        // The owner dismissed a consent sheet; nothing was created.
      } catch {
        if !started {
          reportUpgradeAuthorizationError(error, for: model)
        }
      }
    }
  }

  private func authorizeAppViewSession(for model: CircleManagementViewModel, encrypted: Bool) async throws {
    let currentDID = appState.userDID
    guard currentDID == model.userDID,
          appStateManager.lifecycle.userDID == currentDID,
          let did = try? DID(didString: currentDID)
    else {
      throw GatewayPermissionError.stateChanged
    }
    try await ensurePermission(for: model, encrypted: encrypted)
    try await CircleAppViewAuthCoordinator.shared.ensureAuthorization(
      did: did, using: webAuthenticationSession
    )
    guard appStateManager.lifecycle.userDID == currentDID else {
      throw GatewayPermissionError.stateChanged
    }
  }

  private func reportActivationRetryError(_ error: Error, for model: CircleManagementViewModel) {
    Logger(subsystem: "blue.catbird", category: "CircleManagement")
      .error("Failed to authorize Circle activation retry: \(error.localizedDescription, privacy: .public)")
    let action = String(
      localized: "activate this Circle",
      comment: "Action phrase when retrying Circle activation fails"
    )
    if let message = (error as? CircleError)?.userFacingMessage(action: action)
      ?? UserFacingError.message(for: error, action: action)
    {
      model.state = .activationFailed(message: message)
    }
  }

  private func reportUpgradeAuthorizationError(_ error: Error, for model: CircleManagementViewModel) {
    Logger(subsystem: "blue.catbird", category: "CircleManagement")
      .error("Failed to authorize Circle encryption upgrade: \(error.localizedDescription, privacy: .public)")
    let action = String(
      localized: "upgrade this Circle",
      comment: "Action phrase when authorizing Circle encryption upgrade fails"
    )
    if let message = (error as? CircleError)?.userFacingMessage(action: action)
      ?? UserFacingError.message(for: error, action: action)
    {
      model.state = .failed(message: message)
    }
  }

  // MARK: - Profile Hydration

  func startEncryptedGroupFromMembers(_ memberDIDs: [DID]) {
    let prefill = CircleMemberProfileHydrator.makePrefill(
      circleName: circle.name,
      memberDIDs: memberDIDs.map { $0.didString() },
      excluding: appState.userDID,
      profiles: memberProfiles
    )
    if prefill.truncatedCount > 0 {
      pendingOverflowPrefill = prefill
    } else {
      encryptedGroupPrefill = prefill
    }
  }

  /// Resolves the roster's DIDs to profiles via batched `getProfiles` calls
  /// (25 per request, the endpoint's cap). Unresolvable DIDs keep their raw
  /// DID row; a failed batch never clears profiles already loaded.
  func hydrateMemberProfiles() async {
    guard let model = viewModel else { return }
    await hydrateProfiles(of: model.displayedDIDs)
  }

  func hydrateProfiles(of dids: [DID]) async {
    guard let model = viewModel else { return }
    let missing = dids.map { $0.didString() }.filter { memberProfiles[$0] == nil }
    let fetched = await CircleMemberProfileHydrator.fetchProfiles(
      for: missing,
      client: appState.atProtoClient
    )
    for (didString, profile) in fetched {
      memberProfiles[didString] = profile
      model.knownHandles[didString] = "\(profile.handle)"
    }
  }
}
