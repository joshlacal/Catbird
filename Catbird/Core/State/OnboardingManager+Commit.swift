import Foundation
import Petrel

// MARK: - Two-Pillar Zero-Tax Skip & Atomic Detached Commit

extension OnboardingManager {
  public static let maxFollowWriteBatchSize = 25

  func markWelcomeComplete(for did: String?, skippedAtStep: String?) {
    let targetDID = did ?? accountDID
    hasCompletedWelcome = true
    showWelcomeSheet = false
    isManualWelcomeReplay = false
    requestedWelcomeStartStep = nil

    if let targetDID, !targetDID.isEmpty {
      setCompletedWelcome(true, for: targetDID)
      saveStep(0, for: targetDID)
      clearExplorerSnapshot(for: targetDID)
      defaults.removeObject(forKey: scopedKey(UserDefaultsKeys.pendingWelcomeReplay, for: targetDID))
      if let skippedAtStep {
        defaults.set(skippedAtStep, forKey: scopedKey(UserDefaultsKeys.skippedAtStep, for: targetDID))
      } else {
        defaults.removeObject(forKey: scopedKey(UserDefaultsKeys.skippedAtStep, for: targetDID))
      }
    } else {
      saveOnboardingState()
    }
  }

  func isEditorialCalmLandingActive(for did: String? = nil) -> Bool {
    defaults.bool(forKey: scopedKey(UserDefaultsKeys.editorialCalmLanding, for: did))
  }

  @MainActor
  func dismissResumableLensPill(for did: String? = nil) {
    let targetDID = did ?? accountDID
    showResumableLensPill = false
    defaults.set(false, forKey: scopedKey(UserDefaultsKeys.editorialCalmLanding, for: targetDID))
  }

  /// 5-second Zero-Tax Skip guarantee. Cold-start skippers (`followsCount == 0`, no starter pack)
  /// route immediately to the moderated `EditorialCalmFeedGenerator` with a non-modal resumable pill.
  @MainActor
  func skipToTimelineImmediately(
    for did: String,
    cohort: OnboardingCohortBranch,
    skippedAtStep: String
  ) {
    markWelcomeComplete(for: did, skippedAtStep: skippedAtStep)

    if case .coldStart(let cameFromStarterPack) = cohort, !cameFromStarterPack {
      defaults.set(true, forKey: scopedKey(UserDefaultsKeys.editorialCalmLanding, for: did))
      showResumableLensPill = true
      NotificationCenter.default.post(name: .onboardingRouteToEditorialCalmFeed, object: did)
    }

    OnboardingTelemetry.emitCalibrationCommitted(batchCount: 0, skipped: true)
  }

  /// Load account-scoped pending retry state for failed background onboarding writes.
  func pendingCommitRetryState(for did: String? = nil) -> PendingCommitRetryState? {
    guard let targetDID = did ?? accountDID, !targetDID.isEmpty else { return nil }
    let key = scopedKey(UserDefaultsKeys.pendingCommitRetry, for: targetDID)
    guard let data = defaults.data(forKey: key),
      let decoded = try? JSONDecoder().decode(PendingCommitRetryState.self, from: data),
      !decoded.isEmpty
    else {
      return nil
    }
    return decoded
  }

  /// Saves or clears pending retry state for `did` and syncs the observable property when scoped.
  @MainActor
  func recordPendingCommitRetry(
    failedFollowDIDs: [String],
    failedPinnedFeedURIs: [String],
    for did: String
  ) {
    guard !did.isEmpty else { return }
    let state = PendingCommitRetryState(
      failedFollowDIDs: failedFollowDIDs,
      failedPinnedFeedURIs: failedPinnedFeedURIs
    )
    let key = scopedKey(UserDefaultsKeys.pendingCommitRetry, for: did)
    if state.isEmpty {
      defaults.removeObject(forKey: key)
      if accountDID == did || accountDID == nil {
        pendingCommitRetry = nil
      }
    } else {
      if let encoded = try? JSONEncoder().encode(state) {
        defaults.set(encoded, forKey: key)
      }
      if accountDID == did || accountDID == nil {
        pendingCommitRetry = state
      }
    }
  }

