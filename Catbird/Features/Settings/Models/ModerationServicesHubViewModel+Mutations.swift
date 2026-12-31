import CatbirdShared
import Foundation
import Petrel

// MARK: - Subscription Mutations

extension ModerationServicesHubViewModel {
  func toggleCatbirdAntiSpam(_ enabled: Bool, in appState: AppState) {
    guard canToggleCatbirdAntiSpam(in: appState) else { return }
    if enabled,
      !ModerationServicesHub.canEnableCatbirdAntiSpam(
        subscribedDIDs: subscribedDIDs, currentlyEnabled: catbirdAntiSpamEnabled(in: appState)
      )
    {
      actionError = PreferencesManagerError.labelerLimitExceeded.errorDescription
      return
    }
    let account = appState.userDID
    let epoch = accountEpoch
    let token = UUID()
    activeCatbirdToggleToken = token
    isUpdatingCatbirdAntiSpam = true
    actionError = nil
    Task { @MainActor in
      defer {
        if accountEpoch == epoch, activeCatbirdToggleToken == token, appState.userDID == account {
          activeCatbirdToggleToken = nil
          isUpdatingCatbirdAntiSpam = false
        }
      }
      await performCatbirdAntiSpamToggle(
        enabled, account: account, epoch: epoch, token: token, in: appState
      )
    }
  }

  private func performCatbirdAntiSpamToggle(
    _ enabled: Bool,
    account: String,
    epoch: UUID,
    token: UUID,
    in appState: AppState
  ) async {
    let notifManager = appState.notificationManager
    let prefsManager = appState.preferencesManager
    do {
      _ = try await notifManager.updatePreferences(
        { $0.filterSuspectedSpam = enabled }, expectedAccountDID: account
      )
      guard accountEpoch == epoch, activeCatbirdToggleToken == token, appState.userDID == account else { return }
      await prefsManager.setIncludeCatbirdSpamLabeler(enabled)
      guard accountEpoch == epoch, activeCatbirdToggleToken == token,
        prefsManager.accountDID == account, appState.userDID == account
      else { return }
      let catbirdDID = AutomatedFunnelLabelPolicy.primaryLabelerDID
      if !enabled, subscribedDIDs.contains(catbirdDID) {
        try await prefsManager.removeLabelers([catbirdDID], expectedAccountDID: account)
        guard accountEpoch == epoch, activeCatbirdToggleToken == token,
          prefsManager.accountDID == account, appState.userDID == account
        else { return }
        mutationVersion &+= 1
        confirmedAdditions.removeValue(forKey: catbirdDID)
        confirmedRemovals[catbirdDID] = mutationVersion
        subscribedDIDs.removeAll { $0 == catbirdDID }
        labelers.removeAll { $0.creator.did.didString() == catbirdDID }
        unavailable.removeAll { $0.didString() == catbirdDID }
      }
    } catch is CancellationError {
      return
    } catch {
      guard accountEpoch == epoch, activeCatbirdToggleToken == token, appState.userDID == account else { return }
      actionError = UserFacingError.message(for: error, action: "update Catbird Anti-Spam")
    }
  }

  func subscribe(to labeler: AppBskyLabelerDefs.LabelerViewDetailed, in appState: AppState) {
    let didString = labeler.creator.did.didString()
    guard hasConfirmedPreferences, !isSaving, !subscribingDIDs.contains(didString) else { return }
    if Self.isCatbirdAntiSpam(labeler) {
      toggleCatbirdAntiSpam(true, in: appState)
      return
    }
    let canSubscribe = ModerationServicesHub.canSubscribe(
      to: didString,
      subscribedDIDs: subscribedDIDs,
      catbirdAntiSpamEnabled: catbirdAntiSpamEnabled(in: appState)
    )
    guard canSubscribe else {
      actionError = PreferencesManagerError.labelerLimitExceeded.errorDescription
      return
    }
    let account = appState.userDID
    let manager = appState.preferencesManager
    let epoch = accountEpoch
    let token = UUID()
    subscribingTokens[didString] = token
    subscribingDIDs.insert(didString)
    actionError = nil
    Task { @MainActor in
      defer {
        if accountEpoch == epoch, subscribingTokens[didString] == token, appState.userDID == account {
          subscribingTokens.removeValue(forKey: didString)
          subscribingDIDs.remove(didString)
        }
      }
      do {
        try await manager.addLabeler(labeler.creator.did, expectedAccountDID: account)
        guard accountEpoch == epoch, manager.accountDID == account, appState.userDID == account else { return }
        mutationVersion &+= 1
        confirmedRemovals.removeValue(forKey: didString)
        confirmedAdditions[didString] = ConfirmedAddition(version: mutationVersion, labeler: labeler)
        if !subscribedDIDs.contains(didString) { subscribedDIDs.append(didString) }
        if !labelers.contains(where: { $0.creator.did == labeler.creator.did }) { labelers.append(labeler) }
        unavailable.removeAll { $0 == labeler.creator.did }
      } catch {
        guard accountEpoch == epoch, manager.accountDID == account, appState.userDID == account else { return }
        actionError = UserFacingError.message(for: error, action: "subscribe to this service")
      }
    }
  }

  func remove(_ labeler: AppBskyLabelerDefs.LabelerViewDetailed, in appState: AppState) {
    let didString = labeler.creator.did.didString()
    removeSubscription(labeler.creator.did, in: appState) {
      self.labelers.removeAll { $0.uri == labeler.uri }
      self.subscribedDIDs.removeAll { $0 == didString }
    }
  }

  func removeUnavailable(_ did: DID, in appState: AppState) {
    let didString = did.didString()
    removeSubscription(did, in: appState) {
      self.unavailable.removeAll { $0 == did }
      self.subscribedDIDs.removeAll { $0 == didString }
    }
  }

  private func removeSubscription(
    _ did: DID,
    in appState: AppState,
    onSuccess: @escaping @MainActor () -> Void
  ) {
    guard hasConfirmedPreferences, !isSaving else { return }
    let didString = did.didString()
    let account = appState.userDID
    let manager = appState.preferencesManager
    let epoch = accountEpoch
    let token = UUID()
    activeRemovalToken = token
    isSaving = true
    actionError = nil
    Task { @MainActor in
      defer {
        if accountEpoch == epoch, activeRemovalToken == token, appState.userDID == account {
          activeRemovalToken = nil
          isSaving = false
        }
      }
      do {
        try await manager.removeLabelers([didString], expectedAccountDID: account)
        guard accountEpoch == epoch, appState.userDID == account, manager.accountDID == account else { return }
        mutationVersion &+= 1
        confirmedAdditions.removeValue(forKey: didString)
        confirmedRemovals[didString] = mutationVersion
        onSuccess()
      } catch {
        guard accountEpoch == epoch, manager.accountDID == account, appState.userDID == account else { return }
        hasConfirmedPreferences = false
        errorMessage = UserFacingError.message(for: error, action: "remove this service")
      }
    }
  }
}
