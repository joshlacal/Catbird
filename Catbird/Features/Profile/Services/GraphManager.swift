import Foundation
import OSLog
import Petrel
import SwiftUI

// MARK: - Relationship Types

public struct ActorRelationshipState: Sendable, Equatable, Hashable {
    public let following: Bool
    public let muted: Bool
    public let blocking: Bool

    public init(following: Bool, muted: Bool, blocking: Bool) {
        self.following = following
        self.muted = muted
        self.blocking = blocking
    }
}

struct RelationshipInfo: Sendable, Codable {
    let did: DID
    let following: Bool
    let followedBy: Bool
    let blocked: Bool
    let followUri: ATProtocolURI?
    let blockUri: ATProtocolURI?

    init(
        did: DID,
        following: Bool,
        followedBy: Bool,
        blocked: Bool,
        followUri: ATProtocolURI? = nil,
        blockUri: ATProtocolURI? = nil
    ) {
        self.did = did
        self.following = following
        self.followedBy = followedBy
        self.blocked = blocked
        self.followUri = followUri
        self.blockUri = blockUri
    }
}

enum RelationshipError: Error {
    case clientNotConfigured
    case invalidResponse
    case networkError(Error)
}

// MARK: - Relationship Cache

actor RelationshipCache {
    private struct CacheEntry {
        let info: RelationshipInfo
        let timestamp: Date
    }
    
    private var cache: [String: CacheEntry] = [:]
    private let ttl: TimeInterval
    
    init(ttl: TimeInterval = 60.0) {
        self.ttl = ttl
    }
    
    func get(actor: DID, target: DID) -> RelationshipInfo? {
        let key = cacheKey(actor: actor, target: target)
        guard let entry = cache[key] else { return nil }
        if Date().timeIntervalSince(entry.timestamp) > ttl {
            cache.removeValue(forKey: key)
            return nil
        }
        return entry.info
    }
    
    func set(actor: DID, target: DID, info: RelationshipInfo) {
        let key = cacheKey(actor: actor, target: target)
        cache[key] = CacheEntry(info: info, timestamp: Date())
    }
    
    func remove(actor: DID, target: DID) {
        let key = cacheKey(actor: actor, target: target)
        cache.removeValue(forKey: key)
    }
    
    func removeAll(target: DID) {
        let targetSuffix = "-\(target.didString())"
        cache = cache.filter { !$0.key.hasSuffix(targetSuffix) }
    }
    
    func removeAll() {
        cache.removeAll()
    }
    
    private func cacheKey(actor: DID, target: DID) -> String {
        return "\(actor.didString())-\(target.didString())"
    }
}

enum GraphError: Error, LocalizedError, HTTPStatusCarrying {
  case clientNotInitialized
  case invalidResponse
  case serverError(statusCode: Int)
  case recordNotFound
  case networkError(Error)
  case unknown(Error)

  var httpStatusCode: Int {
    switch self {
    case .serverError(let statusCode):
      return statusCode
    case .clientNotInitialized, .invalidResponse, .recordNotFound, .networkError, .unknown:
      return 0
    }
  }

  var errorDescription: String? {
    switch self {
    case .clientNotInitialized:
      return String(
        localized: "ATProto client not initialized",
        comment: "Error message when the AT Protocol client is not ready for a social graph action."
      )
    case .invalidResponse:
      return String(
        localized: "Invalid response from server",
        comment: "Error message when the server returns an unexpected response for a social graph request."
      )
    case .serverError(let statusCode):
      return "Server returned HTTP status \(statusCode)"
    case .recordNotFound:
      return String(
        localized: "Social graph record not found",
        comment: "Error message when a follow or block record cannot be found for a social graph action."
      )
    case .networkError(let error):
      return UserFacingError.message(
        for: error,
        action: String(localized: "complete this action", comment: "Action phrase for social graph network error.")
      )
        ?? String(
          localized: "Couldn’t complete this action. Check your connection and try again.",
          comment: "Fallback error message when a network failure occurs during a social graph action."
      )
    case .unknown(let error):
      return UserFacingError.message(
        for: error,
        action: String(localized: "complete this action", comment: "Action phrase for unexpected social graph failure.")
      )
        ?? String(
          localized: "Something went wrong. Try again.",
          comment: "Fallback error message for an unexpected social graph failure."
      )
    }
  }
}

/// Manages social graph interactions like following, muting, and blocking users
@Observable
final class GraphManager {
  private let logger = Logger(subsystem: "blue.catbird", category: "GraphManager")
  private var atProtoClient: ATProtoClient?

  // Cache of operations in progress to prevent duplicate requests
  private var inProgressFollowOperations: Set<String> = []
  private var inProgressBlockOperations: Set<String> = []
  private var inProgressMuteOperations: Set<String> = []

  // Cache of user relationships
  @MainActor private(set) var followingCache: [String: ATProtocolURI] = [:]
  @MainActor private(set) var muteCache: Set<String> = []
  @MainActor private(set) var blockCache: Set<String> = []
  /// Live in-memory thread mute overrides keyed by thread root URI string so all visible posts
  /// sharing a thread root reflect mute/unmute actions immediately without waiting for a reload.
  @MainActor private(set) var threadMuteOverrides: [String: Bool] = [:]

  // Last update timestamps for caches
  @MainActor private var lastFollowingUpdate: Date?
  @MainActor private var lastMutesUpdate: Date?
  @MainActor private var lastBlocksUpdate: Date?

  // Cache expiration time (30 minutes)
  private let cacheExpirationTime: TimeInterval = 1800

  // In-flight coalesced refresh tasks and generation fences
  @ObservationIgnored @MainActor private var activeMuteRefreshTask: Task<Set<String>, Error>?
  @ObservationIgnored @MainActor private var activeBlockRefreshTask: Task<Set<String>, Error>?
  @ObservationIgnored @MainActor private var muteCacheGeneration: UInt64 = 0
  @ObservationIgnored @MainActor private var blockCacheGeneration: UInt64 = 0
  @ObservationIgnored @MainActor private var pendingMuteAdditions: Set<String> = []
  @ObservationIgnored @MainActor private var pendingMuteRemovals: Set<String> = []
  @ObservationIgnored @MainActor private var pendingBlockAdditions: Set<String> = []
  @ObservationIgnored @MainActor private var pendingBlockRemovals: Set<String> = []

  /// Single page returned by paginated DID list endpoints (`getMutes`, `getBlocks`).
  struct PaginatedDIDPage: Sendable, Equatable {
    let dids: [String]
    let cursor: String?
  }

  /// Injectable clock for TTL evaluation (defaults to `Date.init`).
  @ObservationIgnored @MainActor var nowProvider: @Sendable () -> Date = Date.init

  /// Optional test seams for paginated mute and block fetches.
  @ObservationIgnored @MainActor var fetchMutesPageOverride:
    (@Sendable (_ cursor: String?) async throws -> PaginatedDIDPage)?
  @ObservationIgnored @MainActor var fetchBlocksPageOverride:
    (@Sendable (_ cursor: String?) async throws -> PaginatedDIDPage)?
  
  // Cache invalidation strategies
  enum CacheInvalidationReason {
    case userInitiated      // User manually refreshed
    case dataStale         // Data is older than expiration time
    case errorOccurred     // Network or API error
    case relationshipChanged // Follow/block/mute state changed
    case accountSwitched   // Different account logged in
  }

  /// Told about every successful mute or unmute of an account or thread, before the call returns,
  /// so a timed mute's end date is cleared when the subject is muted or unmuted some other way.
  @ObservationIgnored var muteStateDidChange: (@MainActor (TimedMute.Kind, String) -> Void)?

  /// Optional test seams for thread mute/unmute network calls.
  @ObservationIgnored var muteThreadOverride: (@MainActor (ATProtocolURI) async throws -> Bool)?
  @ObservationIgnored var unmuteThreadOverride: (@MainActor (ATProtocolURI) async throws -> Bool)?

  /// Optional test seams returning raw HTTP response tuples so unit tests can exercise
  /// GraphManager's status-code validation, record-not-found handling, and duplicate-tap
  /// deduplication without live network I/O.
  @ObservationIgnored var createFollowRecordOverride: (@Sendable (String) async throws -> (Int, ATProtocolURI?))?
  @ObservationIgnored var deleteFollowRecordOverride: (@Sendable (ATProtocolURI) async throws -> Int)?
  @ObservationIgnored var fetchProfileViewerOverride:
    (@Sendable (String) async throws -> (Int, following: ATProtocolURI?, blocking: ATProtocolURI?))?
  @ObservationIgnored var deleteBlockRecordOverride: (@Sendable (ATProtocolURI) async throws -> Int)?

