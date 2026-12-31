//
//  FeedStateStore.swift
//  Catbird
//
//  iOS 18+ Enhanced Feed State Store with modern @Observable pattern
//

import Foundation
import Petrel
import SwiftData
import SwiftUI
import os

@MainActor @Observable
final class FeedStateStore: StateInvalidationSubscriber {
  static let shared = FeedStateStore()
  
  private var stateManagers: [String: FeedStateManager] = [:]
  private var accessOrder: [String] = []
  private let maxRetainedManagers = 4
  private let logger = Logger(subsystem: "blue.catbird", category: "FeedStateStore")
  private var modelContext: ModelContext?
  private weak var appState: AppState?
  nonisolated(unsafe) private var memoryWarningObserver: NSObjectProtocol?
  private var attachedCounts: [String: Int] = [:]
  let quickSwitcher: FeedQuickSwitcherState

  func attach(_ manager: FeedStateManager) {
    attach(cacheKey: manager.cacheKey)
  }

  func detach(_ manager: FeedStateManager) {
    detach(cacheKey: manager.cacheKey)
  }

  func attach(cacheKey: String) {
    attachedCounts[cacheKey, default: 0] += 1
  }

  func detach(cacheKey: String) {
    let current = attachedCounts[cacheKey, default: 0]
    if current <= 1 {
      attachedCounts.removeValue(forKey: cacheKey)
    } else {
      attachedCounts[cacheKey] = current - 1
    }
  }

  func isAttached(cacheKey: String) -> Bool {
    (attachedCounts[cacheKey] ?? 0) > 0
  }
  
  // Scene roots register independently; data managers remain account/feed scoped.
  private var sceneLifecycle = FeedSceneLifecycle()
  private var lastBackgroundTime: TimeInterval = 0
  private var activeResumeRefreshTask: Task<Void, Never>?
  private var activeResumeRefreshRevision: UInt64?

  init(quickSwitcher: FeedQuickSwitcherState? = nil) {
    self.quickSwitcher = quickSwitcher ?? FeedQuickSwitcherState()
    #if canImport(UIKit) && !os(watchOS)
      memoryWarningObserver = NotificationCenter.default.addObserver(
        forName: UIApplication.didReceiveMemoryWarningNotification,
        object: nil,
        queue: .main
      ) { [weak self] _ in
        self?.handleMemoryWarning()
      }
    #endif
  }

  deinit {
    if let memoryWarningObserver {
      NotificationCenter.default.removeObserver(memoryWarningObserver)
    }
  }
  
  /// Set the AppState reference for state invalidation subscription
  func setAppState(_ appState: AppState) {
    guard self.appState == nil else { return }
    self.appState = appState
    appState.stateInvalidationBus.subscribe(self)
    logger.debug("FeedStateStore subscribed to StateInvalidationBus")
  }
    
  func setModelContext(_ context: ModelContext) {
    self.modelContext = context
    logger.debug("ModelContext set for FeedStateStore")
    // Note: PersistentFeedStateManager is now a @ModelActor and manages its own ModelContext
  }
  
