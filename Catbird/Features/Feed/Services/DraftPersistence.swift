//
//  DraftPersistence.swift
//  Catbird
//
//  Account-scoped saved draft persistence and durable sync metadata.
//

import Foundation
import SwiftData
import OSLog

/// Draft editing, synchronization, legacy import, and physical removal share one
/// context (`modelContainer.mainContext`) so an in-flight save cannot overwrite
/// a newer sync baseline or deletion tombstone.
@MainActor
final class DraftPersistence {
    private let logger = Logger(subsystem: "blue.catbird", category: "DraftPersistence")
    let modelContainer: ModelContainer
    
    init(modelContext: ModelContext) {
        self.modelContainer = modelContext.container
        logger.info("DraftPersistence initialized with the shared draft context")
    }
    
    init(modelContainer: ModelContainer) {
        self.modelContainer = modelContainer
        logger.info("🗄️ DraftPersistence initialized with ModelContainer")
    }
    
    // MARK: - Async CRUD compatibility
    
    func saveDraftAsync(_ draft: PostComposerDraft, accountDID: String) async throws -> UUID {
        logger.info("💾 saveDraft (async) - Account: \(accountDID)")
        return try saveDraft(draft, accountDID: accountDID)
    }
    
    func updateDraft(id: UUID, draft: PostComposerDraft, accountDID: String) async throws {
        logger.info("♻️ updateDraft (async) - ID: \(id.uuidString)")
        guard let model = try fetchDraftModel(id: id), model.accountDID == accountDID,
              try syncState(for: model).deletedAt == nil else { throw DraftError.draftNotFound }
        try model.apply(draft)
        model.touch()
        try modelContainer.mainContext.save()
        LiveDraftMediaReferences.recordMutation()
    }
    
    func fetchDraftsAsync(for accountDID: String) async throws -> [DraftPost] {
        logger.debug("📥 fetchDrafts (async) - Account: \(accountDID)")
        return try fetchDrafts(for: accountDID)
    }
    
    func deleteDraft(id: UUID) async throws {
        logger.info("🗑️ deleteDraft (async) - ID: \(id.uuidString)")
        guard let draft = try fetchDraftModel(id: id) else {
            throw DraftError.draftNotFound
        }

        // Decode references while the row still exists, but do not hand them
        // to file cleanup until the database deletion has committed.
        let persistedDraft = try draft.decodeDraft()
        let mediaItems = persistedDraft.mediaItems
            + persistedDraft.threadEntries.flatMap(\.mediaItems)
        let videoItems = [persistedDraft.videoItem]
            + persistedDraft.threadEntries.map(\.videoItem)
        let referencedVideoURLs = Set(
            mediaItems.compactMap(\.rawVideoURLString)
                + videoItems.compactMap { $0?.rawVideoURLString }
        )

        let modelContext = modelContainer.mainContext
        modelContext.delete(draft)
        try modelContext.save()
        LiveDraftMediaReferences.recordMutation()
        logger.info("✅ Deleted draft \(id.uuidString)")
        await removeOwnedCapturedVideos(referencedBy: Array(referencedVideoURLs))
    }
    
    func countDrafts(for accountDID: String) async throws -> Int {
        return try fetchDrafts(for: accountDID).count
    }
    
    func migrateLegacyDraft(
        id: UUID,
        draft: PostComposerDraft,
        accountDID: String,
        createdDate: Date,
        modifiedDate: Date
    ) async throws {
        logger.info("🔄 migrateLegacyDraft (async) - ID: \(id.uuidString)")
        let draftPost = try DraftPost.create(from: draft, accountDID: accountDID, id: id)
        draftPost.createdDate = createdDate
        draftPost.modifiedDate = modifiedDate

        let modelContext = modelContainer.mainContext
        modelContext.insert(draftPost)
        try modelContext.save()
        LiveDraftMediaReferences.recordMutation()
        logger.info("✅ Migrated legacy draft \(id.uuidString)")
    }
    
    // MARK: - Synchronous CRUD Operations (MainActor - for existing code compatibility)
    
    func saveDraft(_ draft: PostComposerDraft, accountDID: String) throws -> UUID {
        logger.info("💾 saveDraft (sync/MainActor) - Account: \(accountDID)")
        
        // Use main context for synchronous operations (backwards compatibility)
        let modelContext = modelContainer.mainContext
        let draftPost = try DraftPost.create(from: draft, accountDID: accountDID)
        modelContext.insert(draftPost)
        try modelContext.save()
        LiveDraftMediaReferences.recordMutation()
        
        logger.info("✅ Saved draft \(draftPost.id.uuidString)")
        return draftPost.id
    }
    