  /// Returns the live in-memory mute override for `rootURI`, or `nil` if not mutated this session.
  @MainActor
  func threadMuteOverride(for rootURI: String) -> Bool? {
    threadMuteOverrides[rootURI]
  }

  /// Sets or clears the live in-memory mute override for `rootURI`.
  @MainActor
  func setThreadMuteOverride(_ muted: Bool?, for rootURI: String) {
    if let muted {
      threadMuteOverrides[rootURI] = muted
    } else {
      threadMuteOverrides.removeValue(forKey: rootURI)
    }
  }

  init(atProtoClient: ATProtoClient?) {
    self.atProtoClient = atProtoClient
  }

  // MARK: - Cache Invalidation
  
  /// Comprehensive cache invalidation with reason tracking
  @MainActor
  func invalidateCache(for reason: CacheInvalidationReason, cacheTypes: CacheType...) {
    logger.info("Invalidating cache for reason: \(String(describing: reason))")
    
    let typesToInvalidate = cacheTypes.isEmpty ? CacheType.allCases : cacheTypes
    
    for cacheType in typesToInvalidate {
      switch cacheType {
      case .following:
        followingCache.removeAll()
        lastFollowingUpdate = nil
        
      case .mutes:
        muteCacheGeneration &+= 1
        activeMuteRefreshTask?.cancel()
        activeMuteRefreshTask = nil
        pendingMuteAdditions.removeAll()
        pendingMuteRemovals.removeAll()
        muteCache.removeAll()
        threadMuteOverrides.removeAll()
        lastMutesUpdate = nil

      case .blocks:
        blockCacheGeneration &+= 1
        activeBlockRefreshTask?.cancel()
        activeBlockRefreshTask = nil
        pendingBlockAdditions.removeAll()
        pendingBlockRemovals.removeAll()
        blockCache.removeAll()
        lastBlocksUpdate = nil

      case .all:
        cancelInFlightCacheRefreshes()
        followingCache.removeAll()
        muteCache.removeAll()
        blockCache.removeAll()
        threadMuteOverrides.removeAll()
        lastFollowingUpdate = nil
        lastMutesUpdate = nil
        lastBlocksUpdate = nil
      }
    }
    Task {
      await relationshipCache.removeAll()
    }
    
    // Log cache state for debugging
    logger.debug("Cache invalidated. Remaining items - Following: \(self.followingCache.count), Mutes: \(self.muteCache.count), Blocks: \(self.blockCache.count)")
  }
  
  /// Smart cache invalidation that considers staleness and errors
  @MainActor
  private func shouldInvalidateCache(for cacheType: CacheType) -> Bool {
    let lastUpdate: Date?
    
    switch cacheType {
    case .following:
      lastUpdate = lastFollowingUpdate
    case .mutes:
      lastUpdate = lastMutesUpdate
    case .blocks:
      lastUpdate = lastBlocksUpdate
    case .all:
      return true // Always invalidate when requesting all
    }
    
    guard let lastUpdate = lastUpdate else {
      return true // No data cached, need to fetch
    }
    
    let timeSinceUpdate = nowProvider().timeIntervalSince(lastUpdate)
    return timeSinceUpdate >= cacheExpirationTime
  }

  /// Cancels any in-flight mute or block cache refresh tasks and advances generation fences
  /// so stale pagination responses cannot overwrite caches after account switch or sign-out.
  @MainActor
  func cancelInFlightCacheRefreshes() {
    muteCacheGeneration &+= 1
    blockCacheGeneration &+= 1
    activeMuteRefreshTask?.cancel()
    activeMuteRefreshTask = nil
    activeBlockRefreshTask?.cancel()
    activeBlockRefreshTask = nil
    pendingMuteAdditions.removeAll()
    pendingMuteRemovals.removeAll()
    pendingBlockAdditions.removeAll()
    pendingBlockRemovals.removeAll()
  }

  /// Hydrates mute and block caches lazily when their TTL has expired.
  /// Errors are logged and swallowed while preserving any last-known-good cached values.
  func hydrateMuteAndBlockCachesIfNeeded(force: Bool = false) async {
    async let mutes: Void = {
      do {
        _ = try await self.refreshMuteCache(force: force)
      } catch is CancellationError {
        return
      } catch {
        self.logger.error("Background mute cache hydration failed: \(error.localizedDescription)")
      }
    }()
    async let blocks: Void = {
      do {
        _ = try await self.refreshBlockCache(force: force)
      } catch is CancellationError {
        return
      } catch {
        self.logger.error("Background block cache hydration failed: \(error.localizedDescription)")
      }
    }()
    _ = await (mutes, blocks)
  }

  /// Enum for specifying which caches to invalidate
  enum CacheType: CaseIterable {
    case following
    case mutes
    case blocks
    case all
  }

  /// Force refresh all caches (user-initiated)
  func refreshAllCaches() async throws {
    await MainActor.run {
      invalidateCache(for: .userInitiated, cacheTypes: .following)
    }

    // Fetch fresh data while preserving last-known-good mute and block caches on error
    async let following = refreshFollowingCache()
    async let mutes = refreshMuteCache(force: true)
    async let blocks = refreshBlockCache(force: true)

    // Wait for all to complete
    _ = try await (following, mutes, blocks)
  }

  /// Updates the ATProtoClient reference
  func updateClient(_ client: ATProtoClient?) {
    self.atProtoClient = client

    // Clear caches and cancel stale refreshes when client changes
    Task { @MainActor in
      cancelInFlightCacheRefreshes()
      followingCache.removeAll()
      muteCache.removeAll()
      blockCache.removeAll()
      threadMuteOverrides.removeAll()
      lastFollowingUpdate = nil
      lastMutesUpdate = nil
      lastBlocksUpdate = nil
    }
    Task {
      await relationshipCache.removeAll()
    }
  }

  // MARK: - Following Methods

  /// Follows a user by their DID.
  /// - Parameter did: The decentralized identifier of the user to follow.
  /// - Returns: `true` if the follow succeeded, or `false` if a follow/unfollow for `did` is already in progress.
  /// - Throws: `GraphError` on missing client, non-2xx HTTP status, or invalid server response.
  func follow(did: String) async throws -> Bool {
    // Avoid duplicate follow operations for the same DID
    guard !inProgressFollowOperations.contains(did) else {
      logger.debug("Follow operation already in progress for \(did)")
      return false
    }

    // Ensure client exists (unless overridden in tests)
    if createFollowRecordOverride == nil && atProtoClient == nil {
      logger.error("ATProtoClient is nil, cannot follow user")
      throw GraphError.clientNotInitialized
    }

    inProgressFollowOperations.insert(did)
    defer { inProgressFollowOperations.remove(did) }

    logger.debug("Following user: \(did)")

    do {
      let responseCode: Int
      let responseURI: ATProtocolURI?

      if let override = createFollowRecordOverride {
        (responseCode, responseURI) = try await override(did)
      } else {
        guard let client = atProtoClient else {
          throw GraphError.clientNotInitialized
        }
        // Create the follow record
        let userDID = try await client.getDid()

        // Convert string to DID type
        let subjectDID = try DID(didString: did)

        let follow = AppBskyGraphFollow(
          subject: subjectDID,
          createdAt: ATProtocolDate(date: Date()), via: nil
        )

        // Wrap the follow in a value container
        let record = ATProtocolUnknown.record(follow)

        // Create the record
        let input = ComAtprotoRepoCreateRecord.Input(
          repo: try ATIdentifier(string: userDID),
          collection: AppBskyGraphFollow.typeNSID,
          record: record
        )

        let (code, response) = try await client.com.atproto.repo.createRecord(input: input)
        responseCode = code
        responseURI = response?.uri
      }

      guard (200..<300).contains(responseCode) else {
        logger.error("Failed to follow user: \(did) with response code \(responseCode)")
        throw GraphError.serverError(statusCode: responseCode)
      }

      guard let responseURI else {
        logger.error("Failed to follow user: \(did) — missing record URI in response")
        throw GraphError.invalidResponse
      }

      // Update cache with new relationship
      await updateFollowingCache(did: did, uri: responseURI)

      if let targetDid = try? DID(didString: did) {
        await relationshipCache.removeAll(target: targetDid)
      }

      logger.debug("Successfully followed user: \(did)")
      return true
    } catch {
      logger.error("Error following user: \(error.localizedDescription)")
      throw error
    }
  }

