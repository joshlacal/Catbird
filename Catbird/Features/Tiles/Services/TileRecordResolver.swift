import Foundation
import OSLog
import Petrel

// MARK: - Models & Errors

enum TileModerationGateResult: Equatable, Sendable {
  case allow
  case warn(reason: String)
  case blocked(reason: String)
}

struct FetchedTileRecord: Sendable {
  let uri: String
  let cid: String
  let record: TileRecord
}

struct ResolvedTile: Hashable, Sendable {
  let reference: TileReference
  let uri: String
  let authorDID: String
  let pdsURL: URL
  let recordCID: String
  let record: TileRecord
}

enum TileResolveError: LocalizedError, Equatable, Sendable {
  case invalidAuthority
  case handleMismatch
  case unsafePDSURL
  case recordNotFound
  case missingRootResource
  case blockedAuthor(String)
  case moderationWarning(String)
  case networkFailure(String)

  var errorDescription: String? {
    switch self {
    case .invalidAuthority:
      return String(localized: "Invalid tile author identity", comment: "Error when a web tile references an invalid DID or handle")
    case .handleMismatch:
      return String(localized: "Tile author handle could not be verified", comment: "Error when bidirectional handle-to-DID verification fails for a web tile")
    case .unsafePDSURL:
      return String(localized: "Tile server uses an unsupported or insecure address", comment: "Error when a tile author's PDS URL is not HTTPS")
    case .recordNotFound:
      return String(localized: "Tile unavailable", comment: "Error when the web tile record cannot be found on the author's server")
    case .missingRootResource:
      return String(localized: "Tile manifest is missing its root document", comment: "Error when an ing.dasl.masl manifest does not contain a root / resource")
    case .blockedAuthor(let reason), .moderationWarning(let reason), .networkFailure(let reason):
      return reason
    }
  }
}

// MARK: - Injectable Protocols

protocol TileIdentityResolving: Sendable {
  func resolveHandleToDID(handle: String, client: ATProtoClient?) async throws -> String
  func resolveDIDToPDSURL(did: String, client: ATProtoClient?) async throws -> URL
}

protocol TileAuthorModerationChecking: Sendable {
  func checkAuthor(did: String, client: ATProtoClient?, moderationPolicy: ModerationPolicy) async throws -> TileModerationGateResult
}

typealias TileModerationPreflight = TileAuthorModerationChecking

protocol TileRecordFetching: Sendable {
  func fetchRecord(did: String, rkey: String, pdsURL: URL) async throws -> FetchedTileRecord
}

// MARK: - Default Identity Resolver

actor DefaultTileIdentityResolver: TileIdentityResolving {
  private var fallbackClient: ATProtoClient?

  private func activeClient(from provided: ATProtoClient?) async -> ATProtoClient {
    if let provided { return provided }
    if let fallbackClient { return fallbackClient }
    let created = await ATProtoClient(baseURL: ATProtoClient.defaultBaseURL)
    fallbackClient = created
    return created
  }

  func resolveHandleToDID(handle: String, client: ATProtoClient?) async throws -> String {
    let resolverClient = await activeClient(from: client)
    return try await runMapped { try await resolverClient.resolveHandleToDID(handle: handle) }
  }

  func resolveDIDToPDSURL(did: String, client: ATProtoClient?) async throws -> URL {
    let resolverClient = await activeClient(from: client)
    return try await runMapped { try await resolverClient.resolveDIDToPDSURL(did: did) }
  }

  private func runMapped<T>(_ operation: () async throws -> T) async throws -> T {
    do {
      return try await operation()
    } catch is CancellationError {
      throw CancellationError()
    } catch let error as TileResolveError {
      throw error
    } catch let error as IdentityError {
      throw Self.mapIdentityError(error)
    } catch {
      throw TileResolveError.networkFailure(error.localizedDescription)
    }
  }

  private static func mapIdentityError(_ error: IdentityError) -> TileResolveError {
    switch error {
    case .handleNotClaimedByDID, .handleAmbiguous, .documentIDMismatch:
      return .handleMismatch
    case .invalidHandleSyntax, .reservedHandleTLD, .handleNotFound,
      .invalidDIDSyntax, .unsupportedDIDMethod, .unsupportedDIDWebPath, .invalidDIDWeb:
      return .invalidAuthority
    case .didNotFound, .didTombstoned:
      return .recordNotFound
    case .invalidServiceEndpoint, .blockedByNetworkPolicy:
      return .unsafePDSURL
    default:
      return .networkFailure(error.localizedDescription)
    }
  }
}

// MARK: - Default Author Moderation Checker