  func stateManager(for feedType: FetchType, appState: AppState) -> FeedStateManager {
    // Set appState reference on first access for state invalidation subscription
    setAppState(appState)

    // Evict any managers from other accounts to release old AppState graphs (P194)
    let currentAccount = appState.userDID ?? "unknown-account"
    let foreignKeys = stateManagers.keys.filter { !$0.hasPrefix("\(currentAccount)-") }
    for key in foreignKeys {
      stateManagers[key]?.cleanup()
      stateManagers.removeValue(forKey: key)
      accessOrder.removeAll { $0 == key }
    }

    let cacheKey = "\(currentAccount)-\(feedType.identifier)"

    if let existing = stateManagers[cacheKey] {
      // Validate cached manager belongs to the correct account and is alive (P1)
      if existing.appState === appState && !existing.isCleanedUp {
        logger.debug("✅ Reusing existing state manager for \(cacheKey) (posts: \(existing.posts.count), isLoading: \(existing.isLoading))")

        if existing.currentFeedType.identifier != feedType.identifier {
          logger.warning("⚠️ Feed type mismatch in existing state manager - updating from \(existing.currentFeedType.identifier) to \(feedType.identifier)")
          Task {
            await existing.updateFetchType(feedType)
          }
        }

        touchAccess(cacheKey)
        makeActive(existing)
        return existing
      } else {
        logger.warning("⚠️ Cached manager for \(cacheKey) has stale AppState reference - removing and creating new")
        existing.cleanup()
        stateManagers.removeValue(forKey: cacheKey)
        accessOrder.removeAll { $0 == cacheKey }
      }
    }

    logger.debug("🔨 Creating new state manager for \(cacheKey)")

    let feedManager = FeedManager(client: appState.atProtoClient, fetchType: feedType)
    let feedModel = FeedModel(feedManager: feedManager, appState: appState)
    let stateManager = FeedStateManager(
      appState: appState, feedModel: feedModel, feedType: feedType,
      initialScenePhase: sceneLifecycle.phase
    )

    // Scoped trends get a key per open. The same screen keeps its manager while
    // reading a thread, but another open must ask for the current first page.
    let managerKey = stateManager.cacheKey
    stateManagers[managerKey] = stateManager
    touchAccess(managerKey)
    // The caller attaches the manager only after this returns; never evict it here.
    enforceRetentionLimit(protecting: managerKey)
    makeActive(stateManager)
    logger.debug("📦 Stored new state manager for \(managerKey) in cache (total: \(self.stateManagers.count))")
    if !feedType.isClusterTrend {
      Task {
        await restorePersistedData(for: stateManager, feedIdentifier: managerKey)
      }
    }

    return stateManager
  }
  
  #if DEBUG
    // periphery:ignore - CommunityTrendReopenTests and MacOSFeedTests call this from CatbirdTests.
    /// Exercise feed activation without clearing the running app’s shared store.
    static func makeIsolatedMacTestStore() -> FeedStateStore {
      FeedStateStore()
    }
  #endif

  /// Feeds the user has moved away from keep their posts for a quick return but
  /// stop auto-refreshing, so only the feed on screen polls the network.
  private func makeActive(_ active: FeedStateManager) {
    for manager in stateManagers.values {
      #if DEBUG && os(macOS)
        if manager === MacOSFeedFixture.fixedTimeline { continue }
      #endif
      manager.setAutomaticRefreshEligible(manager === active)
    }
  }

  private func restorePersistedData(for stateManager: FeedStateManager, feedIdentifier: String) async {
    // Try to load persisted feed data
    if let bundle = await PersistentFeedStateManager.shared.loadFeedBundle(for: feedIdentifier),
       !bundle.posts.isEmpty {
      logger.debug("Restored \(bundle.posts.count) cached posts for \(feedIdentifier)")

      // Update the state manager's posts directly
      await stateManager.restorePersistedPosts(bundle.posts, cursor: bundle.cursor)

    }
  }
  
  /// Register once per scene-root lifetime. Repeated registration is idempotent.
  func registerScene(_ sceneID: UUID, phase: ScenePhase) async {
    guard let transition = sceneLifecycle.register(sceneID, phase: phase) else { return }
    await applySceneTransition(transition)
  }

  /// A feed view may forward phase changes, but it does not own scene teardown.
  func updateScenePhase(_ phase: ScenePhase, for sceneID: UUID) async {
    guard let transition = sceneLifecycle.update(phase, for: sceneID) else { return }
    await applySceneTransition(transition)
  }

  /// Called when the owning scene disconnects or replaces its account context.
  func unregisterScene(_ sceneID: UUID) async {
    guard let transition = sceneLifecycle.unregister(sceneID) else { return }
    await applySceneTransition(transition)
  }

  private func applySceneTransition(_ transition: FeedSceneLifecycle.Transition) async {
    logger.debug("Aggregate feed scene phase: \(String(describing: transition.previousPhase)) -> \(String(describing: transition.phase)), scenes: \(self.sceneLifecycle.phases.count)")
    cancelActiveResumeRefresh()
    if transition.phase == .background { lastBackgroundTime = Date().timeIntervalSince1970 }
    var resumedManagers: Set<ObjectIdentifier> = []
    await FeedSceneLifecycleEffects.apply(
      transition,
      isCurrent: { self.sceneLifecycle.isCurrent(transition) },
      save: { await self.saveAllStatesEnhanced(transition: transition) },
      notify: { phase in
        resumedManagers = await self.notifyManagers(of: phase, transition: transition)
        return !resumedManagers.isEmpty
      },
      resume: { duration in
        await self.handleAppBecameActive(
          backgroundDuration: duration, transition: transition, resumedManagers: resumedManagers
        )
      }
    )
  }

