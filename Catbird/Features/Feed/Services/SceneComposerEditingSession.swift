//
//  SceneComposerEditingSession.swift
//  Catbird
//
//  An editor belongs to exactly one window and one account.
//

import Foundation
import OSLog
import Observation

struct ComposerDraftClaim: Hashable, Codable, Sendable {
  let sceneID: UUID
  let accountDID: String
  let token: UUID
}

struct ComposerEditingSnapshot {
  let claim: ComposerDraftClaim
  let revision: UInt64
  let draft: PostComposerDraft
  let savedDraftID: UUID?
}

enum ComposerEditingError: UserFacingLocalizedError {
  case invalidated
  case cancelled
  case staleClaim
  case staleRevision
  case savedDraftChanged
  case wrongAccount
  case alreadyClaimed(ComposerDraftClaim)
  case draftUnavailable
  case persistenceUnavailable
  case legacyRecoveryUnavailable

  var errorDescription: String? {
    switch self {
    case .invalidated:
      return String(localized: "This composer session has ended. Reopen the draft to continue.", comment: "Error when a composer window session is no longer valid")
    case .cancelled:
      return String(localized: "This draft operation was cancelled.", comment: "Error when saving or claiming a draft is cancelled")
    case .staleClaim, .staleRevision:
      return String(localized: "The draft changed before this operation completed. Your newer draft has been kept.", comment: "Error when a draft revision changed concurrently")
    case .savedDraftChanged:
      return String(localized: "The saved draft changed elsewhere. The newer saved draft and your current editor have both been kept.", comment: "Error when a saved draft was modified in another window or device")
    case .wrongAccount:
      return String(localized: "This draft belongs to a different account.", comment: "Error when opening a draft owned by a different user account")
    case .alreadyClaimed:
      return String(localized: "This draft is already open in another window. Close that editor before opening it here.", comment: "Error when a draft is already claimed by another composer window")
    case .draftUnavailable:
      return String(localized: "This saved draft is no longer available.", comment: "Error when a saved draft was deleted or cannot be loaded")
    case .persistenceUnavailable:
      return String(localized: "Draft storage is not ready. Your current draft has been kept.", comment: "Error when local draft persistence is not initialized")
    case .legacyRecoveryUnavailable:
      return String(localized: "There is no readable previous draft to recover.", comment: "Error when legacy draft recovery finds no valid draft")
    }
  }
}

/// Ownership is outside PostComposerDraft so existing content bytes and the
/// saved-draft schema remain compatible. Runtime tokens are always reminted.
private struct ComposerMinimizedDraftEnvelope: Codable {
  let version: Int
  let sceneID: UUID
  let accountDID: String
  let claimToken: UUID
  let revision: UInt64
  let draft: PostComposerDraft
  let savedDraftID: UUID?
  let savedDraftBaseline: PostComposerDraft?
  let initialSavedDraft: PostComposerDraft?
  let isMinimized: Bool
  let detachedSavedRowRecoveryReason: String?

  init(
    version: Int,
    sceneID: UUID,
    accountDID: String,
    claimToken: UUID,
    revision: UInt64,
    draft: PostComposerDraft,
    savedDraftID: UUID?,
    savedDraftBaseline: PostComposerDraft?,
    initialSavedDraft: PostComposerDraft? = nil,
    isMinimized: Bool,
    detachedSavedRowRecoveryReason: String?
  ) {
    self.version = version
    self.sceneID = sceneID
    self.accountDID = accountDID
    self.claimToken = claimToken
    self.revision = revision
    self.draft = draft
    self.savedDraftID = savedDraftID
    self.savedDraftBaseline = savedDraftBaseline
    self.initialSavedDraft = initialSavedDraft
    self.isMinimized = isMinimized
    self.detachedSavedRowRecoveryReason = detachedSavedRowRecoveryReason
  }
}

@MainActor
@Observable
final class SceneComposerEditingSession {
  let sceneID: UUID
  let accountDID: String
  private(set) var currentDraft: PostComposerDraft?
  private(set) var savedDraftID: UUID?
  private(set) var activeClaim: ComposerDraftClaim?
  private(set) var isMinimized = false
  private(set) var lastIssue: String?

  /// Whether a minimized composition holds something the user wrote or attached. The compose
  /// button and the tab accessory show the draft affordance only for this, never for a
  /// minimized composition that is empty (blank text, or only reply context).
  var hasMinimizedDraft: Bool {
    isMinimized && (currentDraft?.hasMeaningfulContent ?? false)
  }

