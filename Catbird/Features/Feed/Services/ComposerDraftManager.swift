//
//  ComposerDraftManager.swift
//  Catbird
//
//  Account-owned saved library. Active editing belongs to a scene session.
//

import Foundation
import OSLog
import SwiftUI
import SwiftData
import Petrel

@MainActor
@Observable
final class ComposerDraftManager {
  private(set) var savedDrafts: [DraftPostViewModel] = []
  private(set) var draftsLoaded = false
  var draftSyncIssue: String?

  @ObservationIgnored private weak var appState: AppState?
  @ObservationIgnored private var draftPersistence: DraftPersistence?
  @ObservationIgnored private var modelContext: ModelContext?
  @ObservationIgnored private var draftSyncService: DraftSyncService?
  @ObservationIgnored private var accountObservation: Task<Void, Never>?
  @ObservationIgnored private var deferredLaunchLoadTask: Task<Void, Never>?
  @ObservationIgnored private var pendingDraftImageCleanupTask: Task<Void, Never>?
  private struct SavedDraftClaimKey: Hashable {
    let accountDID: String
    let id: UUID
  }
  // AppState instances can be replaced during authentication while another
  // window still owns the same account. Claims span those manager instances.
  private static var savedDraftClaims: [SavedDraftClaimKey: ComposerDraftClaim] = [:]
  @ObservationIgnored private var testingAccountDID: String?
  /// Where scene recovery envelopes live (`.standard` in the app, a suite in tests). Draft photo
  /// cleanup reads them by default.
  private let recoveryDefaults: UserDefaults
  #if DEBUG
  /// Temporary stand-ins for the stores draft photo cleanup reads and the folder it works in, so
  /// tests neither depend on nor touch what the host app left there.
  struct DraftImageTestingStores {
    let handoff: UserDefaults
    let outboxQueue: URL
    let legacyDrafts: URL?
    let draftImages: URL?
    let quarantine: URL?
    let storeResetDate: Date?
  }

  @ObservationIgnored private var testingDraftImageStores: DraftImageTestingStores?
  #endif
  private var hasMigratedLegacyDrafts = false
  @ObservationIgnored private var loadedAccountDID: String?
  private let logger = Logger(subsystem: "blue.catbird", category: "ComposerDraftManager")

  init(appState: AppState? = nil) {
    self.appState = appState
    self.recoveryDefaults = .standard
    // The legacy minimized blob has no account or scene owner. Only a scene's
    // explicit recovery action may read, claim, or remove it.
  }

  #if DEBUG
  init(accountDID: String, modelContext: ModelContext, defaults: UserDefaults) {
    self.testingAccountDID = accountDID
    self.recoveryDefaults = defaults
    configureForTesting(modelContext: modelContext)
  }

  func configureForTesting(modelContext: ModelContext) {
    accountObservation?.cancel()
    accountObservation = nil
    deferredLaunchLoadTask?.cancel()
    deferredLaunchLoadTask = nil
    pendingDraftImageCleanupTask = nil
    draftSyncService?.cancelPendingWork()
    draftSyncService = nil
    draftSyncIssue = nil
    self.modelContext = modelContext
    loadedAccountDID = nil
    draftPersistence = DraftPersistence(modelContext: modelContext)
    reloadSavedDrafts()
  }

  /// A nil legacy-drafts or quarantine folder means there is none. A nil draft photo folder
  /// keeps the App Group's, which composer writes use, for cleanup; the orphan sweep then has no
  /// folder and refuses.
  func useDraftImageStoresForTesting(
    handoffDefaults: UserDefaults,
    outboxQueueURL: URL,
    legacyDraftsDirectory: URL? = nil,
    draftImagesDirectory: URL? = nil,
    quarantineDirectory: URL? = nil,
    storeResetDate: Date? = nil
  ) {
    testingDraftImageStores = DraftImageTestingStores(
      handoff: handoffDefaults, outboxQueue: outboxQueueURL,
      legacyDrafts: legacyDraftsDirectory, draftImages: draftImagesDirectory,
      quarantine: quarantineDirectory, storeResetDate: storeResetDate
    )
  }

  /// A test's own draft sync service over this manager's store, in place of none.
  func useDraftSyncServiceForTesting(_ service: DraftSyncService) {
    draftSyncService?.cancelPendingWork()
    draftSyncService = service
  }

  /// Waits for all scheduled background draft photo cleanups to finish.
  func waitForPendingDraftImageCleanup() async {
    while let task = pendingDraftImageCleanupTask {
      await task.value
      if pendingDraftImageCleanupTask == task {
        break
      }
    }
  }
  #endif

