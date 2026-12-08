//
//  DraftPersistence.swift
//  Catbird
//
//  Account-scoped saved draft persistence and durable sync metadata.
//

import Foundation
import SwiftData
import OSLog

/// Draft editing and synchronization share one context so an in-flight save
/// cannot overwrite a newer sync baseline or deletion tombstone. Legacy import
/// and explicit physical removal retain their existing database actor path.
@MainActor
final class DraftPersistence {
    private let logger = Logger(subsystem: "blue.catbird", category: "DraftPersistence")
    private let modelContainer: ModelContainer
    
    /// Actor for background database operations, constructed off-main so SwiftData's
    /// `DefaultSerialModelExecutor` never pins to the main thread.
    private var cachedDatabaseActor: DatabaseModelActor?

    private func resolvedDatabaseActor() async -> DatabaseModelActor {
        if let existing = cachedDatabaseActor {
            return existing
        }
        let container = modelContainer
        let actor = await Task.detached(priority: .userInitiated) {
            DatabaseModelActor(modelContainer: container)
        }.value
        cachedDatabaseActor = actor
        return actor
    }
    
    init(modelContext: ModelContext) {
        // Extract the container from the context to create our own actor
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
    }
    
    func fetchDraftsAsync(for accountDID: String) async throws -> [DraftPost] {
        logger.debug("📥 fetchDrafts (async) - Account: \(accountDID)")
        return try fetchDrafts(for: accountDID)
    }
    
    func deleteDraft(id: UUID) async throws {
        logger.info("🗑️ deleteDraft (async) - ID: \(id.uuidString)")
        let databaseActor = await resolvedDatabaseActor()
        let referencedVideoURLs = try await databaseActor.deleteDraft(id: id)
        await removeOwnedCapturedVideos(referencedBy: referencedVideoURLs)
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
        let databaseActor = await resolvedDatabaseActor()
        try await databaseActor.migrateLegacyDraft(
            id: id,
            draft: draft,
            accountDID: accountDID,
            createdDate: createdDate,
            modifiedDate: modifiedDate
        )
    }
    
    // MARK: - Synchronous CRUD Operations (MainActor - for existing code compatibility)
    
    func saveDraft(_ draft: PostComposerDraft, accountDID: String) throws -> UUID {
        logger.info("💾 saveDraft (sync/MainActor) - Account: \(accountDID)")
        
        // Use main context for synchronous operations (backwards compatibility)
        let modelContext = modelContainer.mainContext
        let draftPost = try DraftPost.create(from: draft, accountDID: accountDID)
        modelContext.insert(draftPost)
        try modelContext.save()
        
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
        var stored: [Data] = []
        for model in try modelContainer.mainContext.fetch(FetchDescriptor<DraftPost>()) {
            guard let metadata = model.syncMetadata else {
                stored.append(model.draftData)
                continue
            }
            let fields = try JSONDecoder().decode(StoredSyncFields.self, from: metadata)
            if fields.deletedAt != nil && fields.pendingCreate == nil { continue }
            stored.append(model.draftData)
            // The local baseline is plain JSON inside these bytes, so searching them covers it.
            stored.append(metadata)
            stored += [fields.baselineRemote, fields.pendingCreate].compactMap { $0 }
        }
        return stored
    }

    /// The DraftSyncState fields draft photo cleanup needs: the tombstone date, and the two
    /// snapshots whose bytes are base64 inside the stored JSON, so a search of the raw metadata
    /// cannot see file names in them. Decoding only these keeps one row whose local baseline no
    /// longer decodes as a PostComposerDraft from turning the cleanup off.
    private struct StoredSyncFields: Decodable {
        var baselineRemote: Data?
        var pendingCreate: Data?
        var deletedAt: Date?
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