  /// Unfollows a user by their `viewer.following` record URI.
  /// - Parameter followingUri: The URI of the follow record to delete.
  /// - Throws: `GraphError` or `GraphManagerError` on missing client, invalid URI, or non-2xx HTTP status.
  func unfollowByUri(followingUri: ATProtocolURI) async throws {
    // Ensure client exists (unless overridden in tests)
    if deleteFollowRecordOverride == nil && atProtoClient == nil {
      logger.error("ATProtoClient is nil, cannot unfollow user")
      throw GraphError.clientNotInitialized
    }

    // Parse the URI to get required components
    // URI format: at://did:plc:abc123/app.bsky.graph.follow/rkey

    let repoString = followingUri.authority
    guard let rkey = followingUri.recordKey else {
      throw GraphManagerError.invalidFollowUri
    }

    do {
      let responseCode: Int
      if let override = deleteFollowRecordOverride {
        responseCode = try await override(followingUri)
      } else {
        guard let client = atProtoClient else {
          throw GraphError.clientNotInitialized
        }
        let input = ComAtprotoRepoDeleteRecord.Input(
          repo: try ATIdentifier(string: repoString),
          collection: AppBskyGraphFollow.typeNSID,
          rkey: try RecordKey(keyString: rkey)
        )

        let (code, _) = try await client.com.atproto.repo.deleteRecord(input: input)
        responseCode = code
      }

      guard (200..<300).contains(responseCode) else {
        logger.error("Failed to unfollow user with response code \(responseCode)")
        throw GraphError.serverError(statusCode: responseCode)
      }

      // Remove from cache
      await removeFromFollowingCache(uri: followingUri)
      await relationshipCache.removeAll()

      logger.debug("Successfully unfollowed user using URI")
    } catch {
      logger.error("Error unfollowing user: \(error.localizedDescription)")
      throw error
    }
  }
  /// Batched follow operation using `com.atproto.repo.applyWrites` in groups of ≤50.
  /// - Parameter dids: Array of user DIDs to follow.
  /// - Returns: Dictionary mapping successfully followed DIDs to their follow record URIs.
  @discardableResult
  func followAll(dids: [String]) async throws -> [String: ATProtocolURI] {
    guard !dids.isEmpty else { return [:] }
    guard let client = atProtoClient else {
      logger.error("ATProtoClient is nil, cannot follow users")
      throw GraphError.clientNotInitialized
    }

    let userDID = try await client.getDid()
    let repoIdentifier = try ATIdentifier(string: userDID)
    let followCollection = AppBskyGraphFollow.typeNSID

    // Filter out self and deduplicate while preserving order
    var seen = Set<String>()
    var uniqueDIDs: [String] = []
    for did in dids where !did.isEmpty && did != userDID {
      if seen.insert(did).inserted {
        uniqueDIDs.append(did)
      }
    }

    var followedMap: [String: ATProtocolURI] = [:]

    for chunk in uniqueDIDs.chunked(into: 50) {
      var writes: [ComAtprotoRepoApplyWrites.InputWritesUnion] = []
      var validChunkDIDs: [String] = []

      for did in chunk {
        guard let subjectDID = try? DID(didString: did) else { continue }
        let follow = AppBskyGraphFollow(
          subject: subjectDID,
          createdAt: ATProtocolDate(date: Date()),
          via: nil
        )
        let create = ComAtprotoRepoApplyWrites.Create(
          collection: followCollection,
          rkey: nil,
          value: .record(follow)
        )
        writes.append(.comAtprotoRepoApplyWritesCreate(create))
        validChunkDIDs.append(did)
      }

      guard !writes.isEmpty else { continue }

      let input = ComAtprotoRepoApplyWrites.Input(
        repo: repoIdentifier,
        validate: nil,
        writes: writes
      )

      let (responseCode, output) = try await client.com.atproto.repo.applyWrites(input: input)

      guard responseCode >= 200 && responseCode < 300 else {
        logger.error("Failed to batch follow users with response code \(responseCode)")
        continue
      }

      if let results = output?.results {
        for (index, result) in results.enumerated() {
          guard index < validChunkDIDs.count else { break }
          let did = validChunkDIDs[index]
          if case let .comAtprotoRepoApplyWritesCreateResult(createResult) = result {
            let uri = createResult.uri
            followedMap[did] = uri
            await updateFollowingCache(did: did, uri: uri)
            if let targetDid = try? DID(didString: did) {
              await relationshipCache.removeAll(target: targetDid)
            }
          }
        }
      } else {
        for did in validChunkDIDs {
          if let targetDid = try? DID(didString: did) {
            await relationshipCache.removeAll(target: targetDid)
          }
        }
      }
    }

    if !followedMap.isEmpty {
      NotificationCenter.default.post(name: NSNotification.Name("UserGraphChanged"), object: nil)
    }

    return followedMap
  }

  /// Unfollows a user by their DID — looks up the follow record first when not cached.
  /// - Parameter did: The decentralized identifier of the user to unfollow.
  /// - Returns: `true` if the unfollow succeeded, or `false` if a follow/unfollow for `did` is already in progress.
  /// - Throws: `GraphError` on missing client, non-2xx HTTP status, or missing follow record.
  func unfollow(did: String) async throws -> Bool {
    // Avoid duplicate unfollow operations for the same DID
    guard !inProgressFollowOperations.contains(did) else {
      logger.debug("Unfollow operation already in progress for \(did)")
      return false
    }

    // Ensure client exists (unless overridden in tests)
    if fetchProfileViewerOverride == nil && deleteFollowRecordOverride == nil && atProtoClient == nil {
      logger.error("ATProtoClient is nil, cannot unfollow user")
      throw GraphError.clientNotInitialized
    }

    inProgressFollowOperations.insert(did)
    defer { inProgressFollowOperations.remove(did) }

    logger.debug("Unfollowing user: \(did)")

    // Check cache first
    if let followingUri = await followingCache[did] {
      try await unfollowByUri(followingUri: followingUri)
      return true
    }

    do {
      let profileCode: Int
      let followingUri: ATProtocolURI?

      if let override = fetchProfileViewerOverride {
        let result = try await override(did)
        profileCode = result.0
        followingUri = result.following
      } else {
        guard let client = atProtoClient else {
          throw GraphError.clientNotInitialized
        }
        // First, get the user's profile to get the follow record URI
        let params = AppBskyActorGetProfile.Parameters(actor: try ATIdentifier(string: did))
        let (code, profile) = try await client.app.bsky.actor.getProfile(input: params)
        profileCode = code
        followingUri = profile?.viewer?.following
      }

      guard (200..<300).contains(profileCode) else {
        logger.error("Failed to get profile for \(did) with response code \(profileCode)")
        throw GraphError.serverError(statusCode: profileCode)
      }

      guard let followingUri else {
        logger.error("Failed to get follow record for \(did)")
        throw GraphError.recordNotFound
      }

      // Now unfollow using the record URI
      try await unfollowByUri(followingUri: followingUri)
      return true
    } catch {
      if let targetDid = try? DID(didString: did) {
        await relationshipCache.removeAll(target: targetDid)
      }
      logger.error("Error unfollowing user: \(error.localizedDescription)")
      throw error
    }
  }

  /// Fetches fresh relationship state directly from the server, bypassing caches.
  /// - Parameter did: The DID of the target user.
  /// - Returns: Fresh ActorRelationshipState (following, muted, blocking).
  /// - Throws: GraphError if client is not configured, response is invalid/non-2xx, or on network failure.
  func freshRelationshipState(did: String) async throws -> ActorRelationshipState {
    guard let client = atProtoClient else {
      logger.error("ATProtoClient is nil, cannot fetch fresh relationship state")
      throw GraphError.clientNotInitialized
    }

    let params = AppBskyActorGetProfile.Parameters(actor: try ATIdentifier(string: did))
    let (code, profile) = try await client.app.bsky.actor.getProfile(input: params)

    guard (200...299).contains(code), let profile else {
      logger.error("Failed to fetch fresh profile for \(did): HTTP status \(code)")
      throw GraphError.invalidResponse
    }

    let followingUri = profile.viewer?.following
    let isFollowing = followingUri != nil
    let isMuted = profile.viewer?.muted ?? false
    let isBlocking = profile.viewer?.blocking != nil

    if let followingUri {
      await updateFollowingCache(did: did, uri: followingUri)
    } else {
      _ = await MainActor.run { followingCache.removeValue(forKey: did) }
    }
    if isMuted {
      await addToMuteCache(did: did)
    } else {
      await removeFromMuteCache(did: did)
    }
    if isBlocking {
      await addToBlockCache(did: did)
    } else {
      await removeFromBlockCache(did: did)
    }

    return ActorRelationshipState(
      following: isFollowing,
      muted: isMuted,
      blocking: isBlocking
    )
  }