  @ObservationIgnored private let manager: ComposerDraftManager
  @ObservationIgnored private let defaults: UserDefaults
  @ObservationIgnored private let persistDelay: Duration
  @ObservationIgnored private var persistTask: Task<Void, Never>?
  @ObservationIgnored private var revision: UInt64 = 0
  @ObservationIgnored private var activeEditorID: UUID?
  @ObservationIgnored private var liveDraftProvider: LiveDraftProvider?
  @ObservationIgnored private var isFlushingLiveDraft = false
  @ObservationIgnored private var savedDraftBaseline: PostComposerDraft?
  @ObservationIgnored private var initialSavedDraft: PostComposerDraft?
  @ObservationIgnored private var detachedSavedRowRecoveryReason: String?
  @ObservationIgnored private var isInvalidated = false
  /// Draft photo files the active composition created (CodableMediaItem.writeImageData). When the
  /// composition ends (discarded, posted, saved as a draft, closed as an empty reply, or
  /// replaced), these go to DraftImageFileJanitor once its last row, tombstone or replacement
  /// envelope is stored. The janitor keeps any file a live draft, envelope, handoff or open
  /// editor names.
  @ObservationIgnored private var createdDraftImageFiles: Set<String> = []

  nonisolated static let legacyRecoveryKey = "composerMinimizedDraft"
  nonisolated static let persistenceKeyPrefix = "composerEditingSession.v1."

  private struct LiveDraftProvider {
    let editorID: UUID
    let claim: ComposerDraftClaim
    let snapshot: @MainActor () -> PostComposerDraft?
  }

  static func persistenceKey(sceneID: UUID, accountDID: String) -> String {
    let account = Data(accountDID.utf8).base64EncodedString()
    return "\(persistenceKeyPrefix)\(account).\(sceneID.uuidString)"
  }

  /// The recovery envelopes of every scene and account, and the legacy minimized draft, as
  /// stored. Draft photo cleanup searches them for file names; a value that is not data throws.
  nonisolated static func storedRecoveryData(in defaults: UserDefaults) throws -> [Data] {
    var stored: [Data] = []
    for (key, value) in defaults.dictionaryRepresentation()
    where key.hasPrefix(persistenceKeyPrefix) || key == legacyRecoveryKey {
      guard let data = value as? Data else {
        throw DraftImageFileJanitor.ReferenceStoreError.unreadable(
          String(localized: "A composer recovery envelope", comment: "Name of a composer recovery record in storage error messages")
        )
      }
      stored.append(data)
    }
    return stored
  }

  convenience init(appState: AppState, sceneID: UUID) {
    self.init(
      manager: appState.composerDraftManager,
      accountDID: appState.userDID,
      sceneID: sceneID,
      defaults: .standard
    )
  }

  init(
    manager: ComposerDraftManager,
    accountDID: String,
    sceneID: UUID,
    defaults: UserDefaults,
    persistDelay: Duration = .milliseconds(500)
  ) {
    self.manager = manager
    self.accountDID = accountDID
    self.sceneID = sceneID
    self.defaults = defaults
    self.persistDelay = persistDelay
    restoreScopedRecovery()
    LiveDraftMediaReferences.register(self)
  }

  var hasLegacyRecovery: Bool { defaults.data(forKey: Self.legacyRecoveryKey) != nil }

  @discardableResult
  func beginNew(draft: PostComposerDraft? = nil) throws -> ComposerDraftClaim {
    try requireValidSession()
    let draft = draft ?? Self.emptyDraft()
    let abandonedFiles = try preserveReplacedEditor()
    let claim = makeClaim()
    install(draft: draft, savedID: nil, claim: claim, minimized: false)
    // After the new envelope replaces the old one in this scene's slot.
    defer { removeUnreferencedDraftImageFiles(abandonedFiles) }
    try persistCurrentRecovery()
    return claim
  }

  @discardableResult
  func restoreSaved(_ saved: DraftPostViewModel) throws -> ComposerDraftClaim {
    try requireValidSession()
    guard saved.accountDID == accountDID else { throw ComposerEditingError.wrongAccount }
    if savedDraftID == saved.id, let claim = activeClaim {
      _ = resume(claim: claim)
      return claim
    }
    let claim = makeClaim()
    // Acquire first: a refused second-window claim must leave this editor intact.
    let draft = try manager.claimSavedDraft(id: saved.id, claim: claim)
    do {
      let abandonedFiles = try preserveReplacedEditor()
      install(
        draft: draft,
        savedID: saved.id,
        claim: claim,
        minimized: false,
        baseline: draft,
        initialSavedDraft: draft
      )
      defer { removeUnreferencedDraftImageFiles(abandonedFiles) }
      try persistCurrentRecovery()
      return claim
    } catch {
      manager.releaseSavedDraft(id: saved.id, claim: claim)
      throw error
    }
  }

  func snapshot() -> ComposerEditingSnapshot? {
    guard !isInvalidated, let claim = activeClaim, let draft = currentDraft else { return nil }
    return ComposerEditingSnapshot(claim: claim, revision: revision, draft: draft, savedDraftID: savedDraftID)
  }

  /// A restored saved-row claim can outlive several composer presentations.
  /// Only the latest attached view model may apply delayed media/editor work.
  @discardableResult
  func claimEditor(_ editorID: UUID, claim: ComposerDraftClaim) -> Bool {
    guard owns(claim), !Task.isCancelled else { return false }
    if activeEditorID != editorID {
      flushLiveDraftProvider()
      guard owns(claim) else { return false }
      liveDraftProvider = nil
    }
    activeEditorID = editorID
    LiveDraftMediaReferences.recordMutation()
    return true
  }