  // iOS 18+: Enhanced state saving with batch operations and pixel-perfect scroll positions
  private func saveAllStatesEnhanced(transition: FeedSceneLifecycle.Transition) async {
    logger.debug("Enhanced state saving for iOS 18+ backgrounding")

    guard sceneLifecycle.isCurrent(transition), !stateManagers.isEmpty else { return }

    for (identifier, stateManager) in stateManagers {
      guard sceneLifecycle.isCurrent(transition) else { return }
      guard !stateManager.currentFeedType.isClusterTrend else { continue }
      let feedModel = stateManager.feedModel
      if feedModel.hasUnsavedChanges {
        let posts = stateManager.posts
        if !posts.isEmpty {
          let records = posts.map { $0.asRecord() }
          let cursor = feedModel.cursor
          await PersistentFeedStateManager.shared.saveFeedRecords(records, for: identifier, cursor: cursor)
          feedModel.markPersisted()
        }
      } else {
        await PersistentFeedStateManager.shared.touchFeedState(for: identifier, cursor: feedModel.cursor)
      }
    }

    logger.debug("Enhanced state saving completed for \(self.stateManagers.count) feeds")
  }

  private func saveAllStates() async {
    logger.debug("Saving all feed states before backgrounding")

    for (identifier, stateManager) in stateManagers {
      guard !stateManager.currentFeedType.isClusterTrend else { continue }
      // Save feed data
      let posts = stateManager.posts
      if !posts.isEmpty {
        let records = posts.map { $0.asRecord() }
        await PersistentFeedStateManager.shared.saveFeedRecords(records, for: identifier, cursor: nil)

        // Save scroll position
        if let firstVisiblePost = posts.first {
          await PersistentFeedStateManager.shared.saveScrollPosition(
            postId: firstVisiblePost.id,
            offsetFromPost: 0,
            feedIdentifier: identifier
          )
        }
      }
    }
  }
  
  // iOS 18+: Determine if a feed should be refreshed
  private func shouldRefreshFeed(_ feedIdentifier: String) async -> Bool {
    return await PersistentFeedStateManager.shared.shouldRefreshFeed(
      feedIdentifier: feedIdentifier,
      lastUserRefresh: nil, // Could track user-initiated refreshes
      appBecameActiveTime: Date(timeIntervalSince1970: lastBackgroundTime)
    )
  }
  
  private func cleanupStaleData() async {
    await PersistentFeedStateManager.shared.cleanupStaleData()
  }
  
  func clearStateManager(for feedIdentifier: String) {
    let keysToRemove = stateManagers.keys.filter { $0.hasSuffix("-\(feedIdentifier)") }
    for key in keysToRemove {
      stateManagers[key]?.cleanup()
      stateManagers.removeValue(forKey: key)
      accessOrder.removeAll { $0 == key }
    }
    logger.debug("Cleared state manager(s) for \(feedIdentifier) (\(keysToRemove.count) instances)")
  }
  
  func clearAllStateManagers() {
    cancelActiveResumeRefresh()
    for (_, stateManager) in stateManagers {
       stateManager.cleanup()
    }
    stateManagers.removeAll()
    accessOrder.removeAll()
    quickSwitcher.clearInMemoryState()
    logger.debug("Cleared all state managers")
  }

  private func touchAccess(_ key: String) {
    accessOrder.removeAll { $0 == key }
    accessOrder.append(key)
  }

  private func enforceRetentionLimit(protecting protectedKey: String) {
    var index = 0
    while accessOrder.count > maxRetainedManagers && index < accessOrder.count {
      let key = accessOrder[index]
      if key == protectedKey || isAttached(cacheKey: key) {
        index += 1
        continue
      }
      accessOrder.remove(at: index)
      if let manager = stateManagers.removeValue(forKey: key) {
        logger.debug("LRU evicting FeedStateManager for \(key)")
        manager.cleanup()
      }
    }
  }