  /// Clears any pending retry state for `did` (or the current account).
  @MainActor
  func clearPendingCommitRetry(for did: String? = nil) {
    guard let targetDID = did ?? accountDID, !targetDID.isEmpty else { return }
    defaults.removeObject(forKey: scopedKey(UserDefaultsKeys.pendingCommitRetry, for: targetDID))
    if accountDID == targetDID || accountDID == nil {
      pendingCommitRetry = nil
    }
  }

  /// Atomically persists local Lens settings (<15ms) and dispatches `com.atproto.repo.applyWrites`
  /// in detached batches of `<= 25` so sheet dismissal or backgrounding never drops follows (`P302`/`P308`).
  @discardableResult
  @MainActor
  func commitLensCalibration(
    payload: LensCalibrationCommitPayload,
    preferencesManager: PreferencesManager? = nil,
    feedFilterSettings: FeedFilterSettings? = nil,
    atProtoClient: ATProtoClient? = nil,
    graphManager: GraphManager? = nil,
    feedLibraryActions: FeedLibraryActions? = nil,
    sharedDefaultsOverride: UserDefaults? = nil,
    smartFilterDefaultsOverride: UserDefaults? = nil,
    customBatchExecutor: (@Sendable ([String], String) async throws -> Void)? = nil,
    customFeedPinExecutor: (@Sendable (String) async throws -> Void)? = nil
  ) -> Task<Void, Never> {
    let userDID = payload.userDID
    cancelDetachedCommitTask(for: userDID)
    clearPendingCommitRetry(for: userDID)

    persistLocalLensCalibration(
      payload: payload,
      preferencesManager: preferencesManager,
      feedFilterSettings: feedFilterSettings,
      sharedDefaultsOverride: sharedDefaultsOverride,
      smartFilterDefaultsOverride: smartFilterDefaultsOverride
    )

    defaults.set(false, forKey: scopedKey(UserDefaultsKeys.editorialCalmLanding, for: userDID))
    showResumableLensPill = false
    markWelcomeComplete(for: userDID, skippedAtStep: nil)

    let cleanedDIDs = payload.didsToFollow.filter { !$0.isEmpty }
    let chunks = Self.chunkFollowDIDs(cleanedDIDs)
    OnboardingTelemetry.emitCalibrationCommitted(batchCount: chunks.count, skipped: false)

    if chunks.isEmpty && payload.pinnedFeedURIs.isEmpty {
      OnboardingHaptics.success()
    }

    let request = OnboardingBackgroundCommitRequest(
      userDID: userDID,
      followChunks: chunks,
      pinnedFeedURIs: payload.pinnedFeedURIs,
      atProtoClient: atProtoClient,
      feedLibraryActions: feedLibraryActions,
      customBatchExecutor: customBatchExecutor,
      customFeedPinExecutor: customFeedPinExecutor,
      isRetry: false
    )
    return startBackgroundCommitTask(request: request, graphManager: graphManager)
  }

  /// Retries any follow chunks and pinned feeds that previously failed during background onboarding commit.
  @discardableResult
  @MainActor
  func retryPendingCommit(
    for did: String? = nil,
    atProtoClient: ATProtoClient? = nil,
    graphManager: GraphManager? = nil,
    feedLibraryActions: FeedLibraryActions? = nil,
    customBatchExecutor: (@Sendable ([String], String) async throws -> Void)? = nil,
    customFeedPinExecutor: (@Sendable (String) async throws -> Void)? = nil
  ) -> Task<Void, Never>? {
    guard let targetDID = did ?? accountDID, !targetDID.isEmpty,
      let pending = pendingCommitRetryState(for: targetDID), !pending.isEmpty
    else {
      return nil
    }
    cancelDetachedCommitTask(for: targetDID)
    isRetryingPendingCommit = true

    let chunks = Self.chunkFollowDIDs(pending.failedFollowDIDs.filter { !$0.isEmpty })
    let request = OnboardingBackgroundCommitRequest(
      userDID: targetDID,
      followChunks: chunks,
      pinnedFeedURIs: pending.failedPinnedFeedURIs,
      atProtoClient: atProtoClient,
      feedLibraryActions: feedLibraryActions,
      customBatchExecutor: customBatchExecutor,
      customFeedPinExecutor: customFeedPinExecutor,
      isRetry: true
    )
    return startBackgroundCommitTask(request: request, graphManager: graphManager)
  }