  func ownsEditor(_ editorID: UUID, claim: ComposerDraftClaim) -> Bool {
    owns(claim) && activeEditorID == editorID && !Task.isCancelled
  }

  @discardableResult
  func releaseEditor(_ editorID: UUID, claim: ComposerDraftClaim) -> Bool {
    guard owns(claim), activeEditorID == editorID else { return false }
    flushLiveDraftProvider()
    guard owns(claim), activeEditorID == editorID else { return false }
    liveDraftProvider = nil
    activeEditorID = nil
    return true
  }

  @discardableResult
  func registerLiveDraftProvider(
    editorID: UUID,
    claim: ComposerDraftClaim,
    provider: @escaping @MainActor () -> PostComposerDraft?
  ) -> Bool {
    guard ownsEditor(editorID, claim: claim) else { return false }
    liveDraftProvider = LiveDraftProvider(editorID: editorID, claim: claim, snapshot: provider)
    return true
  }

  @discardableResult
  func unregisterLiveDraftProvider(editorID: UUID, claim: ComposerDraftClaim) -> Bool {
    guard owns(claim), activeEditorID == editorID,
          let provider = liveDraftProvider,
          provider.editorID == editorID, provider.claim == claim else { return false }
    flushLiveDraftProvider()
    guard owns(claim), activeEditorID == editorID,
          liveDraftProvider?.editorID == editorID,
          liveDraftProvider?.claim == claim else { return false }
    liveDraftProvider = nil
    return true
  }

  @discardableResult
  func update(_ draft: PostComposerDraft, claim: ComposerDraftClaim) -> Bool {
    guard owns(claim), !Task.isCancelled else { return false }
    if currentDraft != draft {
      currentDraft = draft
      revision &+= 1
      LiveDraftMediaReferences.recordMutation()
    }
    schedulePersistence()
    return true
  }

  @discardableResult
  func minimize(claim: ComposerDraftClaim) -> Bool {
    guard owns(claim), !Task.isCancelled else { return false }
    flushLiveDraftProvider()
    guard owns(claim) else { return false }
    if let snapshot = snapshot(), !snapshot.draft.hasMeaningfulContent {
      // An empty composition (a new post or a reply) is not a draft: minimizing it would
      // leave the compose button showing a draft with nothing in it. Release the editor and
      // its recovery without deleting a saved draft row. Nothing is kept, so it ends like a
      // discard: photos it picked and removed go too.
      let createdFiles = createdDraftImageFiles
      finish(snapshot: snapshot)
      removeUnreferencedDraftImageFiles(createdFiles)
      return true
    }
    isMinimized = true
    return persistRecoveryReportingFailure()
  }

  @discardableResult
  func resume(claim: ComposerDraftClaim) -> Bool {
    guard owns(claim), !Task.isCancelled else { return false }
    flushLiveDraftProvider()
    guard owns(claim) else { return false }
    isMinimized = false
    return persistRecoveryReportingFailure()
  }

  /// Save and detach only the exact captured content. Newer typing is never
  /// cleared by a delayed stash callback, even when it has the same claim.
  @discardableResult
  func stash(_ snapshot: ComposerEditingSnapshot) throws -> UUID {
    try requireCurrent(snapshot)
    let createdFiles = createdDraftImageFiles
    do {
      let id = try manager.saveEditingSnapshot(snapshot, expectedSavedDraft: savedDraftBaseline)
      manager.releaseSavedDraft(id: id, claim: snapshot.claim)
      finish(snapshot: snapshot)
      // The saved row now names every photo it kept.
      removeUnreferencedDraftImageFiles(createdFiles)
      return id
    } catch {
      preserveEditorAfterSavedRowConflict(error)
      Logger(subsystem: "blue.catbird", category: "SceneComposerEditingSession")
        .error("Failed to stash draft: \(error.localizedDescription, privacy: .public)")
      lastIssue = UserFacingError.message(
        for: error,
        action: String(localized: "save this draft", comment: "Action phrase when stashing a composer draft fails")
      )
      throw error
    }
  }

  /// Ends the composition and tombstones the saved row it restored, if any. A composition
  /// removes the draft photo files it created that nothing else names (a live saved draft,
  /// another scene, a handoff or an open editor); files it did not create, a restored row's own
  /// photos included, are left to DraftImageOrphanSweep.
  @discardableResult
  func discard(claim: ComposerDraftClaim) -> Bool {
    guard owns(claim), !Task.isCancelled, let snapshot = snapshot() else { return false }
    let createdFiles = createdDraftImageFiles
    do {
      if let id = snapshot.savedDraftID {
        try manager.deleteClaimedDraft(id: id, claim: claim, expectedSavedDraft: savedDraftBaseline)
      }
      finish(snapshot: snapshot)
      // After finish, this session and the editor it served no longer name these files.
      removeUnreferencedDraftImageFiles(createdFiles)
      return true
    } catch {
      preserveEditorAfterSavedRowConflict(error)
      Logger(subsystem: "blue.catbird", category: "SceneComposerEditingSession")
        .error("Failed to discard draft: \(error.localizedDescription, privacy: .public)")
      lastIssue = UserFacingError.message(
        for: error,
        action: String(localized: "discard this draft", comment: "Action phrase when discarding a composer draft fails")
      )
      return false
    }
  }