  /// Checks if the current user is following a specific user
  /// - Parameter did: The DID of the user to check
  /// - Returns: True if following, false otherwise
  func isFollowing(did: String) async -> Bool {
    guard !did.isEmpty else { return false }

    // Check cache first if it's not expired
    if await isCacheValid(lastUpdate: lastFollowingUpdate) {
      return await followingCache.keys.contains(did)
    }

    // Ensure client exists
    guard let client = atProtoClient else {
      logger.error("ATProtoClient is nil, cannot check following status")
      return false
    }

    do {
      guard let userDID = try? await client.getDid(),
            let actorDid = try? DID(didString: userDID),
            let targetDid = try? DID(didString: did) else {
        return false
      }

      let info = try await getRelationship(actor: actorDid, target: targetDid)
      if info.following, let uri = info.followUri {
        await updateFollowingCache(did: did, uri: uri)
      }
      return info.following
    } catch {
      logger.error("Error checking follow status: \(error.localizedDescription)")
      return false
    }
  }

  /// Gets a count of followers for a specific user
  /// - Parameter did: The DID of the user
  /// - Returns: The number of followers or nil if unable to retrieve
  func getFollowersCount(did: String) async -> Int? {
    guard !did.isEmpty else { return nil }

    // Ensure client exists
    guard let client = atProtoClient else {
      logger.error("ATProtoClient is nil, cannot get followers count")
      return nil
    }

    do {
      // Get the profile details which includes follower count
      let params = AppBskyActorGetProfile.Parameters(actor: try ATIdentifier(string: did))
      let (_, response) = try await client.app.bsky.actor.getProfile(input: params)

      // The detailed profile has the follower count
      return response?.followersCount
    } catch {
      logger.error("Error getting followers count: \(error.localizedDescription)")
      return nil
    }
  }

  // MARK: - Block Methods

  /// Blocks a user by their DID
  /// - Parameter did: The decentralized identifier of the user to block
  /// - Returns: A boolean indicating success or failure
  @discardableResult
  func block(did: String) async throws -> Bool {
    // Avoid duplicate block operations for the same DID
    guard !inProgressBlockOperations.contains(did) else {
      logger.debug("Block operation already in progress for \(did)")
      return false
    }

    // Ensure client exists
    guard let client = atProtoClient else {
      logger.error("ATProtoClient is nil, cannot block user")
      throw GraphError.clientNotInitialized
    }

    inProgressBlockOperations.insert(did)
    defer { inProgressBlockOperations.remove(did) }

    logger.debug("Blocking user: \(did)")

    do {
      // Create the block record
      let userDID = try await client.getDid()
      let block = AppBskyGraphBlock(
        subject: try DID(didString: did),
        createdAt: ATProtocolDate(date: Date())
      )

      // Wrap the block in a value container
      let record = ATProtocolUnknown.record(block)

      // Create the record
      let input = ComAtprotoRepoCreateRecord.Input(
        repo: try ATIdentifier(string: userDID),
        collection: AppBskyGraphBlock.typeNSID,
        record: record
      )

      let (responseCode, _) = try await client.com.atproto.repo.createRecord(input: input)

      guard responseCode >= 200 && responseCode < 300 else {
        logger.error("Failed to block user: \(did) with response code \(responseCode)")
        return false
      }

      // Update the block cache
      await addToBlockCache(did: did)
      if let targetDid = try? DID(didString: did) {
        await relationshipCache.removeAll(target: targetDid)
      }
      
      // Notify that graph has changed
      NotificationCenter.default.post(name: NSNotification.Name("UserGraphChanged"), object: nil)

      logger.debug("Successfully blocked user: \(did)")
      return true
    } catch {
      logger.error("Error blocking user: \(error.localizedDescription)")
      throw error
    }
  }

  /// Unblocks a user by their block record URI.
  /// - Parameter blockUri: The URI of the block record to delete.
  /// - Throws: `GraphError` or `GraphManagerError` on missing client, invalid URI, or non-2xx HTTP status.
  private func unblockByUri(blockUri: ATProtocolURI) async throws {
    // Ensure client exists (unless overridden in tests)
    if deleteBlockRecordOverride == nil && atProtoClient == nil {
      logger.error("ATProtoClient is nil, cannot unblock user")
      throw GraphError.clientNotInitialized
    }

    // Parse the URI to get required components
    // URI format: at://did:plc:abc123/app.bsky.graph.block/rkey
    let repoString = blockUri.authority
    guard let rkey = blockUri.recordKey else {
      throw GraphManagerError.invalidBlockUri
    }

    do {
      let responseCode: Int
      if let override = deleteBlockRecordOverride {
        responseCode = try await override(blockUri)
      } else {
        guard let client = atProtoClient else {
          throw GraphError.clientNotInitialized
        }
        let input = ComAtprotoRepoDeleteRecord.Input(
          repo: try ATIdentifier(string: repoString),
          collection: AppBskyGraphBlock.typeNSID,
          rkey: try RecordKey(keyString: rkey)
        )

        let (code, _) = try await client.com.atproto.repo.deleteRecord(input: input)
        responseCode = code
      }

      guard (200..<300).contains(responseCode) else {
        logger.error("Failed to unblock user with response code \(responseCode)")
        throw GraphError.serverError(statusCode: responseCode)
      }

      logger.debug("Successfully unblocked user using URI")
      await relationshipCache.removeAll()
    } catch {
      logger.error("Error unblocking user: \(error.localizedDescription)")
      throw error
    }
  }

  /// Unblocks a user by their DID — looks up the block record first.
  /// - Parameter did: The decentralized identifier of the user to unblock.
  /// - Returns: `true` if the unblock succeeded, or `false` if a block/unblock for `did` is already in progress.
  /// - Throws: `GraphError` on missing client, non-2xx HTTP status, or missing block record.
  func unblock(did: String) async throws -> Bool {
    // Avoid duplicate unblock operations for the same DID
    guard !inProgressBlockOperations.contains(did) else {
      logger.debug("Unblock operation already in progress for \(did)")
      return false
    }

    // Ensure client exists (unless overridden in tests)
    if fetchProfileViewerOverride == nil && atProtoClient == nil {
      logger.error("ATProtoClient is nil, cannot unblock user")
      throw GraphError.clientNotInitialized
    }

    inProgressBlockOperations.insert(did)
    defer { inProgressBlockOperations.remove(did) }

    logger.debug("Unblocking user: \(did)")

    do {
      let profileCode: Int
      let blockUri: ATProtocolURI?

      if let override = fetchProfileViewerOverride {
        let result = try await override(did)
        profileCode = result.0
        blockUri = result.blocking
      } else {
        guard let client = atProtoClient else {
          throw GraphError.clientNotInitialized
        }
        // Get the profile to get the block URI
        let params = AppBskyActorGetProfile.Parameters(actor: try ATIdentifier(string: did))
        let (code, profile) = try await client.app.bsky.actor.getProfile(input: params)
        profileCode = code
        blockUri = profile?.viewer?.blocking
      }

      guard (200..<300).contains(profileCode) else {
        logger.error("Failed to get profile for \(did) with response code \(profileCode)")
        throw GraphError.serverError(statusCode: profileCode)
      }

      guard let blockUri else {
        logger.error("Failed to get block record for \(did)")
        throw GraphError.recordNotFound
      }

      try await unblockByUri(blockUri: blockUri)

      // Remove from block cache
      await removeFromBlockCache(did: did)

      if let targetDid = try? DID(didString: did) {
        await relationshipCache.removeAll(target: targetDid)
      }
      // Notify that graph has changed
      NotificationCenter.default.post(name: NSNotification.Name("UserGraphChanged"), object: nil)

      return true
    } catch {
      logger.error("Error unblocking user: \(error.localizedDescription)")
      throw error
    }
  }

  // MARK: - List Block Methods

  /// Blocks all accounts on a moderation list by creating an
  /// app.bsky.graph.listblock record. Server-side membership changes
  /// change which accounts are blocked over time.
  /// - Parameter listUri: The URI of the list to block
  /// - Returns: A boolean indicating success or failure
  @discardableResult
  func blockList(listUri: ATProtocolURI) async throws -> Bool {
    // Ensure client exists
    guard let client = atProtoClient else {
      logger.error("ATProtoClient is nil, cannot block list")
      throw GraphError.clientNotInitialized
    }

    logger.debug("Blocking list: \(listUri.uriString())")

    do {
      let userDID = try await client.getDid()
      let record = ATProtocolUnknown.record(
        AppBskyGraphListblock(subject: listUri, createdAt: ATProtocolDate(date: Date()))
      )

      let input = ComAtprotoRepoCreateRecord.Input(
        repo: try ATIdentifier(string: userDID),
        collection: AppBskyGraphListblock.typeNSID,
        record: record
      )

      let (responseCode, _) = try await client.com.atproto.repo.createRecord(input: input)

      guard responseCode >= 200 && responseCode < 300 else {
        logger.error("Failed to block list with response code \(responseCode)")
        return false
      }

      // Notify that graph has changed
      NotificationCenter.default.post(name: NSNotification.Name("UserGraphChanged"), object: nil)

      logger.debug("Successfully blocked list: \(listUri.uriString())")
      return true
    } catch {
      logger.error("Error blocking list: \(error.localizedDescription)")
      throw error
    }
  }