/// Checks a tile author via `app.bsky.actor.getProfile` + `ModerationPolicy.decide(profile:)`.
/// HTTP 400 (`Profile not found`, non-Bluesky ATProto repo) returns `.allow`; transient errors fail closed.
struct DefaultTileAuthorModerationChecker: TileAuthorModerationChecking {
  typealias ProfileFetcher = @Sendable (String, ATProtoClient?) async throws -> AppBskyActorDefs.ProfileViewDetailed?

  private actor PublicAppViewClientBox {
    private var cached: ATProtoClient?
    func client() async -> ATProtoClient {
      if let cached { return cached }
      let created = await ATProtoClient(baseURL: URL(string: "https://public.api.bsky.app") ?? ATProtoClient.defaultBaseURL)
      cached = created
      return created
    }
  }

  private static let publicAppViewFallback = PublicAppViewClientBox()
  private let profileFetcher: ProfileFetcher?

  init(profileFetcher: ProfileFetcher? = nil) {
    self.profileFetcher = profileFetcher
  }

  func checkAuthor(
    did: String,
    client: ATProtoClient?,
    moderationPolicy: ModerationPolicy
  ) async throws -> TileModerationGateResult {
    do {
      guard let profile = try await fetchProfile(did: did, client: client) else { return .allow }
      return Self.evaluate(profile: profile, moderationPolicy: moderationPolicy)
    } catch is CancellationError {
      throw CancellationError()
    } catch let error as TileResolveError {
      throw error
    } catch let error as ATProtoXRPCError {
      if error.statusCode == 400 { return .allow }
      throw TileResolveError.networkFailure(error.localizedDescription)
    } catch {
      throw TileResolveError.networkFailure(error.localizedDescription)
    }
  }

  private func fetchProfile(did: String, client: ATProtoClient?) async throws -> AppBskyActorDefs.ProfileViewDetailed? {
    if let profileFetcher { return try await profileFetcher(did, client) }
    let activeClient: ATProtoClient
    if let client { activeClient = client } else { activeClient = await Self.publicAppViewFallback.client() }
    let identifier = try ATIdentifier(string: did)
    let (_, fetched) = try await activeClient.app.bsky.actor.getProfile(input: .init(actor: identifier))
    return fetched
  }

  static func evaluate(
    profile: AppBskyActorDefs.ProfileViewDetailed,
    moderationPolicy: ModerationPolicy
  ) -> TileModerationGateResult {
    if profile.viewer?.blocking != nil || profile.viewer?.blockingByList != nil || profile.viewer?.blockedBy == true {
      return .blocked(reason: String(localized: "Tile from blocked account", comment: "Notice shown when a web tile belongs to a blocked account"))
    }
    if profile.viewer?.muted == true || profile.viewer?.mutedByList != nil {
      return .warn(reason: String(localized: "Tile from muted account", comment: "Warning shown before loading a web tile from a muted account"))
    }
    let moderationUI = moderationPolicy.decide(profile: profile).ui(.contentList)
    if moderationUI.filter || (moderationUI.blur && moderationUI.noOverride) {
      let label = (moderationUI.filters.first ?? moderationUI.blurs.first)?.labelCause?.label.val
      return .blocked(reason: label.map { "Tile hidden by moderation label (\($0))" } ?? "Tile hidden by moderation settings")
    }
    if moderationUI.blur {
      let label = moderationUI.blurs.first?.labelCause?.label.val
      return .warn(reason: label.map { "Content warning from moderation label (\($0))" } ?? "Tile author has a content warning")
    }
    return .allow
  }
}

// MARK: - Default Record Fetcher