  @MainActor
  private func persistLocalLensCalibration(
    payload: LensCalibrationCommitPayload,
    preferencesManager: PreferencesManager?,
    feedFilterSettings: FeedFilterSettings?,
    sharedDefaultsOverride: UserDefaults?,
    smartFilterDefaultsOverride: UserDefaults?
  ) {
    let sharedStore = sharedDefaultsOverride ?? (UserDefaults(suiteName: "group.blue.catbird.shared") ?? .standard)
    let smartFilterDefaults = smartFilterDefaultsOverride ?? defaults

    if let preferencesManager {
      preferencesManager.setOriginalsOnlyDIDs(payload.originalsOnlyDIDs, for: payload.userDID)
    } else if !payload.userDID.isEmpty {
      let key = AppSettingsModel.scopedKey("MutedRepostAuthorDIDs", accountDID: payload.userDID)
      let existing = Set(sharedStore.stringArray(forKey: key) ?? [])
      let merged = existing.union(payload.originalsOnlyDIDs.filter { !$0.isEmpty })
      sharedStore.set(Array(merged).sorted(), forKey: key)
    }

    if let feedFilterSettings, feedFilterSettings.accountDID == payload.userDID {
      feedFilterSettings.mergeMutedRepostAuthors(payload.originalsOnlyDIDs)
    }

    SmartFilterRuleStore.applyOnboardingQuietClustersSync(
      defaults: smartFilterDefaults,
      accountDID: payload.userDID,
      quietedClusterIDs: payload.quietedClusterIDs,
      quietedClusterTitles: payload.quietedClusterTitles,
      maxRageBaitPermille: payload.temperature.rawValue
    )

    Task {
      try? await SmartFilterRuleStore.shared.applyOnboardingQuietClusters(
        accountDID: payload.userDID,
        quietedClusterIDs: payload.quietedClusterIDs,
        quietedClusterTitles: payload.quietedClusterTitles,
        maxRageBaitPermille: payload.temperature.rawValue
      )
    }
  }

  private nonisolated static func chunkFollowDIDs(_ dids: [String]) -> [[String]] {
    stride(from: 0, to: dids.count, by: maxFollowWriteBatchSize).map {
      Array(dids[$0..<min($0 + maxFollowWriteBatchSize, dids.count)])
    }
  }

  @MainActor
  private func startBackgroundCommitTask(
    request: OnboardingBackgroundCommitRequest,
    graphManager: GraphManager?
  ) -> Task<Void, Never> {
    let commitID = UUID()
    let userDID = request.userDID
    activeCommitIDs[userDID] = commitID

    let task = Task(priority: .userInitiated) { @MainActor [weak self, weak graphManager] in
      let outcome = await Self.executeBackgroundWrites(request)
      guard !Task.isCancelled else {
        if let self, self.activeCommitIDs[userDID] == commitID, request.isRetry {
          self.isRetryingPendingCommit = false
        }
        return
      }

      if outcome.anyFollowChunkSucceeded, let graphManager {
        _ = try? await graphManager.refreshFollowingCache()
      }

      guard !Task.isCancelled, let self, self.activeCommitIDs[userDID] == commitID else {
        return
      }

      if request.isRetry {
        self.isRetryingPendingCommit = false
      }
      self.recordPendingCommitRetry(
        failedFollowDIDs: outcome.failedFollowDIDs,
        failedPinnedFeedURIs: outcome.failedPinnedFeedURIs,
        for: userDID
      )
      self.detachedCommitTasks.removeValue(forKey: userDID)
      self.activeCommitIDs.removeValue(forKey: userDID)
    }

    detachedCommitTasks[userDID] = task
    return task
  }
}