  /// Removes a list block by deleting the app.bsky.graph.listblock record
  /// (URI from list.viewer.blocked). Accounts blocked by direct records
  /// remain blocked.
  /// - Parameter listblockRecordUri: The URI of the listblock record to delete
  /// - Returns: A boolean indicating success or failure
  @discardableResult
  func unblockList(listblockRecordUri: ATProtocolURI) async throws -> Bool {
    // Ensure client exists
    guard let client = atProtoClient else {
      logger.error("ATProtoClient is nil, cannot unblock list")
      throw GraphError.clientNotInitialized
    }

    // Parse the URI to get required components
    // URI format: at://did:plc:abc123/app.bsky.graph.listblock/rkey
    let repoString = listblockRecordUri.authority
    guard let rkey = listblockRecordUri.recordKey else {
      throw GraphManagerError.invalidBlockUri
    }

    do {
      let input = ComAtprotoRepoDeleteRecord.Input(
        repo: try ATIdentifier(string: repoString),
        collection: AppBskyGraphListblock.typeNSID,
        rkey: try RecordKey(keyString: rkey)
      )

      let (responseCode, _) = try await client.com.atproto.repo.deleteRecord(input: input)

      guard responseCode >= 200 && responseCode < 300 else {
        logger.error("Failed to unblock list with response code \(responseCode)")
        return false
      }

      // Notify that graph has changed
      NotificationCenter.default.post(name: NSNotification.Name("UserGraphChanged"), object: nil)

      logger.debug("Successfully unblocked list using URI")
      return true
    } catch {
      logger.error("Error unblocking list: \(error.localizedDescription)")
      throw error
    }
  }

  /// Checks if the current user has blocked a specific user
  /// - Parameter did: The DID of the user to check
  /// - Returns: True if blocked, false otherwise
  func isBlocking(did: String) async -> Bool {
    guard !did.isEmpty else { return false }

    // Check cache first if it's not expired
    if await isCacheValid(lastUpdate: lastBlocksUpdate) {
      return await blockCache.contains(did)
    }

    // Ensure client exists
    guard let client = atProtoClient else {
      logger.error("ATProtoClient is nil, cannot check block status")
      return false
    }

    do {
      guard let userDID = try? await client.getDid(),
            let actorDid = try? DID(didString: userDID),
            let targetDid = try? DID(didString: did) else {
        return false
      }

      let info = try await getRelationship(actor: actorDid, target: targetDid)
      let isDirectlyBlocking = info.blockUri != nil
      if isDirectlyBlocking {
        await addToBlockCache(did: did)
      }
      return isDirectlyBlocking
    } catch {
      logger.error("Error checking block status: \(error.localizedDescription)")
      return false
    }
  }

  /// The full blocked list, or nil when it has not loaded for this account. An empty set means
  /// the account blocks nobody; `blockCache` alone cannot tell that apart from a failed load.
  @MainActor
  func loadedBlockList() async -> Set<String>? {
    if lastBlocksUpdate != nil { return blockCache }
    return try? await refreshBlockCache()
  }

  /// Refreshes the cached list of blocked users with TTL guarding and in-flight coalescing.
  /// - Parameter force: When `true`, bypasses the TTL guard and fetches fresh data from the server.
  /// - Returns: The list of blocked profile DIDs
  @discardableResult
  func refreshBlockCache(force: Bool = false) async throws -> Set<String> {
    let resolution = await startOrJoinBlockRefreshTask(force: force)
    if let cached = resolution.cached {
      return cached
    }
    guard let task = resolution.task else {
      return await blockCache
    }
    return try await task.value
  }

  @MainActor
  private func startOrJoinBlockRefreshTask(
    force: Bool
  ) -> (cached: Set<String>?, task: Task<Set<String>, Error>?) {
    if let existingTask = activeBlockRefreshTask {
      return (nil, existingTask)
    }

    if !force && isCacheValid(lastUpdate: lastBlocksUpdate) {
      return (blockCache, nil)
    }

    let generation = blockCacheGeneration
    let pageOverride = fetchBlocksPageOverride
    let client = atProtoClient
    let logger = self.logger
    pendingBlockAdditions.removeAll()
    pendingBlockRemovals.removeAll()

    let task = Task<Set<String>, Error> { @MainActor [weak self] in
      defer { self?.finishBlockRefreshTask(generation: generation) }
      let fetchPage = try Self.makeBlockPageFetcher(
        pageOverride: pageOverride,
        client: client,
        logger: logger
      )
      do {
        let collectedBlocks = try await Self.fetchAllDIDPages(fetchPage: fetchPage)
        guard let self, !Task.isCancelled, self.blockCacheGeneration == generation else {
          throw CancellationError()
        }
        return self.commitBlockRefresh(collectedBlocks)
      } catch is CancellationError {
        throw CancellationError()
      } catch {
        logger.error("Error fetching blocks: \(error.localizedDescription)")
        throw error
      }
    }

    activeBlockRefreshTask = task
    return (nil, task)
  }

  @MainActor
  private func finishBlockRefreshTask(generation: UInt64) {
    guard blockCacheGeneration == generation else { return }
    activeBlockRefreshTask = nil
    pendingBlockAdditions.removeAll()
    pendingBlockRemovals.removeAll()
  }

  @MainActor
  private func commitBlockRefresh(_ collectedBlocks: Set<String>) -> Set<String> {
    var mergedBlocks = collectedBlocks
    mergedBlocks.subtract(pendingBlockRemovals)
    mergedBlocks.formUnion(pendingBlockAdditions)
    pendingBlockAdditions.removeAll()
    pendingBlockRemovals.removeAll()
    blockCache = mergedBlocks
    lastBlocksUpdate = nowProvider()
    return mergedBlocks
  }

  private static func makeBlockPageFetcher(
    pageOverride: (@Sendable (String?) async throws -> PaginatedDIDPage)?,
    client: ATProtoClient?,
    logger: Logger
  ) throws -> @Sendable (String?) async throws -> PaginatedDIDPage {
    if let pageOverride {
      return pageOverride
    }
    guard let client else {
      logger.error("ATProtoClient is nil, cannot get blocks")
      throw GraphError.clientNotInitialized
    }
    return { cursor in
      let params = AppBskyGraphGetBlocks.Parameters(limit: 100, cursor: cursor)
      let (responseCode, response) = try await client.app.bsky.graph.getBlocks(input: params)
      guard responseCode == 200, let response = response else {
        logger.error("Failed to get blocks with response code \(responseCode)")
        throw GraphManagerError.failedToFetchBlocks
      }
      return PaginatedDIDPage(
        dids: response.blocks.map { $0.did.didString() },
        cursor: response.cursor
      )
    }
  }

  // MARK: - Mute Methods

  /// Mutes a user by their DID
  /// - Parameter did: The decentralized identifier of the user to mute
  /// - Returns: A boolean indicating success or failure
  @discardableResult
  func mute(did: String) async throws -> Bool {
    // Avoid duplicate mute operations for the same DID
    guard !inProgressMuteOperations.contains(did) else {
      logger.debug("Mute operation already in progress for \(did)")
      return false
    }

    // Ensure client exists
    guard let client = atProtoClient else {
      logger.error("ATProtoClient is nil, cannot mute user")
      throw GraphError.clientNotInitialized
    }

    inProgressMuteOperations.insert(did)
    defer { inProgressMuteOperations.remove(did) }

    logger.debug("Muting user: \(did)")

    do {
      let input = AppBskyGraphMuteActor.Input(actor: try ATIdentifier(string: did))

      let responseCode = try await client.app.bsky.graph.muteActor(input: input)

      guard responseCode >= 200 && responseCode < 300 else {
        logger.error("Failed to mute user: \(did) with response code \(responseCode)")
        return false
      }

      // Update mute cache
      await addToMuteCache(did: did)
      await muteStateDidChange?(.account, did)
      
      // Notify that graph has changed
      NotificationCenter.default.post(name: NSNotification.Name("UserGraphChanged"), object: nil)

      logger.debug("Successfully muted user: \(did)")
      return true
    } catch {
      logger.error("Error muting user: \(error.localizedDescription)")
      throw error
    }
  }

