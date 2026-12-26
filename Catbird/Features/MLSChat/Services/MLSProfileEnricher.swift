import Foundation
import Petrel
import OSLog
import CatbirdMLSCore

/// Service for enriching MLS conversation participants with Bluesky profile data
actor MLSProfileEnricher {
  private let logger = Logger(subsystem: "blue.catbird", category: "MLSProfileEnricher")
  /// The signed-in account this enricher belongs to. Scopes every read and
  /// write of the shared profile cache, so one account never sees or keeps
  /// another account's chat contacts.
  private let accountDID: String
  private let profileCacheDatabase: ProfileCacheDatabase

  // Cache DID → Profile data (keyed by canonical DID without any device fragment)
  private var profileCache: [String: ProfileData] = [:]
  // Track when each profile was last fetched from the network
  private var profileFetchedAt: [String: Date] = [:]
  // Coalesce concurrent network fetches for the same canonical DID across actor suspension points
  private var inFlightTasks: [String: Task<Void, Never>] = [:]
  // Re-fetch profiles older than this interval, so a rename shows up in chat lists,
  // headers and notifications without relaunching the app.
  static let profileStaleInterval: TimeInterval = 900  // 15 minutes

  init(accountDID: String, profileCacheDatabase: ProfileCacheDatabase = .shared) {
    self.accountDID = accountDID
    self.profileCacheDatabase = profileCacheDatabase
  }

  nonisolated static func canonicalDID(_ did: String) -> String {
    if !did.utf8.contains(UInt8(ascii: "#")),
       let first = did.utf8.first, first > UInt8(ascii: " "),
       let last = did.utf8.last, last > UInt8(ascii: " ")
    {
      return did
    }
    let trimmed = did.trimmingCharacters(in: .whitespacesAndNewlines)
    return trimmed.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: true).first.map(String.init) ?? trimmed
  }

  // MARK: - Profile Data

  struct ProfileData: Sendable {
    let did: String
    let handle: String
    let displayName: String?
    let avatarURL: URL?
    let labels: [ComAtprotoLabelDefs.Label]

    init(from profile: AppBskyActorDefs.ProfileViewDetailed) {
      self.did = profile.did.didString()
      self.handle = profile.handle.description
      self.displayName = profile.displayName
      self.avatarURL = profile.avatar.flatMap { URL(string: $0.uriString()) }
      self.labels = profile.labels ?? []
    }

    init(
      did: String,
      handle: String,
      displayName: String?,
      avatarURL: URL?,
      labels: [ComAtprotoLabelDefs.Label] = []
    ) {
      self.did = did
      self.handle = handle
      self.displayName = displayName
      self.avatarURL = avatarURL
      self.labels = labels
    }

    /// Whether `newer` should replace `existing` in a view's copy of the profile: any
    /// change to the handle or display name, or a picture that is new or different.
    /// A copy without a picture never removes a picture already shown.
    static func shouldReplace(_ existing: ProfileData?, with newer: ProfileData) -> Bool {
      guard let existing else { return true }
      if existing.handle != newer.handle || existing.displayName != newer.displayName {
        return true
      }
      if let newAvatar = newer.avatarURL, newAvatar != existing.avatarURL {
        return true
      }
      if !newer.labels.isEmpty && newer.labels != existing.labels {
        return true
      }
      return false
    }
  }

  // MARK: - Public Methods

  /// Enrich conversation participants with profile data from Bluesky
  /// - Parameters:
  ///   - conversations: MLS conversations to enrich
  ///   - client: AT Protocol client for API calls
  func enrichConversations(_ conversations: [MLSConversationViewModel], using client: ATProtoClient) async {
    // Extract unique DIDs from all conversations
    let allDIDs = extractUniqueDIDs(from: conversations)

    // Filter to DIDs that are uncached or stale
    let now = Date()
    let didsToFetch = allDIDs.filter { did in
      guard profileCache[did] != nil else { return true }  // uncached
      guard let fetchedAt = profileFetchedAt[did] else { return true }  // no timestamp
      return now.timeIntervalSince(fetchedAt) > Self.profileStaleInterval  // stale
    }

    guard !didsToFetch.isEmpty else {
      logger.debug("All profiles cached and fresh, skipping fetch")
      return
    }

    logger.info("Fetching \(didsToFetch.count) profiles (uncached or stale)")

    // Batch fetch profiles in chunks of 25 (AT Protocol limit)
    await fetchProfilesInBatches(didsToFetch, using: client)
  }

  /// Get cached profile data for a DID
  /// - Parameter did: The DID to look up
  /// - Returns: Cached profile data if available
  func getCachedProfile(for did: String) -> ProfileData? {
    profileCache[Self.canonicalDID(did)]
  }

  /// Batch lookup of cached profiles for multiple DIDs
  /// Returns only entries that are already in the in-memory cache (no network calls)
  func getCachedProfiles(for dids: [String]) -> [String: ProfileData] {
    var result: [String: ProfileData] = [:]
    for did in dids {
      let canonical = Self.canonicalDID(did)
      if let profile = profileCache[canonical] {
        result[canonical] = profile
      }
    }
    return result
  }

  /// The canonical DIDs among `dids` whose profile is not cached or was fetched longer
  /// ago than `profileStaleInterval`. A profile filled from the persisted cache has no
  /// fetch time, so it counts as stale until the network confirms it.
  func didsNeedingRefresh(_ dids: [String], now: Date = Date()) -> [String] {
    var seen = Set<String>()
    var result: [String] = []
    for did in dids {
      let canonical = Self.canonicalDID(did)
      guard !canonical.isEmpty, seen.insert(canonical).inserted else { continue }
      guard profileCache[canonical] != nil, let fetchedAt = profileFetchedAt[canonical] else {
        result.append(canonical)
        continue
      }
      if now.timeIntervalSince(fetchedAt) > Self.profileStaleInterval {
        result.append(canonical)
      }
    }
    return result
  }

  /// Fetch the current profiles for `dids` from the network even when cached copies are
  /// still fresh, then return what is cached. Used when a conversation opens, so the
  /// people in it show their current names and pictures.
  func refreshProfiles(
    for dids: [String],
    using client: ATProtoClient,
    currentUserDID: String?
  ) async -> [String: ProfileData] {
    let requestedDIDs = Array(Set(dids))
    let canonicalByRequested = Dictionary(uniqueKeysWithValues: requestedDIDs.map { ($0, Self.canonicalDID($0)) })
    let canonicalDIDs = Array(Set(canonicalByRequested.values)).filter { !$0.isEmpty }
    if !canonicalDIDs.isEmpty {
      await fetchProfilesInBatches(canonicalDIDs, using: client, currentUserDID: currentUserDID)
      await fillUnresolvedFromPersistedCache(canonicalDIDs)
    }
    var resolved: [String: ProfileData] = [:]
    for requested in requestedDIDs {
      if let canonical = canonicalByRequested[requested], let profile = profileCache[canonical] {
        resolved[requested] = profile
      }
    }
    return resolved
  }

  /// Ensure profile data exists for the provided DIDs and return cached entries
  /// - Parameters:
  ///   - dids: The unique DIDs to resolve
  ///   - client: Authenticated AT Protocol client for fetching missing profiles
  /// - Returns: Mapping of DID → enriched profile info for the requested IDs
  func ensureProfiles(
    for dids: [String],
    using client: ATProtoClient
  ) async -> [String: ProfileData] {
    // Delegate to the new method without database persistence
    await ensureProfiles(for: dids, using: client, currentUserDID: nil)
  }
  
  /// Ensure profile data exists for the provided DIDs with database persistence
  ///
  /// This overload persists fetched profiles to the MLS member table in the database,
  /// enabling the Notification Service Extension to show rich notifications with
  /// sender names instead of "New Message".
  ///
  /// - Parameters:
  ///   - dids: The unique DIDs to resolve
  ///   - client: Authenticated AT Protocol client for fetching missing profiles
  ///   - currentUserDID: Current user's DID for scoping database updates (nil skips DB persistence)
  /// - Returns: Mapping of DID → enriched profile info for the requested IDs
  func ensureProfiles(
    for dids: [String],
    using client: ATProtoClient,
    currentUserDID: String?
  ) async -> [String: ProfileData] {
    let requestedDIDs = Array(Set(dids))
    let canonicalByRequested = Dictionary(uniqueKeysWithValues: requestedDIDs.map { ($0, Self.canonicalDID($0)) })
    let canonicalDIDs = Array(Set(canonicalByRequested.values))

    let now = Date()
    let staleOrMissing = canonicalDIDs.filter { did in
      guard profileCache[did] != nil else { return true }
      guard let fetchedAt = profileFetchedAt[did] else { return true }
      return now.timeIntervalSince(fetchedAt) > Self.profileStaleInterval
    }
    if !staleOrMissing.isEmpty {
      logger.info("Ensuring profiles for \(staleOrMissing.count) uncached/stale participants")
      await fetchProfilesInBatches(staleOrMissing, using: client, currentUserDID: currentUserDID)
      await fillUnresolvedFromPersistedCache(staleOrMissing)
    }

    var resolved: [String: ProfileData] = [:]
    for requested in requestedDIDs {
      if let canonical = canonicalByRequested[requested], let profile = profileCache[canonical] {
        resolved[requested] = profile
      }
    }
    return resolved
  }

  /// Seed the in-memory cache from database-persisted profile data
  /// Only fills entries that aren't already cached (won't overwrite fresher network data)
  func seedFromDatabase(_ profiles: [ProfileData]) {
    var seeded = 0
    for profile in profiles {
      let canonical = Self.canonicalDID(profile.did)
      if profileCache[canonical] == nil {
        profileCache[canonical] = profile
        seeded += 1
      }
    }
    if seeded > 0 {
      logger.debug("Seeded \(seeded) profile(s) from database cache")
    }
  }

  /// Clear the profile cache
  func clearCache() {
    profileCache.removeAll()
    profileFetchedAt.removeAll()
    inFlightTasks.removeAll()
    logger.debug("Profile cache cleared")
  }

  // MARK: - Private Methods

  /// When the network fetch left a participant unresolved (offline, a failed
  /// request, an appview that omitted them), fall back to the profile last
  /// persisted for notifications so a chat shows a known name instead of "?".
  /// No fetch timestamp is recorded, so the next call still refetches.
  func fillUnresolvedFromPersistedCache(_ canonicalDIDs: [String]) async {
    var missingDIDs: [String] = []
    var seen = Set<String>()
    for did in canonicalDIDs where !did.isEmpty && profileCache[did] == nil {
      if seen.insert(did).inserted {
        missingDIDs.append(did)
      }
    }
    guard !missingDIDs.isEmpty else { return }

    let cachedByDID = await profileCacheDatabase.read(accountDID: accountDID, dids: missingDIDs)

    var unresolved: [String] = []
    for did in missingDIDs where profileCache[did] == nil {
      if let cached = cachedByDID[did] {
        profileCache[did] = ProfileData(
          did: cached.did,
          handle: cached.handle,
          displayName: cached.displayName,
          avatarURL: cached.avatarURL.flatMap(URL.init(string:))
        )
      } else {
        unresolved.append(did)
      }
    }
    if !unresolved.isEmpty {
      logger.notice("No profile available for \(unresolved.count) participant(s): \(unresolved.joined(separator: ","), privacy: .private)")
    }
  }

  private func extractUniqueDIDs(from conversations: [MLSConversationViewModel]) -> [String] {
    var uniqueDIDs = Set<String>()

    for conversation in conversations {
      for participant in conversation.participants {
        uniqueDIDs.insert(Self.canonicalDID(participant.id))
      }
    }

    return Array(uniqueDIDs)
  }

  private func fetchProfilesInBatches(_ dids: [String], using client: ATProtoClient, currentUserDID: String? = nil) async {
    var waiters: [Task<Void, Never>] = []
    var toLaunch: [String] = []

    for did in dids {
      if let existingTask = inFlightTasks[did] {
        waiters.append(existingTask)
      } else {
        toLaunch.append(did)
      }
    }

    // AT Protocol getProfiles supports up to 25 actors per request
    let batchSize = 25
    let batches = toLaunch.chunked(into: batchSize)

    for batch in batches {
      let task = Task {
        await self.fetchProfileBatch(batch, using: client, currentUserDID: currentUserDID)
      }
      for did in batch {
        inFlightTasks[did] = task
      }
      waiters.append(task)
    }

    for task in waiters {
      await task.value
    }

    for did in toLaunch {
      inFlightTasks.removeValue(forKey: did)
    }
  }

  private func fetchProfileBatch(_ dids: [String], using client: ATProtoClient, currentUserDID: String? = nil) async {
    let actors = dids.compactMap { did -> ATIdentifier? in
      do {
        return try ATIdentifier(string: did)
      } catch {
        logger.warning("Skipping invalid DID for profile fetch: \(did)")
        return nil
      }
    }

    guard !actors.isEmpty else { return }

    do {
      // Create request parameters
      let params = AppBskyActorGetProfiles.Parameters(actors: actors)

      // A purge of this account while the fetch runs must win over the late writes below.
      let purgeGeneration = await profileCacheDatabase.purgeGeneration(accountDID: accountDID)
      let avatarPurgeGeneration = await ChatAvatarStore.shared.purgeGeneration(accountDID: accountDID)

      // Fetch profiles
      let (responseCode, response) = try await client.app.bsky.actor.getProfiles(input: params)

      guard responseCode >= 200 && responseCode < 300 else {
        logger.error("Batch profile fetch failed: HTTP \(responseCode)")
        return
      }

      guard let profiles = response?.profiles else {
        logger.warning("No profiles in response")
        return
      }

      // Cache the fetched profiles
      var profilesToPersist: [(did: String, handle: String?, displayName: String?, avatarURL: String?)] = []

      let now = Date()
      for profile in profiles {
        let profileData = ProfileData(from: profile)
        let canonical = Self.canonicalDID(profileData.did)
        profileCache[canonical] = profileData
        profileFetchedAt[canonical] = now
        logger.debug("Cached profile for \(profileData.handle)")

        // Collect profiles for database persistence (replaces UserDefaults shared storage)
        if currentUserDID != nil {
          profilesToPersist.append((
            did: profileData.did,
            handle: profileData.handle,
            displayName: profileData.displayName,
            avatarURL: profileData.avatarURL?.absoluteString
          ))
        }
      }
      
      // Persist to MLS member table for NSE rich notifications
      // Off the caller's path: an open chat waits on ensureProfiles to show
      // names, and must not also wait on these App Group writes.
      if currentUserDID != nil, !profilesToPersist.isEmpty {
        let pendingWrites = profilesToPersist
        let accountDID = self.accountDID
        let profileCacheDatabase = self.profileCacheDatabase
        Task.detached(priority: .utility) {
          await Self.persistProfilesToDatabase(
            pendingWrites,
            accountDID: accountDID,
            purgeGeneration: purgeGeneration,
            profileCacheDatabase: profileCacheDatabase
          )
        }
      }

      // Keep a copy of each member's picture where the notification extension can read it,
      // so it never has to fetch one when a message arrives.
      let avatars = profiles.map { profile -> (did: String, avatarURL: URL?) in
        let data = ProfileData(from: profile)
        return (did: Self.canonicalDID(data.did), avatarURL: data.avatarURL)
      }
      let avatarAccountDID = self.accountDID
      Task.detached(priority: .utility) {
        await ChatAvatarStore.shared.save(
          avatars, accountDID: avatarAccountDID, ifPurgeGeneration: avatarPurgeGeneration
        )
      }

      logger.info("Successfully cached \(profiles.count) profiles")

    } catch {
      logger.error("Failed to fetch profile batch: \(error.localizedDescription)")
    }
  }
  
  /// Persist profiles to the shared App Group profile cache so NSE can resolve display names.
  private static func persistProfilesToDatabase(
    _ profiles: [(did: String, handle: String?, displayName: String?, avatarURL: String?)],
    accountDID: String,
    purgeGeneration: UInt64,
    profileCacheDatabase: ProfileCacheDatabase
  ) async {
    let rows = profiles.compactMap { profile -> (did: String, handle: String, displayName: String?, avatarURL: String?)? in
      guard let handle = profile.handle, !handle.isEmpty else { return nil }
      return (did: profile.did, handle: handle, displayName: profile.displayName, avatarURL: profile.avatarURL)
    }
    await profileCacheDatabase.write(
      accountDID: accountDID, profiles: rows, ifPurgeGeneration: purgeGeneration
    )
  }
}

// MARK: - Array Extension

private extension Array {
  /// Split array into chunks of specified size
  func chunked(into size: Int) -> [[Element]] {
    stride(from: 0, to: count, by: size).map {
      Array(self[$0..<Swift.min($0 + size, count)])
    }
  }
}