  func setModelContext(_ context: ModelContext) {
    // Idempotency guard: AppStateManager and CatbirdApp.handleSceneAppear both wire
    // container.mainContext during launch; avoid rebuilding DraftSyncService and running
    // redundant SwiftData main-context draft fetches when already bound to this context.
    if modelContext === context, draftPersistence != nil {
      return
    }
    modelContext = context
    loadedAccountDID = nil
    let persistence = DraftPersistence(modelContext: context)
    draftPersistence = persistence
    draftSyncService = DraftSyncService(
      persistence: persistence,
      clientProvider: { [weak self] in self?.appState?.atProtoClient },
      accountProvider: { [weak self] in
        guard let ownedDID = self?.currentAccountDID,
              AppStateManager.shared.lifecycle.userDID == ownedDID else { return nil }
        return ownedDID
      }
    )
    deferredLaunchLoadTask?.cancel()
    deferredLaunchLoadTask = Task(priority: .utility) { [weak self] in
      // Defer launch SwiftData draft hydration past initial feed settlement so
      // `DraftPersistence.fetchDrafts` never contends with the cold-launch frame.
      // Composer and Drafts UI call `ensureDraftsLoaded()` / `loadSavedDrafts()` if opened sooner.
      try? await Task.sleep(for: .milliseconds(1500))
      guard !Task.isCancelled, let self else { return }
      await self.migrateLegacyDraftsIfNeeded()
      if !self.draftsLoaded || self.loadedAccountDID != self.currentAccountDID {
        await self.loadSavedDrafts()
      }
    }
  }

  func updateAppState(_ appState: AppState?) {
    self.appState = appState
    accountObservation?.cancel()
    accountObservation = nil
    #if DEBUG
    if ProcessInfo.processInfo.arguments.contains("--social-actions-ui-fixture") { return }
    #endif
    guard appState != nil else { return }
    if loadedAccountDID != currentAccountDID {
      savedDrafts = []
      draftsLoaded = false
      loadedAccountDID = nil
    }
    // Start from the current state: each subscription only sees later changes,
    // and at launch the account is already authenticated when this runs, so the
    // first remote draft sync would otherwise wait for the next auth change.
    let authStates = AppStateManager.shared.authentication.currentAndFutureStates
    accountObservation = Task(priority: .utility) { [weak self] in
      var lastDID: String?
      var isInitialEmission = true
      for await state in authStates {
        guard !Task.isCancelled, let self else { return }
        guard state.userDID != lastDID else { continue }
        let deferInitialLaunch = isInitialEmission
        isInitialEmission = false
        lastDID = state.userDID
        self.draftSyncService?.cancelPendingWork()
        if deferInitialLaunch {
          try? await Task.sleep(for: .milliseconds(1500))
          guard !Task.isCancelled else { return }
        }
        // Saved rows and scene recovery retain their immutable account owner.
        if !self.draftsLoaded || self.loadedAccountDID != self.currentAccountDID {
          await self.loadSavedDrafts()
        }
        await self.performRemoteSync()
      }
    }
  }

  /// Ensures saved drafts for the current account are loaded immediately when a
  /// draft-consuming UI (composer or drafts browser) opens before the deferred launch load runs.
  func ensureDraftsLoaded() {
    guard draftPersistence != nil else { return }
    if !draftsLoaded || loadedAccountDID != currentAccountDID {
      reloadSavedDrafts()
    }
  }

  private var currentAccountDID: String? { appState?.userDID ?? testingAccountDID }

  // MARK: - Exclusive saved-row ownership

  func claimSavedDraft(id: UUID, claim: ComposerDraftClaim) throws -> PostComposerDraft {
    try validateAccount(claim.accountDID)
    guard let persistence = draftPersistence else { throw ComposerEditingError.persistenceUnavailable }
    let key = SavedDraftClaimKey(accountDID: claim.accountDID, id: id)
    if let owner = Self.savedDraftClaims[key], owner != claim {
      throw ComposerEditingError.alreadyClaimed(owner)
    }
    guard let model = try persistence.fetchDraftModel(id: id),
          model.accountDID == claim.accountDID,
          try persistence.syncState(for: model).deletedAt == nil else {
      throw ComposerEditingError.draftUnavailable
    }
    let draft = try model.decodeDraft()
    Self.savedDraftClaims[key] = claim
    LiveDraftMediaReferences.recordMutation()
    return draft
  }