actor DefaultTileRecordFetcher: TileRecordFetching {
  private static let maxPooledClients = 32
  private var clientsByPDS: [String: ATProtoClient] = [:]
  private var clientAccessOrder: [String] = []

  func fetchRecord(did: String, rkey: String, pdsURL: URL) async throws -> FetchedTileRecord {
    // The PDS host comes from the author's DID document; refuse one that resolves to this
    // device or a private network before any request is made to it.
    do {
      try await WebFetchURLPolicy.validateResolvedAddresses(of: pdsURL)
    } catch {
      throw TileResolveError.unsafePDSURL
    }
    let pdsClient = await client(for: pdsURL)
    guard let repo = try? ATIdentifier(string: did),
          let collection = try? NSID(nsidString: TileReference.collection),
          let recordKey = try? RecordKey(keyString: rkey)
    else { throw TileResolveError.invalidAuthority }

    do {
      let (code, output) = try await pdsClient.com.atproto.repo.getRecord(
        input: ComAtprotoRepoGetRecord.Parameters(repo: repo, collection: collection, rkey: recordKey)
      )
      guard (200...299).contains(code), let output else {
        throw code == 404 ? TileResolveError.recordNotFound : TileResolveError.networkFailure("PDS returned HTTP \(code)")
      }
      let encodedValue = try JSONEncoder().encode(output.value)
      let record = try JSONDecoder().decode(TileRecord.self, from: encodedValue)
      return FetchedTileRecord(uri: output.uri.uriString(), cid: output.cid?.string ?? record.cid, record: record)
    } catch is CancellationError {
      throw CancellationError()
    } catch {
      throw Self.mapFetchError(error)
    }
  }

  static func mapFetchError(_ error: Error) -> TileResolveError {
    if let resolveError = error as? TileResolveError { return resolveError }
    if let typedError = error as? ATProtoError<ComAtprotoRepoGetRecord.Error> {
      return (typedError.error == .recordNotFound || typedError.statusCode == 404)
        ? .recordNotFound
        : .networkFailure(typedError.localizedDescription)
    }
    if let xrpcError = error as? ATProtoXRPCError {
      return isRecordNotFound(xrpcError) ? .recordNotFound : .networkFailure(xrpcError.localizedDescription)
    }
    return .networkFailure(error.localizedDescription)
  }

  private func client(for pdsURL: URL) async -> ATProtoClient {
    let key = pdsURL.absoluteString
    if let existing = clientsByPDS[key] {
      clientAccessOrder.removeAll { $0 == key }
      clientAccessOrder.append(key)
      return existing
    }
    let created = await ATProtoClient(baseURL: pdsURL)
    clientsByPDS[key] = created
    clientAccessOrder.append(key)
    while clientAccessOrder.count > Self.maxPooledClients {
      clientsByPDS.removeValue(forKey: clientAccessOrder.removeFirst())
    }
    return created
  }

  private static func isRecordNotFound(_ error: ATProtoXRPCError) -> Bool {
    if error.statusCode == 404 || error.error == "RecordNotFound" { return true }
    if error.statusCode == 400, let message = error.message?.lowercased() {
      return message.contains("could not locate record") || message.contains("record not found")
    }
    return false
  }
}

// MARK: - TileRecordResolver