  /// Ends the composition without deleting its saved draft row. If debounced autosave
  /// already wrote edits through to the saved row during this session, restores the row
  /// to its pre-session baseline before releasing the claim.
  @discardableResult
  func revert(claim: ComposerDraftClaim) -> Bool {
    guard owns(claim), !Task.isCancelled, let snapshot = snapshot() else { return false }
    persistTask?.cancel()
    persistTask = nil
    let createdFiles = createdDraftImageFiles
    if let id = snapshot.savedDraftID,
       let original = initialSavedDraft,
       let currentBaseline = savedDraftBaseline,
       !currentBaseline.matchesSavedBaseline(original) {
      let revertSnapshot = ComposerEditingSnapshot(
        claim: claim,
        revision: snapshot.revision,
        draft: original,
        savedDraftID: id
      )
      do {
        _ = try manager.saveEditingSnapshot(revertSnapshot, expectedSavedDraft: currentBaseline)
      } catch {
        // Leave any concurrently modified remote/local row intact when releasing the claim.
        Logger(subsystem: "blue.catbird", category: "SceneComposerEditingSession")
          .error("Failed to revert saved draft baseline: \(error.localizedDescription, privacy: .public)")
        lastIssue = UserFacingError.message(
          for: error,
          action: String(localized: "revert this draft", comment: "Action phrase when reverting a composer draft fails")
        )
      }
    }
    finish(snapshot: snapshot)
    removeUnreferencedDraftImageFiles(createdFiles)
    return true
  }

  @discardableResult
  func completeSubmission(_ snapshot: ComposerEditingSnapshot) -> Bool {
    do {
      try requireCurrent(snapshot)
      let createdFiles = createdDraftImageFiles
      if let id = snapshot.savedDraftID {
        try manager.deleteClaimedDraft(
          id: id, claim: snapshot.claim, expectedSavedDraft: savedDraftBaseline
        )
      }
      finish(snapshot: snapshot)
      // Posted: uploads are done and nothing reopens this composition.
      removeUnreferencedDraftImageFiles(createdFiles)
      return true
    } catch {
      preserveEditorAfterSavedRowConflict(error)
      Logger(subsystem: "blue.catbird", category: "SceneComposerEditingSession")
        .error("Failed to complete draft submission cleanup: \(error.localizedDescription, privacy: .public)")
      lastIssue = UserFacingError.message(
        for: error,
        action: String(localized: "finish publishing this draft", comment: "Action phrase when cleaning up a published draft fails")
      )
      return false
    }
  }

  /// A successful cross-account handoff ends only its source editor. Its row
  /// and media continue to belong to the source account; target begins anew.
  @discardableResult
  func detachForTransfer(_ snapshot: ComposerEditingSnapshot) -> Bool {
    do {
      try requireValidSession()
      guard owns(snapshot.claim) else { throw ComposerEditingError.staleClaim }
      flushLiveDraftProvider()
      try requireCurrent(snapshot)
      try archiveRecovery(snapshot)
      finish(snapshot: snapshot)
      return true
    } catch {
      Logger(subsystem: "blue.catbird", category: "SceneComposerEditingSession")
        .error("Failed to detach draft for transfer: \(error.localizedDescription, privacy: .public)")
      lastIssue = UserFacingError.message(
        for: error,
        action: String(localized: "transfer this draft", comment: "Action phrase when detaching a draft for account handoff fails")
      )
      return false
    }
  }

  /// Scene/account teardown preserves recoverable content and invalidates all
  /// callbacks, including a cancelled debounce waking after a replacement.
  func invalidate() {
    guard !isInvalidated else { return }
    flushLiveDraftProvider()
    persistTask?.cancel()
    persistTask = nil
    let previous = snapshot()
    if let previous, Self.pendingOutboxEdits[previous.claim.token]?.revision == previous.revision {
      // Keep the scoped envelope, but let the outbox write decide which store owns the draft.
      Self.pendingOutboxEdits[previous.claim.token]?.sceneClosed = true
    } else if let previous {
      do {
        // Closed windows may never get their SceneStorage identity back. Keep
        // new content discoverable in the library as well as the scoped key.
        if let recoveryID = try manager.preserveEditingRecovery(
          previous,
          recoveryReason: detachedSavedRowRecoveryReason
        ) {
          savedDraftID = recoveryID
          savedDraftBaseline = previous.draft
          initialSavedDraft = previous.draft
          detachedSavedRowRecoveryReason = nil
        }
      } catch {
        Logger(subsystem: "blue.catbird", category: "SceneComposerEditingSession")
          .error("Failed to preserve editing recovery on invalidate: \(error.localizedDescription, privacy: .public)")
        lastIssue = UserFacingError.message(
          for: error,
          action: String(localized: "preserve your draft", comment: "Action phrase when preserving a composer draft during teardown fails")
        )
      }
    }
    _ = persistRecoveryReportingFailure()
    if let previous {
      manager.releaseSavedDraft(id: previous.savedDraftID, claim: previous.claim)
    }
    isInvalidated = true
    liveDraftProvider = nil
    activeEditorID = nil
    activeClaim = nil
    isMinimized = false
  }