  func releaseSavedDraft(id: UUID?, claim: ComposerDraftClaim) {
    guard let id else { return }
    let key = SavedDraftClaimKey(accountDID: claim.accountDID, id: id)
    guard Self.savedDraftClaims[key] == claim else { return }
    Self.savedDraftClaims.removeValue(forKey: key)
  }

  func savedDraftContent(id: UUID) -> PostComposerDraft? {
    guard let accountDID = currentAccountDID,
          let persistence = draftPersistence,
          let model = try? persistence.fetchDraftModel(id: id),
          model.accountDID == accountDID else { return nil }
    return try? model.decodeDraft()
  }

  /// Every local write is synchronous on the main actor, including the final
  /// owner check. No await can rotate a claim between validation and commit.
  func saveEditingSnapshot(
    _ snapshot: ComposerEditingSnapshot,
    expectedSavedDraft: PostComposerDraft? = nil
  ) throws -> UUID {
    try validateAccount(snapshot.claim.accountDID)
    try snapshot.requireWrittenPhotos()
    guard let persistence = draftPersistence, let context = modelContext else {
      throw ComposerEditingError.persistenceUnavailable
    }
    let id: UUID
    if let savedID = snapshot.savedDraftID {
      let key = SavedDraftClaimKey(accountDID: snapshot.claim.accountDID, id: savedID)
      guard Self.savedDraftClaims[key] == snapshot.claim else { throw ComposerEditingError.staleClaim }
      guard let model = try persistence.fetchDraftModel(id: savedID),
            model.accountDID == snapshot.claim.accountDID,
            try persistence.syncState(for: model).deletedAt == nil else {
        throw ComposerEditingError.draftUnavailable
      }
      let currentSaved = try model.decodeDraft()
      guard let expectedSavedDraft, currentSaved.matchesSavedBaseline(expectedSavedDraft) else {
        throw ComposerEditingError.savedDraftChanged
      }
      let draftToSave = snapshot.draft.adoptingSyncedInteractionDefaults(from: currentSaved)
      // Return early if content did not change, skipping redundant writes, reloads, and pushes (P178)
      if draftToSave == currentSaved {
        return savedID
      }
      try model.apply(draftToSave)
      model.touch()
      try context.save()
      LiveDraftMediaReferences.recordMutation()
      id = savedID
    } else {
      id = try persistence.saveDraft(snapshot.draft, accountDID: snapshot.claim.accountDID)
      Self.savedDraftClaims[SavedDraftClaimKey(accountDID: snapshot.claim.accountDID, id: id)] = snapshot.claim
    }
    reloadSavedDrafts()
    scheduleRemotePush(draftId: id, accountDID: snapshot.claim.accountDID)
    return id
  }

  /// Preserves an open composition in the saved library. Reusing a durable identical
  /// row avoids duplicates; unsaved new compositions become regular saved drafts,
  /// while edits forked off an existing saved row or preserved after a conflict stay
  /// marked with a specific recovery reason so they never overwrite or duplicate the
  /// original row's remote identity.
  @discardableResult
  func preserveEditingRecovery(
    _ snapshot: ComposerEditingSnapshot,
    recoveryReason: String? = nil
  ) throws -> UUID? {
    try validateAccount(snapshot.claim.accountDID)
    try snapshot.requireWrittenPhotos()
    guard let persistence = draftPersistence, let context = modelContext else {
      throw ComposerEditingError.persistenceUnavailable
    }
    if let id = snapshot.savedDraftID,
       let existing = try persistence.fetchDraftModel(id: id),
       existing.accountDID == snapshot.claim.accountDID,
       try persistence.syncState(for: existing).deletedAt == nil,
       try existing.decodeDraft().matchesSavedBaseline(snapshot.draft) {
      return id
    }
    // An untouched empty composer or reply context without authored content
    // does not need a library copy.
    guard snapshot.draft.hasMeaningfulContent else { return nil }
    let model = try DraftPost.create(from: snapshot.draft, accountDID: snapshot.claim.accountDID)
    let effectiveReason: String?
    if let recoveryReason {
      effectiveReason = recoveryReason
    } else if snapshot.savedDraftID != nil {
      effectiveReason = String(
        localized: "Unsaved edits kept separately from the original draft.",
        comment: "Banner shown when unsaved edits to an existing saved draft were preserved as a separate local copy"
      )
    } else {
      effectiveReason = nil
    }
    if let effectiveReason {
      var state = DraftSyncState()
      state.recoveryReason = effectiveReason
      model.syncMetadata = try JSONEncoder().encode(state)
    }
    context.insert(model)
    try context.save()
    LiveDraftMediaReferences.recordMutation()
    reloadSavedDrafts()
    if effectiveReason == nil {
      scheduleRemotePush(draftId: model.id, accountDID: snapshot.claim.accountDID)
    }
    return model.id
  }