/// Resolves a `TileReference` into a `ResolvedTile` on tap with handle verification,
/// cross-author moderation preflight, HTTPS PDS enforcement, and a 64-entry 5-minute TTL cache.
actor TileRecordResolver {
  static let shared = TileRecordResolver()

  private struct CacheEntry {
    let uri: String
    let authorDID: String
    let pdsURL: URL
    let recordCID: String
    let record: TileRecord
    let cachedAt: Date
  }

  private let logger = Logger(subsystem: "blue.catbird", category: "TileRecordResolver")
  private let identityResolver: any TileIdentityResolving
  private let moderationChecker: any TileAuthorModerationChecking
  private let recordFetcher: any TileRecordFetching
  private let cacheTTL: TimeInterval
  private let maxCacheEntries: Int
  private let now: @Sendable () -> Date
  private var cache: [String: CacheEntry] = [:]
  private var cacheOrder: [String] = []

  init(
    identityResolver: any TileIdentityResolving = DefaultTileIdentityResolver(),
    moderationChecker: any TileAuthorModerationChecking = DefaultTileAuthorModerationChecker(),
    recordFetcher: any TileRecordFetching = DefaultTileRecordFetcher(),
    cacheTTL: TimeInterval = 300,
    maxCacheEntries: Int = 64,
    now: @escaping @Sendable () -> Date = { Date() }
  ) {
    self.identityResolver = identityResolver
    self.moderationChecker = moderationChecker
    self.recordFetcher = recordFetcher
    self.cacheTTL = cacheTTL
    self.maxCacheEntries = maxCacheEntries
    self.now = now
  }

  func resolve(
    _ reference: TileReference,
    client: ATProtoClient?,
    moderationPolicy: ModerationPolicy,
    enclosingAuthorDID: String? = nil,
    bypassWarning: Bool = false
  ) async throws -> ResolvedTile {
    let authorDID = try await resolveAuthorDID(reference.authority, client: client)
    let cacheKey = "at://\(authorDID)/\(TileReference.collection)/\(reference.rkey)"
    let needsModeration = enclosingAuthorDID == nil || authorDID != enclosingAuthorDID

    // Overlap moderation preflight with did:plc PDS lookup on cache misses.
    // Keep did:web sequential so blocked/warned did:web author domains are never contacted.
    let pdsTask: Task<URL, Error>? = (needsModeration && authorDID.hasPrefix("did:plc:") && !hasValidCacheEntry(forKey: cacheKey))
      ? Self.startPDSResolution(did: authorDID, client: client, using: identityResolver)
      : nil
    defer { pdsTask?.cancel() }

    try await withTaskCancellationHandler {
      try await enforceModerationPreflight(
        authorDID: authorDID, enclosingAuthorDID: enclosingAuthorDID,
        client: client, moderationPolicy: moderationPolicy, bypassWarning: bypassWarning
      )
    } onCancel: {
      pdsTask?.cancel()
    }

    if let cached = cachedTile(forKey: cacheKey, reference: reference) {
      pdsTask?.cancel()
      return cached
    }

    let pdsURL: URL
    if let pdsTask {
      pdsURL = try await withTaskCancellationHandler {
        try await pdsTask.value
      } onCancel: {
        pdsTask.cancel()
      }
    } else {
      pdsURL = try await identityResolver.resolveDIDToPDSURL(did: authorDID, client: client)
    }

    guard Self.isSafePDSURL(pdsURL) else { throw TileResolveError.unsafePDSURL }
    let fetched = try await recordFetcher.fetchRecord(did: authorDID, rkey: reference.rkey, pdsURL: pdsURL)
    guard fetched.record.tile.resources["/"] != nil else { throw TileResolveError.missingRootResource }
    let entry = CacheEntry(uri: fetched.uri, authorDID: authorDID, pdsURL: pdsURL, recordCID: fetched.cid, record: fetched.record, cachedAt: now())
    storeCacheEntry(entry, forKey: cacheKey)
    return ResolvedTile(reference: reference, uri: fetched.uri, authorDID: authorDID, pdsURL: pdsURL, recordCID: fetched.cid, record: fetched.record)
  }

  func clearCache() { cache.removeAll(); cacheOrder.removeAll() }

  private nonisolated static func startPDSResolution(
    did: String,
    client: ATProtoClient?,
    using identityResolver: any TileIdentityResolving
  ) -> Task<URL, Error> {
    Task {
      try await identityResolver.resolveDIDToPDSURL(did: did, client: client)
    }
  }

  private func hasValidCacheEntry(forKey key: String) -> Bool {
    guard let entry = cache[key] else { return false }
    return now().timeIntervalSince(entry.cachedAt) < cacheTTL
  }

  private func resolveAuthorDID(_ authority: TileAuthority, client: ATProtoClient?) async throws -> String {
    let candidate: String
    switch authority {
    case .did(let did): candidate = did
    case .handle(let handle): candidate = try await identityResolver.resolveHandleToDID(handle: handle, client: client)
    }
    guard candidate.hasPrefix("did:plc:") || candidate.hasPrefix("did:web:"), (try? DID(didString: candidate)) != nil else {
      throw TileResolveError.invalidAuthority
    }
    return candidate
  }

  private func enforceModerationPreflight(
    authorDID: String, enclosingAuthorDID: String?, client: ATProtoClient?,
    moderationPolicy: ModerationPolicy, bypassWarning: Bool
  ) async throws {
    guard enclosingAuthorDID == nil || authorDID != enclosingAuthorDID else { return }
    let gate = try await moderationChecker.checkAuthor(did: authorDID, client: client, moderationPolicy: moderationPolicy)
    switch gate {
    case .allow: return
    case .blocked(let reason):
      logger.info("Blocked tile resolution for author \(authorDID, privacy: .public)")
      throw TileResolveError.blockedAuthor(reason)
    case .warn(let reason):
      if !bypassWarning {
        logger.info("Paused tile resolution behind warning for author \(authorDID, privacy: .public)")
        throw TileResolveError.moderationWarning(reason)
      }
    }
  }

  private func cachedTile(forKey key: String, reference: TileReference) -> ResolvedTile? {
    guard let entry = cache[key] else { return nil }
    guard now().timeIntervalSince(entry.cachedAt) < cacheTTL else {
      cache.removeValue(forKey: key)
      cacheOrder.removeAll { $0 == key }
      return nil
    }
    touchCacheKey(key)
    return ResolvedTile(reference: reference, uri: entry.uri, authorDID: entry.authorDID, pdsURL: entry.pdsURL, recordCID: entry.recordCID, record: entry.record)
  }

  /// HTTPS on the default port to a host that does not name this device or a private
  /// network. `DefaultTileRecordFetcher` also checks every resolved address before fetching.
  static func isSafePDSURL(_ url: URL) -> Bool {
    guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
          components.scheme?.lowercased() == "https",
          let host = components.host, !host.isEmpty,
          components.user == nil, components.password == nil,
          (try? WebFetchURLPolicy.validate(url)) != nil
    else { return false }
    return true
  }

  private func storeCacheEntry(_ entry: CacheEntry, forKey key: String) {
    cache[key] = entry
    touchCacheKey(key)
    while cacheOrder.count > maxCacheEntries { cache.removeValue(forKey: cacheOrder.removeFirst()) }
  }

  private func touchCacheKey(_ key: String) {
    cacheOrder.removeAll { $0 == key }
    cacheOrder.append(key)
  }
}