  /// Whether `claim` still names this session's composition. Unlike `ownsEditor`, this ignores
  /// task cancellation, so a cleanup running in a cancelled task still sees open editors.
  func isCurrent(_ claim: ComposerDraftClaim) -> Bool { owns(claim) }

  /// Records a draft photo file an editor created for the composition `claim` names.
  /// Returns false when that composition has ended; the caller then disposes of the file.
  @discardableResult
  func recordCreatedDraftImageFile(_ urlString: String, claim: ComposerDraftClaim) -> Bool {
    guard owns(claim) else { return false }
    createdDraftImageFiles.insert(urlString)
    LiveDraftMediaReferences.recordMutation()
    return true
  }

  /// Removes draft photo files nothing names any more (DraftImageFileJanitor).
  func removeUnreferencedDraftImageFiles(_ urlStrings: Set<String>) {
    manager.removeUnreferencedDraftImageFiles(urlStrings, recoveryDefaults: defaults)
  }

  /// Legacy minimized bytes have no provable owner. Claiming them requires a
  /// deliberate action and a successful account-owned durable library save.
  @discardableResult
  func recoverLegacyDraft() throws -> ComposerDraftClaim {
    try requireValidSession()
    guard let bytes = defaults.data(forKey: Self.legacyRecoveryKey),
          let draft = try? JSONDecoder().decode(PostComposerDraft.self, from: bytes) else {
      throw ComposerEditingError.legacyRecoveryUnavailable
    }
    let abandonedFiles = try preserveReplacedEditor()
    let claim = makeClaim()
    let snapshot = ComposerEditingSnapshot(claim: claim, revision: 0, draft: draft, savedDraftID: nil)
    let id = try manager.saveEditingSnapshot(snapshot)
    install(draft: draft, savedID: id, claim: claim, minimized: false, baseline: draft)
    defer { removeUnreferencedDraftImageFiles(abandonedFiles) }
    try persistCurrentRecovery()
    if defaults.data(forKey: Self.legacyRecoveryKey) == bytes {
      defaults.removeObject(forKey: Self.legacyRecoveryKey)
    }
    return claim
  }

  private func makeClaim() -> ComposerDraftClaim {
    ComposerDraftClaim(sceneID: sceneID, accountDID: accountDID, token: UUID())
  }

  private func install(
    draft: PostComposerDraft, savedID: UUID?, claim: ComposerDraftClaim,
    minimized: Bool, baseline: PostComposerDraft? = nil,
    initialSavedDraft: PostComposerDraft? = nil,
    detachedSavedRowReason: String? = nil
  ) {
    persistTask?.cancel()
    persistTask = nil
    if let previousClaim = activeClaim {
      manager.releaseSavedDraft(id: savedDraftID, claim: previousClaim)
    }
    liveDraftProvider = nil
    activeEditorID = nil
    currentDraft = draft
    savedDraftID = savedID
    savedDraftBaseline = baseline
    self.initialSavedDraft = initialSavedDraft ?? baseline
    detachedSavedRowRecoveryReason = detachedSavedRowReason
    activeClaim = claim
    revision = 0
    isMinimized = minimized
    lastIssue = nil
    createdDraftImageFiles = []
    LiveDraftMediaReferences.recordMutation()
  }

  private func owns(_ claim: ComposerDraftClaim) -> Bool {
    !isInvalidated && claim.sceneID == sceneID && claim.accountDID == accountDID && activeClaim == claim
  }

  private func requireValidSession() throws {
    guard !isInvalidated else { throw ComposerEditingError.invalidated }
    guard !Task.isCancelled else { throw ComposerEditingError.cancelled }
  }

  private func requireCurrent(_ snapshot: ComposerEditingSnapshot) throws {
    try requireValidSession()
    guard owns(snapshot.claim) else { throw ComposerEditingError.staleClaim }
    guard snapshot.revision == revision, snapshot.savedDraftID == savedDraftID,
          snapshot.draft == currentDraft else { throw ComposerEditingError.staleRevision }
  }