  /// Unmutes a user by their DID
  /// - Parameter did: The decentralized identifier of the user to unmute
  /// - Returns: A boolean indicating success or failure
  @discardableResult
  func unmute(did: String) async throws -> Bool {
    // Avoid duplicate unmute operations for the same DID
    guard !inProgressMuteOperations.contains(did) else {
      logger.debug("Unmute operation already in progress for \(did)")
      return false
    }

    // Ensure client exists
    guard let client = atProtoClient else {
      logger.error("ATProtoClient is nil, cannot unmute user")
      throw GraphError.clientNotInitialized
    }

    inProgressMuteOperations.insert(did)
    defer { inProgressMuteOperations.remove(did) }

    logger.debug("Unmuting user: \(did)")

    do {
      let input = AppBskyGraphUnmuteActor.Input(actor: try ATIdentifier(string: did))

      let responseCode = try await client.app.bsky.graph.unmuteActor(input: input)

      guard responseCode >= 200 && responseCode < 300 else {
        logger.error("Failed to unmute user: \(did) with response code \(responseCode)")
        return false
      }

      // Update mute cache
      await removeFromMuteCache(did: did)
      await muteStateDidChange?(.account, did)
      
      // Notify that graph has changed
      NotificationCenter.default.post(name: NSNotification.Name("UserGraphChanged"), object: nil)

      logger.debug("Successfully unmuted user: \(did)")
      return true
    } catch {
      logger.error("Error unmuting user: \(error.localizedDescription)")
      throw error
    }
  }

  /// Checks if the current user has muted a specific user
  /// - Parameter did: The DID of the user to check
  /// - Returns: True if muted, false otherwise
  func isMuting(did: String) async -> Bool {
    guard !did.isEmpty else { return false }

    // Check cache first if it's not expired
    if await isCacheValid(lastUpdate: lastMutesUpdate) {
      return await muteCache.contains(did)
    }

    // Ensure client exists
    guard let client = atProtoClient else {
      logger.error("ATProtoClient is nil, cannot check mute status")
      return false
    }

    // Try to refresh the cache first
    do {
      try await refreshMuteCache()  // Added try
      return await muteCache.contains(did)
    } catch {
      logger.error("Error refreshing mute cache: \(error.localizedDescription)")

      // Fall back to checking the profile
      do {
        let params = AppBskyActorGetProfile.Parameters(actor: try ATIdentifier(string: did))
        let (_, response) = try await client.app.bsky.actor.getProfile(input: params)

        let isMuted = response?.viewer?.muted ?? false
        if isMuted {
          await addToMuteCache(did: did)
        }

        return isMuted
      } catch {
        logger.error("Error checking mute status: \(error.localizedDescription)")
        return false
      }
    }
  }

  /// Refreshes the cached list of muted users with TTL guarding and in-flight coalescing.
  /// - Parameter force: When `true`, bypasses the TTL guard and fetches fresh data from the server.
  /// - Returns: The list of muted profile DIDs
  @discardableResult
  func refreshMuteCache(force: Bool = false) async throws -> Set<String> {
    let resolution = await startOrJoinMuteRefreshTask(force: force)
    if let cached = resolution.cached {
      return cached
    }
    guard let task = resolution.task else {
      return await muteCache
    }
    return try await task.value
  }

  @MainActor
  private func startOrJoinMuteRefreshTask(
    force: Bool
  ) -> (cached: Set<String>?, task: Task<Set<String>, Error>?) {
    if let existingTask = activeMuteRefreshTask {
      return (nil, existingTask)
    }

    if !force && isCacheValid(lastUpdate: lastMutesUpdate) {
      return (muteCache, nil)
    }

    let generation = muteCacheGeneration
    let pageOverride = fetchMutesPageOverride
    let client = atProtoClient
    let logger = self.logger
    pendingMuteAdditions.removeAll()
    pendingMuteRemovals.removeAll()

    let task = Task<Set<String>, Error> { @MainActor [weak self] in
      defer { self?.finishMuteRefreshTask(generation: generation) }
      let fetchPage = try Self.makeMutePageFetcher(
        pageOverride: pageOverride,
        client: client,
        logger: logger
      )
      do {
        let collectedMutes = try await Self.fetchAllDIDPages(fetchPage: fetchPage)
        guard let self, !Task.isCancelled, self.muteCacheGeneration == generation else {
          throw CancellationError()
        }
        return self.commitMuteRefresh(collectedMutes)
      } catch is CancellationError {
        throw CancellationError()
      } catch {
        logger.error("Error fetching mutes: \(error.localizedDescription)")
        throw error
      }
    }

    activeMuteRefreshTask = task
    return (nil, task)
  }

  @MainActor
  private func finishMuteRefreshTask(generation: UInt64) {
    guard muteCacheGeneration == generation else { return }
    activeMuteRefreshTask = nil
    pendingMuteAdditions.removeAll()
    pendingMuteRemovals.removeAll()
  }

  @MainActor
  private func commitMuteRefresh(_ collectedMutes: Set<String>) -> Set<String> {
    var mergedMutes = collectedMutes
    mergedMutes.subtract(pendingMuteRemovals)
    mergedMutes.formUnion(pendingMuteAdditions)
    pendingMuteAdditions.removeAll()
    pendingMuteRemovals.removeAll()
    muteCache = mergedMutes
    lastMutesUpdate = nowProvider()
    return mergedMutes
  }

  private static func makeMutePageFetcher(
    pageOverride: (@Sendable (String?) async throws -> PaginatedDIDPage)?,
    client: ATProtoClient?,
    logger: Logger
  ) throws -> @Sendable (String?) async throws -> PaginatedDIDPage {
    if let pageOverride {
      return pageOverride
    }
    guard let client else {
      logger.error("ATProtoClient is nil, cannot get mutes")
      throw GraphError.clientNotInitialized
    }
    return { cursor in
      let params = AppBskyGraphGetMutes.Parameters(limit: 100, cursor: cursor)
      let (responseCode, response) = try await client.app.bsky.graph.getMutes(input: params)
      guard responseCode == 200, let response = response else {
        logger.error("Failed to get mutes with response code \(responseCode)")
        throw GraphManagerError.failedToFetchMutes
      }
      return PaginatedDIDPage(
        dids: response.mutes.map { $0.did.didString() },
        cursor: response.cursor
      )
    }
  }

  private static func fetchAllDIDPages(
    fetchPage: @Sendable (String?) async throws -> PaginatedDIDPage
  ) async throws -> Set<String> {
    var collected = Set<String>()
    var cursor: String?

    repeat {
      try Task.checkCancellation()
      let page = try await fetchPage(cursor)
      for did in page.dids {
        collected.insert(did)
      }
      let nextCursor = page.cursor
      if nextCursor == cursor || nextCursor?.isEmpty == true {
        cursor = nil
      } else {
        cursor = nextCursor
      }
    } while cursor != nil

    return collected
  }

  // MARK: - Thread Muting

  /// Mutes a thread to prevent notifications
  /// - Parameter threadRootUri: The URI of the thread's root post
  /// - Returns: A boolean indicating success or failure
  @discardableResult
  func muteThread(threadRootUri: ATProtocolURI) async throws -> Bool {
    if let override = muteThreadOverride {
      let muted = try await override(threadRootUri)
      if muted {
        let rootURI = threadRootUri.uriString()
        await MainActor.run {
          threadMuteOverrides[rootURI] = true
        }
        await muteStateDidChange?(.thread, rootURI)
        NotificationCenter.default.post(name: NSNotification.Name("UserGraphChanged"), object: nil)
      }
      return muted
    }

    // Ensure client exists
    guard let client = atProtoClient else {
      logger.error("ATProtoClient is nil, cannot mute thread")
      throw GraphError.clientNotInitialized
    }

    logger.debug("Muting thread: \(threadRootUri)")

    do {
      let input = AppBskyGraphMuteThread.Input(root: threadRootUri)

      let responseCode = try await client.app.bsky.graph.muteThread(input: input)

      guard responseCode >= 200 && responseCode < 300 else {
        logger.error("Failed to mute thread with response code \(responseCode)")
        return false
      }

      let rootURI = threadRootUri.uriString()
      await MainActor.run {
        threadMuteOverrides[rootURI] = true
      }
      await muteStateDidChange?(.thread, rootURI)
      NotificationCenter.default.post(name: NSNotification.Name("UserGraphChanged"), object: nil)
      logger.debug("Successfully muted thread")
      return true
    } catch {
      logger.error("Error muting thread: \(error.localizedDescription)")
      throw error
    }
  }