  func deleteClaimedDraft(
    id: UUID,
    claim: ComposerDraftClaim,
    expectedSavedDraft: PostComposerDraft?
  ) throws {
    try validateAccount(claim.accountDID)
    let key = SavedDraftClaimKey(accountDID: claim.accountDID, id: id)
    guard Self.savedDraftClaims[key] == claim else { throw ComposerEditingError.staleClaim }
    guard let persistence = draftPersistence else { throw ComposerEditingError.persistenceUnavailable }
    guard let model = try persistence.fetchDraftModel(id: id),
          model.accountDID == claim.accountDID,
          try persistence.syncState(for: model).deletedAt == nil else {
      throw ComposerEditingError.draftUnavailable
    }
    guard let expectedSavedDraft, try model.decodeDraft().matchesSavedBaseline(expectedSavedDraft) else {
      throw ComposerEditingError.savedDraftChanged
    }
    try persistence.markDeleted(id: id, accountDID: claim.accountDID)
    Self.savedDraftClaims.removeValue(forKey: key)
    reloadSavedDrafts()
    scheduleRemoteSync(accountDID: claim.accountDID)
  }

  // MARK: - Draft photo files

  /// Schedules background deletion of draft photo files that a composition wrote and no longer
  /// uses.
  ///
  /// Files are kept if a live saved draft of any account, a recovery envelope in
  /// `recoveryDefaults` (this manager's when nil), the App Group handoff slot, the outbox, a
  /// legacy JSON draft, an open editor, or a pending account handoff still names them. Cleanup
  /// requests are serialized off `@MainActor` so composer lifecycle and outbox callers return
  /// without blocking. The main-actor scheduling step is signposted ("DraftPhotoCleanup").
  func removeUnreferencedDraftImageFiles(
    _ urlStrings: Set<String>,
    recoveryDefaults: UserDefaults? = nil
  ) {
    guard !urlStrings.isEmpty else { return }
    let signpost = PerformanceSignposts.beginInterval("DraftPhotoCleanup")
    let janitor = draftImageFileJanitor(recoveryDefaults: recoveryDefaults ?? self.recoveryDefaults)
    let previousTask = pendingDraftImageCleanupTask
    pendingDraftImageCleanupTask = Task.detached(priority: .utility) {
      await previousTask?.value
      _ = await janitor.removeUnreferenced(urlStrings)
    }
    PerformanceSignposts.endInterval("DraftPhotoCleanup", signpost)
  }

  /// A janitor over every draft store, honouring a test's stand-ins.
  private func draftImageFileJanitor(recoveryDefaults: UserDefaults) -> DraftImageFileJanitor {
    #if DEBUG
    if let stores = testingDraftImageStores {
      return DraftImageFileJanitor.standard(
        persistence: draftPersistence, recoveryDefaults: recoveryDefaults,
        handoffDefaults: stores.handoff, outboxQueueURL: stores.outboxQueue,
        legacyDraftsDirectory: stores.legacyDrafts,
        directory: stores.draftImages ?? CodableMediaItem.draftImagesDirectory
      )
    }
    #endif
    return DraftImageFileJanitor.standard(persistence: draftPersistence, recoveryDefaults: recoveryDefaults)
  }

  private func validateAccount(_ accountDID: String) throws {
    guard currentAccountDID == accountDID else { throw ComposerEditingError.wrongAccount }
  }

  // MARK: - Orphaned draft photos