  /// Keeps the composition a new one replaces in the library: its saved row, or a recovery copy
  /// that names what it kept (none when it was too empty to keep). The draft photo files it
  /// created are returned; the caller removes the rest after the replacement envelope.
  private func preserveReplacedEditor() throws -> Set<String> {
    flushLiveDraftProvider()
    guard let snapshot = snapshot() else { return [] }
    try archiveRecovery(snapshot)
    return createdDraftImageFiles
  }

  private func finish(snapshot: ComposerEditingSnapshot) {
    persistTask?.cancel()
    persistTask = nil
    manager.releaseSavedDraft(id: snapshot.savedDraftID, claim: snapshot.claim)
    removeRecovery(ownedBy: snapshot.claim)
    liveDraftProvider = nil
    activeEditorID = nil
    activeClaim = nil
    currentDraft = nil
    savedDraftID = nil
    savedDraftBaseline = nil
    initialSavedDraft = nil
    detachedSavedRowRecoveryReason = nil
    revision &+= 1
    isMinimized = false
    createdDraftImageFiles = []
    // Media can also be referenced by another scene, a source account row or
    // recovery envelope. Teardown never unlinks files; the caller passes the files
    // this composition created to the janitor, which keeps any that are still named.
  }

  private var persistenceKey: String { Self.persistenceKey(sceneID: sceneID, accountDID: accountDID) }

  /// Teardown may run in a cancelled task, so ownership is checked independently
  /// of cancellation. The weak-capturing view-model provider cannot outlive or
  /// replace the exact draft claim and presentation that registered it.
  private func flushLiveDraftProvider() {
    guard !isFlushingLiveDraft, let provider = liveDraftProvider,
          owns(provider.claim), activeEditorID == provider.editorID else { return }
    isFlushingLiveDraft = true
    defer { isFlushingLiveDraft = false }
    guard let draft = provider.snapshot(),
          owns(provider.claim), activeEditorID == provider.editorID,
          liveDraftProvider?.claim == provider.claim,
          liveDraftProvider?.editorID == provider.editorID else { return }
    if currentDraft != draft {
      currentDraft = draft
      revision &+= 1
    }
    _ = persistRecoveryReportingFailure()
  }

  private func encodedEnvelope(_ snapshot: ComposerEditingSnapshot) throws -> Data {
    try JSONEncoder().encode(ComposerMinimizedDraftEnvelope(
      version: 1, sceneID: sceneID, accountDID: accountDID,
      claimToken: snapshot.claim.token, revision: snapshot.revision,
      draft: snapshot.draft, savedDraftID: snapshot.savedDraftID,
      savedDraftBaseline: savedDraftBaseline,
      initialSavedDraft: initialSavedDraft,
      isMinimized: isMinimized,
      detachedSavedRowRecoveryReason: detachedSavedRowRecoveryReason
    ))
  }

  @discardableResult
  private func archiveRecovery(_ snapshot: ComposerEditingSnapshot) throws -> UUID? {
    try manager.preserveEditingRecovery(snapshot, recoveryReason: detachedSavedRowRecoveryReason)
  }

  private func persistCurrentRecovery() throws {
    guard let snapshot = snapshot() else { return }
    defaults.set(try encodedEnvelope(snapshot), forKey: persistenceKey)
    LiveDraftMediaReferences.recordMutation()
  }

  private func persistRecoveryReportingFailure() -> Bool {
    do {
      try persistCurrentRecovery()
      return true
    } catch {
      Logger(subsystem: "blue.catbird", category: "SceneComposerEditingSession")
        .error("Failed to persist composer recovery envelope: \(error.localizedDescription, privacy: .public)")
      lastIssue = UserFacingError.message(
        for: error,
        action: String(localized: "save your draft", comment: "Action phrase when persisting composer recovery state fails")
      )
      return false
    }
  }

  private func removeRecovery(ownedBy claim: ComposerDraftClaim) {
    guard let bytes = defaults.data(forKey: persistenceKey),
          let envelope = try? JSONDecoder().decode(ComposerMinimizedDraftEnvelope.self, from: bytes),
          envelope.claimToken == claim.token else { return }
    defaults.removeObject(forKey: persistenceKey)
  }

  private func schedulePersistence() {
    persistTask?.cancel()
    guard let captured = snapshot() else { return }
    persistTask = Task { [weak self, delay = persistDelay] in
      do { try await Task.sleep(for: delay) }
      catch { return }
      guard !Task.isCancelled, let self else { return }
      do {
        try self.requireCurrent(captured)
        // Always preserve the editor even when its saved row was deleted or
        // changed elsewhere and can no longer accept a write-through save.
        try self.persistCurrentRecovery()
        if captured.savedDraftID != nil {
          let savedID = try self.manager.saveEditingSnapshot(
            captured, expectedSavedDraft: self.savedDraftBaseline
          )
          self.savedDraftBaseline = self.manager.savedDraftContent(id: savedID) ?? captured.draft
          try self.persistCurrentRecovery()
        }
      } catch {
        self.preserveEditorAfterSavedRowConflict(error)
        Logger(subsystem: "blue.catbird", category: "SceneComposerEditingSession")
          .error("Scheduled draft persistence failed: \(error.localizedDescription, privacy: .public)")
        self.lastIssue = UserFacingError.message(
          for: error,
          action: String(localized: "save your draft", comment: "Action phrase when autosaving a composer draft fails")
        )
      }
    }
  }