  /// Unmutes a thread to re-enable notifications
  /// - Parameter threadRootUri: The URI of the thread's root post
  /// - Returns: A boolean indicating success or failure
  @discardableResult
  func unmuteThread(threadRootUri: ATProtocolURI) async throws -> Bool {
    if let override = unmuteThreadOverride {
      let unmuted = try await override(threadRootUri)
      if unmuted {
        let rootURI = threadRootUri.uriString()
        await MainActor.run {
          threadMuteOverrides[rootURI] = false
        }
        await muteStateDidChange?(.thread, rootURI)
        NotificationCenter.default.post(name: NSNotification.Name("UserGraphChanged"), object: nil)
      }
      return unmuted
    }

    // Ensure client exists
    guard let client = atProtoClient else {
      logger.error("ATProtoClient is nil, cannot unmute thread")
      throw GraphError.clientNotInitialized
    }

    logger.debug("Unmuting thread: \(threadRootUri)")

    do {
      let input = AppBskyGraphUnmuteThread.Input(root: threadRootUri)

      let responseCode = try await client.app.bsky.graph.unmuteThread(input: input)

      guard responseCode >= 200 && responseCode < 300 else {
        logger.error("Failed to unmute thread with response code \(responseCode)")
        return false
      }

      let rootURI = threadRootUri.uriString()
      await MainActor.run {
        threadMuteOverrides[rootURI] = false
      }
      await muteStateDidChange?(.thread, rootURI)
      NotificationCenter.default.post(name: NSNotification.Name("UserGraphChanged"), object: nil)
      logger.debug("Successfully unmuted thread")
      return true
    } catch {
      logger.error("Error unmuting thread: \(error.localizedDescription)")
      throw error
    }
  }

  // MARK: - Relationship Service Integration
  
  // Cache for detailed relationship info
  private let relationshipCache = RelationshipCache()
  
  /// Check if an actor is following a target
  /// - Parameters:
  ///   - actor: The DID of the actor
  ///   - target: The DID of the target
  /// - Returns: True if the actor is following the target
  /// - Throws: RelationshipError if the check fails
  func isFollowing(actor: DID, target: DID) async throws -> Bool {
    let info = try await getRelationship(actor: actor, target: target)
    return info.following
  }
  
  /// Get complete relationship information between the current user and a target
  /// - Parameter target: The DID of the target
  /// - Returns: RelationshipInfo containing the relationship details
  /// - Throws: RelationshipError if the fetch fails
  func getRelationship(target: DID) async throws -> RelationshipInfo {
    guard let client = atProtoClient else {
      throw RelationshipError.clientNotConfigured
    }
    let userDID = try await client.getDid()
    let actorDid = try DID(didString: userDID)
    return try await getRelationship(actor: actorDid, target: target)
  }

  /// Get complete relationship information between an actor and target
  /// - Parameters:
  ///   - actor: The DID of the actor
  ///   - target: The DID of the target
  /// - Returns: RelationshipInfo containing the relationship details
  /// - Throws: RelationshipError if the fetch fails
  func getRelationship(actor: DID, target: DID) async throws -> RelationshipInfo {
    // Check cache first
    if let cached = await relationshipCache.get(actor: actor, target: target) {
      return cached
    }
    
    // Fetch from API
    let info = try await fetchRelationship(actor: actor, target: target)
    
    // Cache the result
    await relationshipCache.set(actor: actor, target: target, info: info)
    
    return info
  }
  
  /// Batch check complete relationship info for multiple targets where the actor is the current user
  /// - Parameter targets: Array of target DIDs to check
  /// - Returns: Dictionary mapping each target DID to its RelationshipInfo
  /// - Throws: RelationshipError if the batch check fails
  func batchCheckRelationships(targets: [DID]) async throws -> [DID: RelationshipInfo] {
    guard let client = atProtoClient else {
      throw RelationshipError.clientNotConfigured
    }
    let userDID = try await client.getDid()
    let actorDid = try DID(didString: userDID)
    return try await batchCheckRelationships(actor: actorDid, targets: targets)
  }

  /// Batch check complete relationship info for multiple targets
  /// - Parameters:
  ///   - actor: The DID of the actor
  ///   - targets: Array of target DIDs to check
  /// - Returns: Dictionary mapping each target DID to its RelationshipInfo
  /// - Throws: RelationshipError if the batch check fails
  func batchCheckRelationships(actor: DID, targets: [DID]) async throws -> [DID: RelationshipInfo] {
    guard !targets.isEmpty else {
      return [:]
    }

    // Seed default false relationships for all requested targets (duplicates overwrite)
    var result: [DID: RelationshipInfo] = [:]
    for target in targets {
      result[target] = RelationshipInfo(did: target, following: false, followedBy: false, blocked: false)
    }
    var uncachedTargets: [DID] = []

    for target in targets {
      if let cached = await relationshipCache.get(actor: actor, target: target) {
        result[target] = cached
      } else {
        uncachedTargets.append(target)
      }
    }

    // Fetch uncached targets
    guard !uncachedTargets.isEmpty else {
      return result
    }

    let relationships = try await fetchRelationships(actor: actor, targets: uncachedTargets)

    // Cache and add to result (overwrites seeded defaults with recognized responses)
    for info in relationships {
      result[info.did] = info
      await relationshipCache.set(actor: actor, target: info.did, info: info)
    }

    return result
  }
  
  /// Invalidate cached relationship for a specific actor-target pair
  /// - Parameters:
  ///   - actor: The DID of the actor
  ///   - target: The DID of the target
  func invalidateRelationship(actor: DID, target: DID) async {
    await relationshipCache.remove(actor: actor, target: target)
  }
  
  private func fetchRelationship(actor: DID, target: DID) async throws -> RelationshipInfo {
    let relationships = try await fetchRelationships(actor: actor, targets: [target])
    
    guard let info = relationships.first else {
      return RelationshipInfo(did: target, following: false, followedBy: false, blocked: false)
    }
    
    return info
  }
  
  private func fetchRelationships(actor: DID, targets: [DID]) async throws -> [RelationshipInfo] {
    guard let client = atProtoClient else {
      throw RelationshipError.clientNotConfigured
    }

    guard !targets.isEmpty else { return [] }

    // Seed default false RelationshipInfo entries for all targets in this batch (duplicates overwrite)
    var resultsByDid: [DID: RelationshipInfo] = [:]
    for target in targets {
      resultsByDid[target] = RelationshipInfo(did: target, following: false, followedBy: false, blocked: false)
    }

    // Chunk targets into batches of at most 30 (API limit)
    let chunkSize = 30
    let chunks = stride(from: 0, to: targets.count, by: chunkSize).map {
      Array(targets[$0..<min($0 + chunkSize, targets.count)])
    }

    for chunk in chunks {
      let parameters = AppBskyGraphGetRelationships.Parameters(
        actor: .did(actor),
        others: chunk.map { .did($0) }
      )

      let (responseCode, output) = try await client.app.bsky.graph.getRelationships(input: parameters)

      guard (200...299).contains(responseCode), let output = output else {
        throw RelationshipError.invalidResponse
      }

      for relationshipUnion in output.relationships {
        switch relationshipUnion {
        case .appBskyGraphDefsRelationship(let relationship):
          let isFollowing = relationship.following != nil
          let isFollowedBy = relationship.followedBy != nil
          let isBlocking = relationship.blocking != nil || relationship.blockingByList != nil
          let info = RelationshipInfo(
            did: relationship.did,
            following: isFollowing,
            followedBy: isFollowedBy,
            blocked: isBlocking,
            followUri: relationship.following,
            blockUri: relationship.blocking
          )
          resultsByDid[relationship.did] = info

        case .appBskyGraphDefsNotFoundActor(let notFound):
          let targetDid: DID?
          switch notFound.actor {
          case .did(let did):
            targetDid = did
          case .handle:
            targetDid = try? DID(didString: notFound.actor.description)
          }
          if let targetDid {
            let info = RelationshipInfo(
              did: targetDid,
              following: false,
              followedBy: false,
              blocked: false
            )
            resultsByDid[targetDid] = info
          }

        case .unexpected:
          continue
        }
      }
    }

    return targets.compactMap { resultsByDid[$0] }
  }
  // MARK: - Following Cache Management