  /// Runs DraftImageOrphanSweep when DraftImageOrphanSweepGate allows it, and records the start
  /// only then; every refusal is logged by name. The sync rules use this manager's service: the
  /// sweep waits for a complete sync of the current account, so another signed-in account's
  /// Bluesky drafts are protected by the 7-day threshold and the store quarantine and reset
  /// fence alone.
  func sweepOrphanedDraftImageFilesIfDue(
    now: Date = Date(),
    isInBackground: @escaping @MainActor () -> Bool = { PlatformApplication.isInBackground }
  ) async -> DraftImageOrphanSweep.Result {
    let lastStarted = (recoveryDefaults.object(forKey: DraftImageOrphanSweep.lastStartedKey) as? Double)
      .map(Date.init(timeIntervalSince1970:))
    let syncCompleted = currentAccountDID.map { draftSyncService?.syncedAccountsThisLaunch.contains($0) ?? false } ?? false
    if let refusal = DraftImageOrphanSweepGate.refusal(
      storeIsDurable: draftPersistence?.isBackedByDurableStore ?? false,
      isInBackground: isInBackground(),
      syncEnabled: draftSyncService?.isEnabled ?? false,
      syncRunning: draftSyncService?.isSyncing ?? false,
      syncCompletedThisLaunch: syncCompleted,
      lastStartedAt: lastStarted,
      now: now
    ) {
      DraftImageOrphanSweep.logRefusal(refusal)
      return .refused(refusal)
    }
    guard let folders = orphanSweepFolders() else {
      DraftImageOrphanSweep.logRefusal(.folderUnavailable)
      return .refused(.folderUnavailable)
    }
    recoveryDefaults.set(now.timeIntervalSince1970, forKey: DraftImageOrphanSweep.lastStartedKey)
    let recoveryDefaults = recoveryDefaults
    let sweep = DraftImageOrphanSweep(
      directory: folders.draftImages,
      quarantineDirectory: folders.quarantine,
      storeResetDate: folders.storeResetDate,
      janitor: { [weak self] in
        // A released manager has no stores to read, so the batch cancels.
        self?.draftImageFileJanitor(recoveryDefaults: recoveryDefaults)
          ?? .standard(persistence: nil, recoveryDefaults: recoveryDefaults, directory: folders.draftImages)
      },
      interruption: { [weak self] in
        guard let self else { return .cancelled }
        if self.draftSyncService?.isSyncing ?? false { return .draftSyncStarted }
        return isInBackground() ? nil : .returnedToForeground
      }
    )
    return .finished(await sweep.run(now: now))
  }

  private struct OrphanSweepFolders {
    let draftImages: URL
    let quarantine: URL?
    let storeResetDate: Date?
  }

  /// The app's draft photo folder, quarantine folder and last store reset, or a test's
  /// stand-ins. A manager built for tests sweeps only a folder a test handed it.
  private func orphanSweepFolders() -> OrphanSweepFolders? {
    #if DEBUG
    if let stores = testingDraftImageStores {
      return stores.draftImages.map {
        OrphanSweepFolders(draftImages: $0, quarantine: stores.quarantine, storeResetDate: stores.storeResetDate)
      }
    }
    if testingAccountDID != nil { return nil }
    #endif
    guard let directory = CodableMediaItem.draftImagesDirectory else { return nil }
    return OrphanSweepFolders(
      draftImages: directory,
      quarantine: CatbirdSwiftDataStore.quarantineDirectory,
      storeResetDate: CatbirdSwiftDataStore.lastStoreResetDate
    )
  }

  // MARK: - Saved library

  /// Creates an independent library row; never infers an active editor.
  func createSavedDraft(_ draft: PostComposerDraft) {
    guard let accountDID = currentAccountDID else { return }
    do { _ = try createSavedDraft(draft, accountDID: accountDID) }
    catch {
      Logger(subsystem: "blue.catbird", category: "ComposerDraftManager")
        .error("Failed to save draft: \(error.localizedDescription, privacy: .public)")
      draftSyncIssue = UserFacingError.message(
        for: error,
        action: String(localized: "save this draft", comment: "Action phrase when saving a composer draft fails")
      )
    }
  }

  @discardableResult
  func createSavedDraft(_ draft: PostComposerDraft, accountDID: String) throws -> UUID {
    try validateAccount(accountDID)
    guard let persistence = draftPersistence else { throw ComposerEditingError.persistenceUnavailable }
    let id = try persistence.saveDraft(draft, accountDID: accountDID)
    reloadSavedDrafts()
    scheduleRemotePush(draftId: id, accountDID: accountDID)
    return id
  }

  func deleteSavedDraft(_ draftId: UUID) {
    guard let accountDID = currentAccountDID, let persistence = draftPersistence else { return }
    guard Self.savedDraftClaims[SavedDraftClaimKey(accountDID: accountDID, id: draftId)] == nil else {
      draftSyncIssue = String(
        localized: "This draft is open in another composer. Close that editor before deleting it.",
        comment: "Warning shown when attempting to delete a draft currently open in another window"
      )
      return
    }
    do {
      try persistence.markDeleted(id: draftId, accountDID: accountDID)
      reloadSavedDrafts()
      scheduleRemoteSync(accountDID: accountDID)
    } catch {
      Logger(subsystem: "blue.catbird", category: "ComposerDraftManager")
        .error("Failed to delete draft: \(error.localizedDescription, privacy: .public)")
      draftSyncIssue = UserFacingError.message(
        for: error,
        action: String(localized: "delete this draft", comment: "Action phrase when deleting a composer draft fails")
      )
    }
  }