  /// Remote reconciliation can replace a row even while its local editor owns
  /// the scene claim. Keep both versions; never write or tombstone the new row.
  private func preserveEditorAfterSavedRowConflict(_ error: Error) {
    guard let editingError = error as? ComposerEditingError else { return }
    switch editingError {
    case .savedDraftChanged, .draftUnavailable: break
    default: return
    }
    guard let previous = snapshot(), previous.savedDraftID != nil else { return }
    do {
      let conflictReason = String(
        localized: "Kept separately because the original draft changed.",
        comment: "Banner shown when a draft edited concurrently was kept as a separate local copy"
      )
      let recoveryID = try manager.preserveEditingRecovery(previous, recoveryReason: conflictReason)
      if let recoveryID {
        _ = try manager.claimSavedDraft(id: recoveryID, claim: previous.claim)
      }
      if recoveryID != previous.savedDraftID {
        manager.releaseSavedDraft(id: previous.savedDraftID, claim: previous.claim)
      }
      persistTask?.cancel()
      persistTask = nil
      savedDraftID = recoveryID
      savedDraftBaseline = recoveryID == nil ? nil : previous.draft
      initialSavedDraft = recoveryID == nil ? nil : previous.draft
      detachedSavedRowRecoveryReason = recoveryID == nil ? conflictReason : nil
      revision &+= 1
      try persistCurrentRecovery()
    } catch {
      // A failed recovery save must not discard the current editor. Its scoped
      // envelope still holds the original baseline and body for a later retry.
      _ = persistRecoveryReportingFailure()
    }
  }

  private func restoreScopedRecovery() {
    guard let bytes = defaults.data(forKey: persistenceKey),
          let envelope = try? JSONDecoder().decode(ComposerMinimizedDraftEnvelope.self, from: bytes),
          envelope.version == 1, envelope.sceneID == sceneID,
          envelope.accountDID == accountDID else { return }
    // Reopening the same window must not claim an edit that the outbox still owns.
    guard Self.pendingOutboxEdits[envelope.claimToken]?.revision != envelope.revision else { return }
    // An open composer persists its envelope as soon as it starts, so an empty one is left
    // behind when the app quits, the scene closes or the account switches with nothing typed.
    // Restoring it would bring it back minimized, as a phantom draft. Drop it instead; a saved
    // row it pointed at stays in the library untouched.
    guard envelope.draft.hasMeaningfulContent else {
      defaults.removeObject(forKey: persistenceKey)
      return
    }
    let claim = makeClaim()
    var restoredDraft = envelope.draft
    var restoredSavedID: UUID?
    var baseline: PostComposerDraft?
    var recoveryIssue: String?
    var detachedReason = envelope.detachedSavedRowRecoveryReason
    if let id = envelope.savedDraftID {
      do {
        let currentSaved = try manager.claimSavedDraft(id: id, claim: claim)
        if let savedBaseline = envelope.savedDraftBaseline,
           currentSaved.matchesSavedBaseline(savedBaseline) {
          restoredSavedID = id
          baseline = currentSaved
          detachedReason = nil
          restoredDraft = restoredDraft.adoptingSyncedInteractionDefaults(from: currentSaved)
        } else {
          manager.releaseSavedDraft(id: id, claim: claim)
          recoveryIssue = String(
            localized: "The saved draft changed in another window. Your recovered content is a separate draft.",
            comment: "Notice when a recovered draft diverges from a saved draft modified in another window"
          )
          detachedReason = String(
            localized: "Kept separately because the original draft changed.",
            comment: "Banner shown when a draft edited concurrently was kept as a separate local copy"
          )
        }
      } catch {
        manager.releaseSavedDraft(id: id, claim: claim)
        recoveryIssue = String(
          localized: "The original saved draft cannot be edited here. Your recovered content is a separate draft.",
          comment: "Notice when a recovered draft cannot reattach to its original saved draft"
        )
        detachedReason = String(
          localized: "Kept separately because the original draft was no longer available.",
          comment: "Banner shown when a draft recovered from a closed session could not reattach to a deleted or unavailable original draft"
        )
      }
    } else if let detachedReason {
      recoveryIssue = detachedReason
    }
    install(
      draft: restoredDraft, savedID: restoredSavedID, claim: claim,
      minimized: true, baseline: baseline,
      initialSavedDraft: restoredSavedID == nil ? nil : (envelope.initialSavedDraft ?? baseline),
      detachedSavedRowReason: detachedReason
    )
    do { try persistCurrentRecovery() }
    catch {
      Logger(subsystem: "blue.catbird", category: "SceneComposerEditingSession")
        .error("Failed to persist restored recovery draft: \(error.localizedDescription, privacy: .public)")
      recoveryIssue = UserFacingError.message(
        for: error,
        action: String(localized: "restore your draft", comment: "Action phrase when persisting a recovered draft fails")
      )
    }
    lastIssue = recoveryIssue
  }

