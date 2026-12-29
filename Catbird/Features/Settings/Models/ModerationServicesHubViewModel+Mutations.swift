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
    let notifManager = appState.notificationManager
    let prefsManager = appState.preferencesManager
    let editRequest = request
    isUpdatingCatbirdAntiSpam = true
    actionError = nil
    Task { @MainActor in
      defer { if request == editRequest, appState.userDID == account { isUpdatingCatbirdAntiSpam = false } }
      do {
        _ = try await notifManager.updatePreferences(
          { $0.filterSuspectedSpam = enabled }, expectedAccountDID: account
        )
        guard request == editRequest, appState.userDID == account else { return }
        await prefsManager.setIncludeCatbirdSpamLabeler(enabled)
      } catch is CancellationError {
        return
      } catch {
        guard request == editRequest, appState.userDID == account else { return }
        actionError = UserFacingError.message(for: error, action: "update Catbird Anti-Spam")
      }
    }
  }

  func subscribe(to labeler: AppBskyLabelerDefs.LabelerViewDetailed, in appState: AppState) {
    let didString = labeler.creator.did.didString()
    guard hasConfirmedPreferences, !isSaving, !subscribingDIDs.contains(didString) else { return }
    if Self.isCatbirdAntiSpam(labeler) {
      toggleCatbirdAntiSpam(true, in: appState)
      return
    }
    guard ModerationServicesHub.canSubscribe(
      to: didString,
      subscribedDIDs: subscribedDIDs,
      catbirdAntiSpamEnabled: catbirdAntiSpamEnabled(in: appState)
    ) else {
      actionError = PreferencesManagerError.labelerLimitExceeded.errorDescription
      return
    }
    let account = appState.userDID
    let manager = appState.preferencesManager
    let editRequest = request
    subscribingDIDs.insert(didString)
    actionError = nil
    Task { @MainActor in
      defer {
        if request == editRequest, manager.accountDID == account, appState.userDID == account {
          subscribingDIDs.remove(didString)
        }
      }
      do {
        try await manager.addLabeler(labeler.creator.did, expectedAccountDID: account)
        guard request == editRequest, manager.accountDID == account, appState.userDID == account else { return }
        if !subscribedDIDs.contains(didString) { subscribedDIDs.append(didString) }
        if !labelers.contains(where: { $0.creator.did == labeler.creator.did }) { labelers.append(labeler) }
      } catch {
        guard request == editRequest, manager.accountDID == account, appState.userDID == account else { return }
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
    let account = appState.userDID
    let manager = appState.preferencesManager
    let editRequest = request
    isSaving = true
    actionError = nil
    Task { @MainActor in
      defer {
        if request == editRequest, manager.accountDID == account, appState.userDID == account { isSaving = false }
      }
      do {
        try await manager.removeLabelers([did.didString()], expectedAccountDID: account)
        guard request == editRequest, appState.userDID == account, manager.accountDID == account else { return }
        onSuccess()
      } catch {
        guard request == editRequest, manager.accountDID == account, appState.userDID == account else { return }
        hasConfirmedPreferences = false
        errorMessage = UserFacingError.message(for: error, action: "remove this service")
      }
    }
  }
}