  func enableDraftSync() async {
    ExperimentalSettings.shared.draftSyncEnabled = true
    await performRemoteSync()
  }

  func saveRecoveryCopyToBluesky(_ draft: DraftPostViewModel) async {
    guard let account = currentAccountDID, account == draft.accountDID,
          let content = try? draft.decodeDraft() else { return }
    do {
      _ = try createSavedDraft(content, accountDID: account)
      await performRemoteSync()
    } catch {
      Logger(subsystem: "blue.catbird", category: "ComposerDraftManager")
        .error("Failed to save recovery copy of draft: \(error.localizedDescription, privacy: .public)")
      draftSyncIssue = UserFacingError.message(
        for: error,
        action: String(localized: "save a copy of this draft", comment: "Action phrase when saving a recovery copy of a draft fails")
      )
    }
  }

  var isDraftSyncEnabled: Bool { draftSyncService?.isEnabled ?? false }

  func performRemoteSync() async {
    guard let syncService = draftSyncService, syncService.isEnabled,
          let accountDID = currentAccountDID else { return }
    await syncService.syncDrafts(accountDID: accountDID)
    guard currentAccountDID == accountDID else { return }
    draftSyncIssue = syncService.lastIssue
    reloadSavedDrafts()
  }

  private func scheduleRemotePush(draftId: UUID, accountDID: String) {
    draftSyncService?.schedulePush(draftId: draftId, accountDID: accountDID)
  }

  private func scheduleRemoteSync(accountDID: String) {
    Task { [weak self] in
      guard let self, self.currentAccountDID == accountDID else { return }
      await self.performRemoteSync()
    }
  }

  func loadSavedDrafts() async { reloadSavedDrafts() }

  private func reloadSavedDrafts() {
    guard let persistence = draftPersistence else {
      savedDrafts = []
      draftsLoaded = false
      loadedAccountDID = nil
      return
    }
    guard let accountDID = currentAccountDID else {
      savedDrafts = []
      draftsLoaded = true
      loadedAccountDID = nil
      return
    }
    do {
      let models = try persistence.fetchDrafts(for: accountDID)
      normalizeLegacySessionRecovery(in: models, persistence: persistence)
      savedDrafts = models.map(DraftPostViewModel.init)
      loadedAccountDID = accountDID
      draftsLoaded = true
    } catch {
      Logger(subsystem: "blue.catbird", category: "ComposerDraftManager")
        .error("Failed to load saved drafts: \(error.localizedDescription, privacy: .public)")
      draftSyncIssue = UserFacingError.message(
        for: error,
        action: String(localized: "load your drafts", comment: "Action phrase when loading saved drafts fails")
      )
      draftsLoaded = true
    }
  }

  /// Clears the legacy blanket "Recovered from an earlier composer session." banner
  /// (and stale local-only sync issue copy) from pre-existing local drafts that have
  /// never been linked to a remote draft, while marking ambiguous legacy recovery rows
  /// as `staysLocalOnly` so genuine saved-row conflict copies created by older versions
  /// are never auto-uploaded without an explicit user action.
  private func normalizeLegacySessionRecovery(
    in models: [DraftPost],
    persistence: DraftPersistence
  ) {
    for model in models where model.remoteId == nil && model.syncMetadata != nil {
      guard var state = try? persistence.syncState(for: model),
            state.baselineLocal == nil,
            state.baselineRemote == nil else { continue }
      var changed = false
      if let reason = state.recoveryReason,
         DraftSyncState.isLegacySessionRecoveryReason(reason) {
        state.recoveryReason = nil
        state.staysLocalOnly = true
        changed = true
      }
      if state.issue == DraftSyncService.legacyLocalOnlyIssue {
        state.issue = nil
        changed = true
      }
      guard changed else { continue }
      if state.isEmpty {
        model.syncMetadata = nil
        try? modelContext?.save()
        LiveDraftMediaReferences.recordMutation()
      } else {
        try? persistence.saveSyncState(state, for: model)
      }
    }
  }