  private static func emptyDraft() -> PostComposerDraft {
    PostComposerDraft(
      postText: "", mediaItems: [], videoItem: nil, selectedGif: nil,
      selectedLanguages: [], selectedLabels: [], outlineTags: [],
      threadEntries: [], isThreadMode: false, currentThreadIndex: 0,
      parentPostURI: nil, quotedPostURI: nil
    )
  }
}

extension PostComposerDraft {
  /// A reply reference alone is context, rather than authored draft content.
  var isEmptyReply: Bool {
    (parentPostURI != nil || threadEntries.contains { $0.parentPostURI != nil })
      && !hasMeaningfulContent
  }

  var hasMeaningfulContent: Bool {
    if poll != nil || !postText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return true }
    if !mediaItems.isEmpty || videoItem != nil || selectedGif != nil || pendingAudioURLString != nil { return true }
    if quotedPostURI != nil || !outlineTags.isEmpty || !selectedLabels.isEmpty { return true }
    return threadEntries.contains { entry in
      if !entry.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return true }
      if !entry.mediaItems.isEmpty || entry.videoItem != nil || entry.selectedGif != nil { return true }
      if entry.topic != nil || entry.quotedPostURI != nil || !entry.hashtags.isEmpty { return true }
      return entry.selectedEmbedURL != nil || !entry.urlsKeptForEmbed.isEmpty
    }
  }

  var hasRecoverableContent: Bool {
    hasMeaningfulContent
  }

  /// Returns true when this saved draft matches `baseline`, or differs only by
  /// Bluesky interaction defaults populated during initial draft sync upload
  /// (`DraftSyncService.create`) for a draft that had not yet captured them.
  func matchesSavedBaseline(_ baseline: PostComposerDraft) -> Bool {
    if self == baseline { return true }
    guard baseline.hasDraftInteractionSettings != true,
          baseline.draftThreadgateAllow == nil,
          baseline.draftPostgateEmbeddingRules == nil,
          hasDraftInteractionSettings == true else {
      return false
    }
    var normalized = self
    normalized.draftThreadgateAllow = nil
    normalized.draftPostgateEmbeddingRules = nil
    normalized.hasDraftInteractionSettings = baseline.hasDraftInteractionSettings
    return normalized == baseline
  }

  /// Carries over interaction defaults populated during initial draft sync upload
  /// when this local copy has not yet captured interaction settings of its own.
  func adoptingSyncedInteractionDefaults(from saved: PostComposerDraft) -> PostComposerDraft {
    guard hasDraftInteractionSettings != true,
          draftThreadgateAllow == nil,
          draftPostgateEmbeddingRules == nil,
          saved.hasDraftInteractionSettings == true else {
      return self
    }
    var updated = self
    updated.draftThreadgateAllow = saved.draftThreadgateAllow
    updated.draftPostgateEmbeddingRules = saved.draftPostgateEmbeddingRules
    updated.hasDraftInteractionSettings = true
    return updated
  }
}

extension SceneComposerEditingSession {
  private struct PendingOutboxEdit {
    let revision: UInt64
    var sceneClosed = false
  }

  // An account switch can recreate the session before its predecessor finishes writing.
  private static var pendingOutboxEdits: [UUID: PendingOutboxEdit] = [:]

  func beginOutboxEdit(
    draft: PostComposerDraft, removeFromOutbox: @MainActor () async -> Bool,
    restorePaused: @MainActor () async -> Bool
  ) async throws -> ComposerDraftClaim? {
    let claim = try beginNew(draft: draft)
    guard let staged = snapshot() else { throw ComposerEditingError.staleClaim }
    Self.pendingOutboxEdits[claim.token] = PendingOutboxEdit(revision: staged.revision)
    let removed = await removeFromOutbox()
    let pending = Self.pendingOutboxEdits.removeValue(forKey: claim.token)
    if pending?.sceneClosed == true {
      do {
        if removed, try archiveRecovery(staged) == nil { throw ComposerEditingError.persistenceUnavailable }
        removeRecovery(ownedBy: claim)
      } catch {
        // A newer composition can already own this scene's recovery slot.
        // Restore the original without making it eligible for automatic publication.
        if await restorePaused() { removeRecovery(ownedBy: claim) }
        throw error
      }
    } else if !removed, owns(claim), revision == staged.revision {
      finish(snapshot: staged)
    }
    return removed ? claim : nil
  }
}

extension SceneComposerEditingSession: DraftMediaReferenceHolder {
  var heldDraftMediaURLStrings: [String] {
    (currentDraft?.referencedFileURLStrings ?? [])
      + (savedDraftBaseline?.referencedFileURLStrings ?? [])
      + (initialSavedDraft?.referencedFileURLStrings ?? [])
  }
}