  func handleMemoryWarning() {
    logger.warning("⚠️ Memory warning received: trimming feed state managers")
    let activeKey = accessOrder.last
    var keysToKeep = Set<String>()
    if let activeKey {
      keysToKeep.insert(activeKey)
    }
    for (key, _) in stateManagers where isAttached(cacheKey: key) {
      keysToKeep.insert(key)
    }
    for (key, manager) in stateManagers where !keysToKeep.contains(key) {
      manager.cleanup()
      stateManagers.removeValue(forKey: key)
    }
    accessOrder.removeAll { !keysToKeep.contains($0) }
  }
  
  // Only managers actually suspended by the aggregate can need restoration.
  private func handleAppBecameActive(
    backgroundDuration: TimeInterval, transition: FeedSceneLifecycle.Transition,
    resumedManagers: Set<ObjectIdentifier>
  ) async {
    guard sceneLifecycle.isCurrent(transition), !resumedManagers.isEmpty else { return }
    let refreshTask = Task { @MainActor in
      if backgroundDuration > 1800 {
        await self.performSmartRefreshForAllFeeds(transition: transition, resumedManagers: resumedManagers)
      } else if backgroundDuration > 600 {
        await self.checkForNewContentNonDisruptive(transition: transition, resumedManagers: resumedManagers)
      }
    }
    activeResumeRefreshTask = refreshTask
    activeResumeRefreshRevision = transition.revision
    await withTaskCancellationHandler {
      await refreshTask.value
    } onCancel: {
      refreshTask.cancel()
    }
    if activeResumeRefreshRevision == transition.revision {
      activeResumeRefreshTask = nil
      activeResumeRefreshRevision = nil
    }
    // A short background needs no store-driven loading-state reset. Each
    // manager restores only its own canceled work when it actually resumes.
    guard sceneLifecycle.isCurrent(transition) else { return }
    await cleanupStaleData()
  }

  private func cancelActiveResumeRefresh() {
    activeResumeRefreshTask?.cancel()
    activeResumeRefreshTask = nil
    activeResumeRefreshRevision = nil
  }

  private func notifyManagers(
    of phase: ScenePhase, transition: FeedSceneLifecycle.Transition
  ) async -> Set<ObjectIdentifier> {
    var resumedManagers: Set<ObjectIdentifier> = []
    guard sceneLifecycle.isCurrent(transition) else { return resumedManagers }
    for (identifier, stateManager) in stateManagers {
      guard sceneLifecycle.isCurrent(transition) else { return resumedManagers }
      if await stateManager.handleScenePhaseTransition(phase) {
        resumedManagers.insert(ObjectIdentifier(stateManager))
      }
      logger.debug("Notified state manager \(identifier) of aggregate \(String(describing: phase)) transition")
    }
    return resumedManagers
  }

}

// MARK: - Prioritized Refresh

extension FeedStateStore {
  /// Snapshots eligible managers before suspending and orders them into tiers:
  /// tier 1 (`accessOrder.last`), tier 2 (other attached feeds in reverse recency),
  /// and tier 3 (unattached retained feeds in reverse recency).
  func prioritizedRefreshPlan(
    filtering include: (String, FeedStateManager) -> Bool = { _, _ in true }
  ) -> FeedRefreshScheduler.Plan<FeedStateManager> {
    var snapshot: [String: FeedStateManager] = [:]
    for (identifier, stateManager) in stateManagers where include(identifier, stateManager) {
      snapshot[identifier] = stateManager
    }
    return FeedRefreshScheduler.makePlan(
      candidates: snapshot,
      accessOrder: accessOrder,
      isAttached: { self.isAttached(cacheKey: $0) }
    )
  }

  /// Triggers feed loading after authentication with active-feed priority
  /// and bounded concurrency for remaining feeds.
  func triggerPostAuthenticationFeedLoad() async {
    logger.debug("Triggering post-authentication feed loading for all active feeds")
    let plan = prioritizedRefreshPlan()
    await FeedRefreshScheduler.run(plan: plan) { [weak self] entry in
      guard let self, !entry.candidate.isCleanedUp else { return }
      // Force initial load for all feeds after authentication, even if empty
      self.logger.debug("Post-auth loading feed: \(entry.identifier)")
      await entry.candidate.loadInitialDataWithSystemFlag()
    }
  }