  /// Refreshes the list of users the current user is following
  /// - Returns: A dictionary mapping DIDs to their follow record URIs
  @discardableResult
  func refreshFollowingCache() async throws -> [String: ATProtocolURI] {
    // Ensure client exists
    guard let client = atProtoClient else {
      logger.error("ATProtoClient is nil, cannot get following")
      throw GraphError.clientNotInitialized
    }

    var allFollowing: [String: ATProtocolURI] = [:]
    var cursor: String?

    do {
      let userDID = try await client.getDid()
      repeat {
        let params = AppBskyGraphGetFollows.Parameters(actor: try ATIdentifier(string: userDID), limit: 100, cursor: cursor)
        let (responseCode, response) = try await client.app.bsky.graph.getFollows(input: params)

        guard responseCode == 200, let response = response else {
          logger.error("Failed to get following with response code \(responseCode)")
          throw GraphManagerError.failedToFetchFollowing
        }

        // Extract DIDs and URIs from the response
        for profile in response.follows {
          //                    if let did = profile.did, let viewerState = profile.viewer, let following = viewerState.following {
            allFollowing[profile.did.didString()] = profile.viewer?.following
          //                    }
        }

        cursor = response.cursor
      } while cursor != nil

      let following = allFollowing
      // Update the cache
      await MainActor.run {
        followingCache = following
        lastFollowingUpdate = Date()
      }

      return allFollowing
    } catch {
      logger.error("Error refreshing following: \(error.localizedDescription)")
      throw error
    }
  }

  // MARK: - Cache Utility Methods

  /// Checks if a cache is still valid based on its last update time
  /// - Parameter lastUpdate: The timestamp of the last cache update
  /// - Returns: True if the cache is still valid, false if it needs refresh
  @MainActor
  private func isCacheValid(lastUpdate: Date?) -> Bool {
    guard let lastUpdate = lastUpdate else {
      return false
    }

    return nowProvider().timeIntervalSince(lastUpdate) < cacheExpirationTime
  }

  /// Updates the following cache with a new entry
  /// - Parameters:
  ///   - did: The DID of the user
  ///   - uri: The URI of the follow record
  @MainActor
  private func updateFollowingCache(did: String, uri: ATProtocolURI) {
    followingCache[did] = uri
    if lastFollowingUpdate == nil {
      lastFollowingUpdate = Date()
    }
  }

  /// Removes an entry from the following cache by URI
  /// - Parameter uri: The URI of the follow record to remove
  @MainActor
  private func removeFromFollowingCache(uri: ATProtocolURI) {
    // Find the DID with this URI
    if let did = followingCache.first(where: { $0.value == uri })?.key {
      followingCache.removeValue(forKey: did)
    }
  }

  /// Adds a DID to the block cache
  /// - Parameter did: The DID to add to the block cache
  @MainActor
  func addToBlockCache(did: String) {
    blockCache.insert(did)
    if activeBlockRefreshTask != nil {
      pendingBlockRemovals.remove(did)
      pendingBlockAdditions.insert(did)
    }
  }

  /// Removes a DID from the block cache
  /// - Parameter did: The DID to remove from the block cache
  @MainActor
  func removeFromBlockCache(did: String) {
    blockCache.remove(did)
    if activeBlockRefreshTask != nil {
      pendingBlockAdditions.remove(did)
      pendingBlockRemovals.insert(did)
    }
  }

  /// Adds a DID to the mute cache
  /// - Parameter did: The DID to add to the mute cache
  @MainActor
  func addToMuteCache(did: String) {
    muteCache.insert(did)
    if activeMuteRefreshTask != nil {
      pendingMuteRemovals.remove(did)
      pendingMuteAdditions.insert(did)
    }
  }

  /// Removes a DID from the mute cache
  /// - Parameter did: The DID to remove from the mute cache
  @MainActor
  func removeFromMuteCache(did: String) {
    muteCache.remove(did)
    if activeMuteRefreshTask != nil {
      pendingMuteAdditions.remove(did)
      pendingMuteRemovals.insert(did)
    }
  }

  /// Invalidates the following cache
  @MainActor
  private func invalidateFollowingCache() {
    lastFollowingUpdate = nil
  }

  /// Invalidates the block cache
  @MainActor
  private func invalidateBlockCache() {
    lastBlocksUpdate = nil
  }

  /// Invalidates the mute cache
  @MainActor
  private func invalidateMuteCache() {
    lastMutesUpdate = nil
  }

  enum GraphManagerError: Error {
    case invalidFollowUri
    case invalidBlockUri
    case failedToFetchBlocks
    case failedToFetchMutes
    case failedToFetchFollowing
    case noDID
  }
}

// Extension for AppState to access GraphManager
// Removed performFollow and performUnfollow as they are defined in AppState directly
extension AppState {
  // performFollow and performUnfollow removed - already exist in AppState

  /// Checks if the current user is following a user
  func isFollowing(did: String) async -> Bool {
    await graphManager.isFollowing(did: did)
  }

  /// Batch check complete relationships for multiple target DIDs
  func batchCheckRelationships(targets: [DID]) async throws -> [DID: RelationshipInfo] {
    try await graphManager.batchCheckRelationships(targets: targets)
  }

  /// Gets complete relationship between current user and target DID
  func getRelationship(target: DID) async throws -> RelationshipInfo {
    try await graphManager.getRelationship(target: target)
  }

  /// Gets the followers count for a user
  func getFollowersCount(did: String) async -> Int? {
    await graphManager.getFollowersCount(did: did)
  }

  /// Blocks a user by their DID
  @discardableResult
  func block(did: String) async throws -> Bool {
    try await graphManager.block(did: did)
  }

  /// Unblocks a user by their DID
  func unblock(did: String) async throws -> Bool {
    try await graphManager.unblock(did: did)
  }

  /// Blocks all accounts on a moderation list
  @discardableResult
  func blockList(listUri: ATProtocolURI) async throws -> Bool {
    try await graphManager.blockList(listUri: listUri)
  }

  /// Removes a list block
  @discardableResult
  func unblockList(listblockRecordUri: ATProtocolURI) async throws -> Bool {
    try await graphManager.unblockList(listblockRecordUri: listblockRecordUri)
  }

  /// Checks if the current user is blocking a user
  func isBlocking(did: String) async -> Bool {
    await graphManager.isBlocking(did: did)
  }

  /// Mutes a user by their DID
  @discardableResult
  func mute(did: String) async throws -> Bool {
    try await graphManager.mute(did: did)
  }

  /// Unmutes a user by their DID
  @discardableResult
  func unmute(did: String) async throws -> Bool {
    try await graphManager.unmute(did: did)
  }

  /// Mutes a user. A mute with a length ends on its own when that time passes.
  @MainActor
  @discardableResult
  func mute(did: String, for duration: TimedMuteDuration) async throws -> Bool {
    let muted = try await graphManager.mute(did: did)
    if muted, let expiresAt = duration.expirationDate(from: Date()) {
      timedMuteManager.record(.account, subject: did, expiresAt: expiresAt)
    }
    return muted
  }

  /// Mutes a thread. A mute with a length ends on its own when that time passes; an indefinite
  /// mute is recorded in local per-account storage without touching Bluesky's NUX preference list.
  @MainActor
  @discardableResult
  func muteThread(threadRootUri: ATProtocolURI, for duration: TimedMuteDuration) async throws -> Bool {
    let muted = try await graphManager.muteThread(threadRootUri: threadRootUri)
    if muted {
      let rootURI = threadRootUri.uriString()
      if let expiresAt = duration.expirationDate(from: Date()) {
        mutedThreadsStore.remove(rootURI)
        timedMuteManager.record(.thread, subject: rootURI, expiresAt: expiresAt)
      } else {
        mutedThreadsStore.record(rootURI)
      }
    }
    return muted
  }

  /// Checks if the current user is muting a user
  func isMuting(did: String) async -> Bool {
    await graphManager.isMuting(did: did)
  }

  /// Mutes a thread to prevent notifications
  @MainActor
  @discardableResult
  func muteThread(threadRootUri: ATProtocolURI) async throws -> Bool {
    try await muteThread(threadRootUri: threadRootUri, for: .indefinite)
  }

  /// Unmutes a thread to re-enable notifications and clears any local timed or indefinite record.
  @MainActor
  @discardableResult
  func unmuteThread(threadRootUri: ATProtocolURI) async throws -> Bool {
    let unmuted = try await graphManager.unmuteThread(threadRootUri: threadRootUri)
    if unmuted {
      mutedThreadsStore.remove(threadRootUri.uriString())
    }
    return unmuted
  }
  /// Batched follow operation using `com.atproto.repo.applyWrites` in groups of ≤50.
  @discardableResult
  func followAll(dids: [String]) async throws -> [String: ATProtocolURI] {
    try await graphManager.followAll(dids: dids)
  }

  /// Refreshes cached social graph information
  func refreshSocialGraph() async {
    Task {
      try? await graphManager.refreshFollowingCache()
    }

    Task {
      try? await graphManager.refreshBlockCache()
    }

    Task {
      _ = try? await graphManager.refreshMuteCache()  // Added try?
    }
  }
}
private extension Array {
  func chunked(into size: Int) -> [[Element]] {
    stride(from: startIndex, to: endIndex, by: size).map {
      Array(self[$0..<Swift.min($0 + size, endIndex)])
    }
  }
}