    func fetchDrafts(for accountDID: String) throws -> [DraftPost] {
        logger.debug("📥 fetchDrafts (sync/MainActor) - Account: \(accountDID)")

        let modelContext = modelContainer.mainContext
        let predicate = #Predicate<DraftPost> { $0.accountDID == accountDID }
        var descriptor = FetchDescriptor(predicate: predicate)
        descriptor.sortBy = [SortDescriptor(\.modifiedDate, order: .reverse)]

        return try modelContext.fetch(descriptor).filter { (try? syncState(for: $0))?.deletedAt == nil }
    }

    // MARK: - Remote Sync Support (MainActor, main context)

    /// Fetch a single draft model by local ID
    func fetchDraftModel(id: UUID) throws -> DraftPost? {
        let modelContext = modelContainer.mainContext
        let predicate = #Predicate<DraftPost> { $0.id == id }
        return try modelContext.fetch(FetchDescriptor(predicate: predicate)).first
    }

    func allDrafts(for accountDID: String) throws -> [DraftPost] {
        let predicate = #Predicate<DraftPost> { $0.accountDID == accountDID }
        return try modelContainer.mainContext.fetch(FetchDescriptor(predicate: predicate))
    }

    private static let syncMetadataDecoder = JSONDecoder()
    private static let syncMetadataEncoder = JSONEncoder()

    func syncState(for model: DraftPost) throws -> DraftSyncState {
        guard let data = model.syncMetadata else { return DraftSyncState() }
        return try Self.syncMetadataDecoder.decode(DraftSyncState.self, from: data)
    }

    func saveSyncState(_ state: DraftSyncState, for model: DraftPost) throws {
        model.syncMetadata = try Self.syncMetadataEncoder.encode(state)
        try modelContainer.mainContext.save()
        LiveDraftMediaReferences.recordMutation()
    }

    /// Keep deletion intent in the same durable row as its remote identity. A
    /// failed request or an app restart cannot re-import a deleted draft.
    func markDeleted(id: UUID, accountDID: String) throws {
        guard let model = try fetchDraftModel(id: id), model.accountDID == accountDID else {
            throw DraftError.draftNotFound
        }
        var state = try syncState(for: model)
        state.deletedAt = Date()
        try saveSyncState(state, for: model)
    }

    /// The stored bytes of every live saved-draft row of every account, recovery copies
    /// included, plus the remote snapshots base64-encoded inside their sync metadata. Draft photo
    /// cleanup searches them for file names; a row it cannot read throws, which cancels the
    /// cleanup.
    ///
    /// A tombstoned row names nothing: nothing shows, restores or re-imports it, and its row is
    /// never removed, so counting it would keep its photos forever. One whose Bluesky create is
    /// still unconfirmed (`pendingCreate`) still names its files, because the next sync can
    /// resolve it to a server draft. An "undo delete" or "Recently Deleted" for drafts would have
    /// to count tombstones again for as long as it can bring one back.
    func storedMediaReferenceData() throws -> [Data] {
        try Self.extractStoredMediaReferenceData(
            from: try modelContainer.mainContext.fetch(FetchDescriptor<DraftPost>()),
            decoder: Self.syncMetadataDecoder
        )
    }

    /// Flushes any uncommitted `mainContext` edits so a background `@ModelActor` sees the latest
    /// state.
    ///
    /// No-op when `mainContext` has no pending changes.
    func flushPendingMainContextChangesIfNeeded() throws {
        if modelContainer.mainContext.hasChanges {
            try modelContainer.mainContext.save()
        }
    }

    nonisolated static func extractStoredMediaReferenceData(
        from models: [DraftPost],
        decoder: JSONDecoder
    ) throws -> [Data] {
        var stored: [Data] = []
        stored.reserveCapacity(models.count)
        for model in models {
            guard let metadata = model.syncMetadata else {
                stored.append(model.draftData)
                continue
            }
            let fields = try decoder.decode(StoredDraftSyncFields.self, from: metadata)
            if fields.deletedAt != nil && fields.pendingCreate == nil { continue }
            stored.append(model.draftData)
            // The local baseline is plain JSON inside these bytes, so searching them covers it.
            stored.append(metadata)
            stored += [fields.baselineRemote, fields.pendingCreate].compactMap { $0 }
        }
        return stored
    }