  /// Smart refresh for resumed feeds after a long background interval.
  private func performSmartRefreshForAllFeeds(
    transition: FeedSceneLifecycle.Transition, resumedManagers: Set<ObjectIdentifier>
  ) async {
    logger.debug("Performing smart refresh for all feeds after long background")
    guard sceneLifecycle.isCurrent(transition) else { return }
    let plan = prioritizedRefreshPlan { _, stateManager in
      resumedManagers.contains(ObjectIdentifier(stateManager)) && !stateManager.posts.isEmpty
    }
    await FeedRefreshScheduler.run(
      plan: plan,
      isCurrent: { [weak self] in
        self?.sceneLifecycle.isCurrent(transition) ?? false
      }
    ) { [weak self] entry in
      guard let self,
            self.sceneLifecycle.isCurrent(transition),
            !entry.candidate.isCleanedUp,
            !entry.candidate.posts.isEmpty
      else { return }
      self.logger.debug("Smart refreshing feed: \(entry.identifier)")
      await entry.candidate.smartRefresh()
    }
  }

  /// Checks for new content without disrupting UI after a moderate background interval.
  private func checkForNewContentNonDisruptive(
    transition: FeedSceneLifecycle.Transition, resumedManagers: Set<ObjectIdentifier>
  ) async {
    logger.debug("Checking for new content non-disruptively")
    guard sceneLifecycle.isCurrent(transition) else { return }
    let plan = prioritizedRefreshPlan { _, stateManager in
      resumedManagers.contains(ObjectIdentifier(stateManager)) && !stateManager.posts.isEmpty
    }
    await FeedRefreshScheduler.run(
      plan: plan,
      isCurrent: { [weak self] in
        self?.sceneLifecycle.isCurrent(transition) ?? false
      }
    ) { [weak self] entry in
      guard let self,
            self.sceneLifecycle.isCurrent(transition),
            !entry.candidate.isCleanedUp,
            !entry.candidate.posts.isEmpty
      else { return }
      if await self.shouldRefreshFeed(entry.identifier) {
        self.logger.debug("Background refresh needed for: \(entry.identifier)")
        guard !Task.isCancelled,
              self.sceneLifecycle.isCurrent(transition),
              !entry.candidate.isCleanedUp
        else { return }
        await entry.candidate.backgroundRefresh()
      }
    }
  }
}

// MARK: - StateInvalidationSubscriber

extension FeedStateStore {
  /// Handle state invalidation events
  func handleStateInvalidation(_ event: StateInvalidationEvent) async {
    switch event {
    case .accountSwitched:
      logger.debug("🔄 Account switched - evicting in-memory feed managers to release old account AppState graphs")
      clearAllStateManagers()
    default:
      // Other events are handled by individual FeedStateManagers
      break
    }
  }
  
  /// Check if this store is interested in specific events
  nonisolated func isInterestedIn(_ event: StateInvalidationEvent) -> Bool {
    switch event {
    case .accountSwitched:
      return true
    default:
      return false
    }
  }
}

/// One view's hold on a feed state manager. A view keeps it in `@State`, so it
/// lives exactly as long as the view stays in the hierarchy: covering the feed
/// with a pushed screen or another tab keeps the hold, removing the view drops
/// it. Attach and detach therefore always pair, which `onAppear`/`onDisappear`
/// did not (appear fired from several places, disappear from one).
@MainActor
final class FeedStateLease {
  private var heldKey: String?
  private let store: FeedStateStore

  init(store: FeedStateStore = .shared) {
    self.store = store
  }

  var cacheKey: String? { heldKey }

  func hold(_ manager: FeedStateManager) {
    hold(cacheKey: manager.cacheKey)
  }

  func hold(cacheKey: String) {
    guard heldKey != cacheKey else { return }
    if let heldKey { store.detach(cacheKey: heldKey) }
    store.attach(cacheKey: cacheKey)
    heldKey = cacheKey
  }

  func release() {
    if let heldKey { store.detach(cacheKey: heldKey) }
    heldKey = nil
  }

  deinit {
    // `isolated deinit` needs iOS 18.4; hop to the main actor instead.
    guard let key = heldKey else { return }
    let store = self.store
    Task { @MainActor in store.detach(cacheKey: key) }
  }
}