  var hasDraftsForCurrentAccount: Bool { draftsLoaded && !savedDrafts.isEmpty }

  // MARK: - Legacy Migration
  
  private let fileManager = FileManager.default

  /// Where earlier versions saved drafts as JSON. A draft whose migration failed stays there, so
  /// draft photo cleanup reads the folder as a store (DraftImageFileJanitor.standard).
  nonisolated static var legacyDraftsDirectoryURL: URL? {
    FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
      .appendingPathComponent("Catbird", isDirectory: true)
      .appendingPathComponent("Drafts", isDirectory: true)
  }
  
  /// Migrate legacy JSON drafts to SwiftData (one-time operation)
  private func migrateLegacyDraftsIfNeeded() async {
    logger.info("🔍 Checking if legacy draft migration is needed")
    
    guard !hasMigratedLegacyDrafts else {
      logger.debug("✅ Migration already completed in this session")
      return
    }
    guard let persistence = draftPersistence else {
      logger.warning("⚠️ No persistence - skipping migration")
      return
    }
    
    let migrationKey = "hasMigratedDraftsToSwiftData_v1"
    guard !UserDefaults.standard.bool(forKey: migrationKey) else {
      logger.info("✅ Migration already marked complete in UserDefaults")
      hasMigratedLegacyDrafts = true
      return
    }
    
    logger.info("🔄 Starting legacy draft migration to SwiftData")

    do {
      // Perform file I/O on background thread to avoid blocking main thread
      let legacyDir = Self.legacyDraftsDirectoryURL
      let fm = fileManager

      let jsonFiles: [URL] = try await Task.detached(priority: .utility) {
        // Check if legacy directory exists
        guard let legacyDir, fm.fileExists(atPath: legacyDir.path) else {
          return []
        }

        let fileURLs = try fm.contentsOfDirectory(
          at: legacyDir,
          includingPropertiesForKeys: [.creationDateKey, .contentModificationDateKey],
          options: .skipsHiddenFiles
        )

        return fileURLs.filter { $0.pathExtension == "json" }
      }.value

      guard !jsonFiles.isEmpty else {
        logger.info("ℹ️ No legacy drafts directory or files found - skipping migration")
        Task.detached(priority: .utility) {
          UserDefaults.standard.set(true, forKey: migrationKey)
        }
        hasMigratedLegacyDrafts = true
        return
      }

      logger.info("📄 Found \(jsonFiles.count) legacy JSON draft files to migrate")

      var migratedCount = 0
      var failedCount = 0

      // Use current account DID or a placeholder for orphaned drafts
      let accountDID = await currentAccountDID ?? "unknown_account"
      logger.info("🔑 Using account DID for migration: \(accountDID)")

      for fileURL in jsonFiles {
        do {
          logger.debug("📥 Migrating draft from: \(fileURL.lastPathComponent)")

          // Read file on background thread
          let savedDraft: SavedDraft = try await Task.detached(priority: .utility) {
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            let data = try Data(contentsOf: fileURL)
            return try decoder.decode(SavedDraft.self, from: data)
          }.value

          logger.debug("  Draft ID: \(savedDraft.id.uuidString), Created: \(savedDraft.createdDate)")

          // Migrate to SwiftData
          try await persistence.migrateLegacyDraft(
            id: savedDraft.id,
            draft: savedDraft.draft,
            accountDID: accountDID,
            createdDate: savedDraft.createdDate,
            modifiedDate: savedDraft.modifiedDate
          )

          // Delete legacy JSON file on background thread
          try await Task.detached(priority: .utility) {
            try fm.removeItem(at: fileURL)
          }.value
          migratedCount += 1
          logger.debug("  ✅ Migrated and deleted: \(fileURL.lastPathComponent)")

        } catch {
          logger.error("  ❌ Failed to migrate draft from \(fileURL.lastPathComponent): \(error.localizedDescription)")
          failedCount += 1
        }
      }

      logger.info("✅ Migration complete: \(migratedCount) drafts migrated, \(failedCount) failed")

      // Mark migration as complete on background thread
      Task.detached(priority: .utility) {
        UserDefaults.standard.set(true, forKey: migrationKey)
      }
      hasMigratedLegacyDrafts = true

      // Reload drafts after migration
      logger.debug("📂 Reloading drafts after migration")
      await loadSavedDrafts()

    } catch {
      logger.error("❌ Failed to migrate legacy drafts: \(error.localizedDescription)")
    }
  }
  
}

// MARK: - DraftPostViewModel