    /// False in safe mode, where drafts live in an in-memory store and the rows that name draft
    /// photos are not all present.
    var isBackedByDurableStore: Bool {
        !modelContainer.configurations.contains(where: \.isStoredInMemoryOnly)
    }

    @discardableResult
    func preserveRecoveryCopy(of model: DraftPost, reason: String) throws -> UUID {
        let copy = try DraftPost.create(from: model.decodeDraft(), accountDID: model.accountDID)
        copy.createdDate = model.createdDate
        copy.modifiedDate = model.modifiedDate
        copy.remoteMediaDeviceName = model.remoteMediaDeviceName
        var state = try syncState(for: model)
        state.recoveryReason = reason
        state.pendingCreate = nil
        state.deletedAt = nil
        copy.syncMetadata = try JSONEncoder().encode(state)
        modelContainer.mainContext.insert(copy)
        try modelContainer.mainContext.save()
        LiveDraftMediaReferences.recordMutation()
        return copy.id
    }

    /// Materialize a remote-only draft locally with its remote identity attached
    @discardableResult
    func insertRemoteDraft(
        _ draft: PostComposerDraft,
        accountDID: String,
        remoteId: String,
        createdDate: Date,
        modifiedDate: Date,
        syncedAt: Date,
        remoteMediaDeviceName: String? = nil
    ) throws -> UUID {
        let modelContext = modelContainer.mainContext
        let model = try DraftPost.create(from: draft, accountDID: accountDID)
        model.remoteId = remoteId
        model.createdDate = createdDate
        model.modifiedDate = modifiedDate
        model.lastSyncedAt = syncedAt
        model.remoteMediaDeviceName = remoteMediaDeviceName
        modelContext.insert(model)
        try modelContext.save()
        LiveDraftMediaReferences.recordMutation()
        logger.info("⬇️ Materialized remote draft \(remoteId) as local \(model.id.uuidString)")
        return model.id
    }

    /// Remove only capture files owned by Catbird, and only after the saved
    /// draft row deletion has succeeded.
    private func removeOwnedCapturedVideos(referencedBy rawURLs: [String]) async {
        guard let store = try? CapturedVideoStore.applicationStore() else {
            logger.warning("Could not open captured-video storage for post-delete cleanup")
            return
        }

        for rawURL in rawURLs {
            guard let url = URL(string: rawURL), store.owns(url) else { continue }
            do {
                try await store.removeVideoIfOwned(url)
                logger.debug("Removed captured video after saved-draft deletion: \(url.lastPathComponent)")
            } catch {
                logger.error("Failed post-delete captured-video cleanup: \(error.localizedDescription)")
            }
        }
    }
}

// MARK: - Background Reference Reader

/// The DraftSyncState fields draft photo cleanup needs: the tombstone date, and the two
/// snapshots whose bytes are base64 inside the stored JSON, so a search of the raw metadata
/// cannot see file names in them.
///
/// Decoding only these keeps one row whose local baseline no longer decodes as a
/// PostComposerDraft from turning the cleanup off.
private struct StoredDraftSyncFields: Decodable, Sendable {
    var baselineRemote: Data?
    var pendingCreate: Data?
    var deletedAt: Date?
}

/// Background SwiftData actor that reads `DraftPost` rows off `@MainActor` using its own
/// `ModelContext` via `DefaultSerialModelExecutor`, backed by the shared `ModelContainer`.
@ModelActor
actor DraftMediaReferenceModelActor {
    private let syncFieldsDecoder = JSONDecoder()

    func storedMediaReferenceData() throws -> [Data] {
        let models = try modelContext.fetch(FetchDescriptor<DraftPost>())
        return try DraftPersistence.extractStoredMediaReferenceData(
            from: models,
            decoder: syncFieldsDecoder
        )
    }
}

// MARK: - Errors

enum DraftError: LocalizedError {
  case draftNotFound
  case noModelContext
  
  var errorDescription: String? {
    switch self {
    case .draftNotFound:
      return String(localized: "Draft not found", comment: "Error when a saved post draft cannot be found")
    case .noModelContext:
      return String(localized: "Model context not available", comment: "Error when local database storage is unavailable for drafts")
    }
  }
}