/// View model wrapper for DraftPost SwiftData model
struct DraftPostViewModel: Identifiable {
  let id: UUID
  let accountDID: String
  let createdDate: Date
  let modifiedDate: Date
  let previewText: String
  let hasPoll: Bool
  let hasBodyText: Bool
  let hasMedia: Bool
  let isReply: Bool
  let isQuote: Bool
  let isThread: Bool
  let isSynced: Bool
  let canSyncToBluesky: Bool
  let isLocalOnly: Bool
  let syncIssue: String?
  let recoveryReason: String?
  let remoteId: String?
  let remoteMediaDeviceName: String?
  let postCount: Int
  let thumbnailURLs: [URL]
  let mediaCount: Int
  let hasVideo: Bool
  /// The Circle a private draft is for. Circle drafts stay on this device.
  let circleName: String?
  
  private let draftData: Data
  
  init(draftPost: DraftPost) {
    self.id = draftPost.id
    self.accountDID = draftPost.accountDID
    self.createdDate = draftPost.createdDate
    self.modifiedDate = draftPost.modifiedDate
    let content = try? draftPost.decodeDraft()
    self.hasPoll = content?.poll != nil
    let storedPreview = draftPost.previewText
    if let content {
      let authoredText = !content.postText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        || content.threadEntries.contains { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
      self.hasBodyText = authoredText
      if storedPreview.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
        self.previewText = DraftPost.previewText(for: content)
      } else {
        self.previewText = storedPreview
      }
    } else {
      self.hasBodyText = !storedPreview.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      self.previewText = storedPreview
    }
    self.hasMedia = draftPost.hasMedia
    self.isReply = draftPost.isReply
    self.isQuote = draftPost.isQuote
    self.isThread = draftPost.isThread
    let syncState = draftPost.syncMetadata.flatMap { try? JSONDecoder().decode(DraftSyncState.self, from: $0) }
    let syncable = content.map { $0.circleDestination == nil && DraftSyncTranslator.isSyncable($0) } ?? false
    let isLegacyHiddenRecovery: Bool = {
      guard let reason = syncState?.recoveryReason,
            draftPost.remoteId == nil,
            syncState?.baselineLocal == nil,
            syncState?.baselineRemote == nil else { return false }
      return DraftSyncState.isLegacySessionRecoveryReason(reason)
    }()
    let staysLocalOnly = draftPost.remoteId == nil && (syncState?.staysLocalOnly == true || isLegacyHiddenRecovery)
    self.canSyncToBluesky = syncable
    self.isLocalOnly = draftPost.remoteId == nil && (!syncable || staysLocalOnly)
    self.isSynced = draftPost.remoteId != nil && syncState?.baselineLocal == content
      && syncState?.issue == nil && syncState?.recoveryReason == nil
    self.syncIssue = syncState?.issue == DraftSyncService.legacyLocalOnlyIssue ? nil : syncState?.issue
    self.recoveryReason = isLegacyHiddenRecovery ? nil : syncState?.recoveryReason
    self.remoteId = draftPost.remoteId
    self.remoteMediaDeviceName = draftPost.remoteMediaDeviceName
    self.draftData = draftPost.draftData
    self.circleName = content?.circleDestination?.name
    if let draft = content {
      let entries = draft.threadEntries
      self.postCount = draft.isThreadMode ? max(1, entries.count) : 1

      let images = draft.mediaItems + entries.flatMap(\.mediaItems)
      let videos = ([draft.videoItem] + entries.map(\.videoItem)).compactMap { $0 }
      let gifs = ([draft.selectedGif] + entries.map(\.selectedGif)).compactMap { $0 }
      self.mediaCount = images.count + videos.count + gifs.count + draft.stickerCount
      self.hasVideo = !videos.isEmpty
      self.thumbnailURLs = images
        .compactMap { $0.rawImageURLString.flatMap(URL.init(string:)) }
        .prefix(3)
        .map { $0 }
    } else {
      self.postCount = 1
      self.thumbnailURLs = []
      self.mediaCount = 0
      self.hasVideo = false
    }
  }
  
  func decodeDraft() throws -> PostComposerDraft {
    let decoder = JSONDecoder()
    return try decoder.decode(PostComposerDraft.self, from: draftData)
  }
}

// MARK: - Legacy SavedDraft Model (for migration only)

private struct SavedDraft: Codable {
  let id: UUID
  let createdDate: Date
  var modifiedDate: Date
  let draft: PostComposerDraft
}
