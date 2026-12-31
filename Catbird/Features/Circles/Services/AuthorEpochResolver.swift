import Foundation
import Petrel
import PetrelCatbird

// MARK: - Author epochs

/// Supplies the author's Labyrinth epoch (a `mailboxKeys` record or bare
/// `epochPublic` JSON) whose head is `epochHead`. The FFI verifies it.
protocol AuthorEpochResolver: Sendable {
  func epochJSON(did: DID, epochHead: Data) async throws -> String
}

enum AuthorEpochResolverError: Error, Equatable {
  case recordUnavailable
  case malformedRecord
  case unknownEpochHead
  case unsafePDSURL
}

/// Reads `blue.catbird.partridge.mailboxKeys` from the author's PUBLIC repo:
/// `self` (latest `current`), then the immutable copies at rkey
/// `<epochNumber zero-padded to 12>` downward from `current.epochNumber - 1`
/// until one's `epochHead` equals the requested head (bytes equal). Nothing is
/// verified here beyond head equality; `CircleCrypto.openPost` verifies the
/// epoch and its attestation, so records reach it as the exact bytes the PDS
/// served (never a Petrel re-encoding).
///
/// Results are cached in memory by `(did, head)` for this resolver's lifetime
/// (one per account); nothing is persisted. A head that cannot be resolved
/// (no record, malformed records, not within `maxSteps` copies) is
/// negative-cached for `negativeTTL`, so later pages naming it cost no
/// requests. A fetch that fails or outlives `fetchTimeout` (an unreachable
/// author PDS) is remembered for `transientTTL`, so one page does not wait on
/// the same dead host once per post; the next load after that asks again.
/// Older copies are fetched in rounds of 2, 4, then `walkWidth` at a time,
/// so the usual one-or-two-back miss costs little and a deep walk is not
/// one round trip per copy.
actor RepoAuthorEpochResolver: AuthorEpochResolver {
  /// Returns the record value JSON at `rkey` in `did`'s `mailboxKeys`
  /// collection, exactly as served, or nil when there is no such record.
  typealias FetchRecord = @Sendable (_ did: String, _ rkey: String) async throws -> String?

  static let collection = "blue.catbird.partridge.mailboxKeys"
  static let maxSteps = 64
  /// Larger epoch numbers are rejected as hostile (2^40 rotations is far
  /// beyond any real account) and keep all arithmetic away from overflow.
  static let maxEpochNumber = 1 << 40
  static let negativeTTL: TimeInterval = 3600
  static let transientTTL: TimeInterval = 30
  static let defaultFetchTimeout: Duration = .seconds(8)
  static let walkWidth = 8
  /// Epoch reads in flight at once across every walk this resolver runs, so a
  /// page naming many authors cannot open batch × `walkWidth` requests.
  static let maxConcurrentFetches = 8

  private struct CacheKey: Hashable {
    let did: String
    let head: Data
  }

  private let fetch: FetchRecord
  private let now: @Sendable () -> Date
  private var cache: [CacheKey: String] = [:]
  private let fetchTimeout: Duration
  private let fetchLimiter = CircleOpenLimiter(limit: RepoAuthorEpochResolver.maxConcurrentFetches)
  private var failures: [CacheKey: (error: AuthorEpochResolverError, at: Date)] = [:]
  private var transientFailures: [CacheKey: (error: any Error, at: Date)] = [:]
  private var inFlight: [CacheKey: Task<String, Error>] = [:]

  init(
    fetch: @escaping FetchRecord,
    fetchTimeout: Duration = RepoAuthorEpochResolver.defaultFetchTimeout,
    now: @escaping @Sendable () -> Date = Date.init
  ) {
    self.fetch = fetch
    self.fetchTimeout = fetchTimeout
    self.now = now
  }

  /// The live path's response handling: the exact `value` bytes of a
  /// getRecord response; nil for a missing record (400/404); a `URLError`
  /// for anything else (transient, so never negative-cached).
  static func recordValueJSON(statusCode: Int, body: Data) throws -> String? {
    switch statusCode {
    case 200...299:
      guard let value = RawJSON.memberString("value", in: body) else {
        throw AuthorEpochResolverError.malformedRecord
      }
      return value
    case 400, 404:
      return nil
    default:
      throw URLError(.badServerResponse)
    }
  }

  func epochJSON(did: DID, epochHead: Data) async throws -> String {
    let key = CacheKey(did: did.didString(), head: epochHead)
    if let cached = cache[key] { return cached }
    try replayRecentFailure(for: key)
    if let running = inFlight[key] { return try await running.value }
    let task = Task { try await self.walk(did: key.did, head: epochHead) }
    inFlight[key] = task
    defer { inFlight[key] = nil }
    do {
      return try await task.value
    } catch let error as AuthorEpochResolverError {
      failures[key] = (error, now())
      throw error
    } catch {
      transientFailures[key] = (error, now())
      throw error
    }
  }

  /// The head of the epoch `did` publishes now, read uncached; nil when the
  /// account has no epoch record. Unverified: only good for noticing a change.
  func currentHead(did: DID) async throws -> Data? {
    guard let json = try await boundedFetch(did: did.didString(), rkey: "self") else { return nil }
    guard let current = Self.parse(json) else { throw AuthorEpochResolverError.malformedRecord }
    return current.head
  }

  /// Rethrows a failure for `key` still inside its TTL (definitive answers for
  /// `negativeTTL`, network failures for `transientTTL`); forgets expired ones.
  private func replayRecentFailure(for key: CacheKey) throws {
    if let failure = failures[key] {
      if now().timeIntervalSince(failure.at) < Self.negativeTTL { throw failure.error }
      failures[key] = nil
    }
    if let transient = transientFailures[key] {
      if now().timeIntervalSince(transient.at) < Self.transientTTL { throw transient.error }
      transientFailures[key] = nil
    }
  }

  /// `fetch` under the resolver-wide concurrency bound, abandoned after
  /// `fetchTimeout` with `URLError(.timedOut)`.
  private func boundedFetch(did: String, rkey: String) async throws -> String? {
    let fetch = self.fetch
    let timeout = fetchTimeout
    let limiter = fetchLimiter
    await limiter.acquire()
    do {
      let result = try await withThrowingTaskGroup(of: String?.self) { group in
        group.addTask { try await fetch(did, rkey) }
        group.addTask {
          try await Task.sleep(for: timeout)
          throw URLError(.timedOut)
        }
        defer { group.cancelAll() }
        guard let first = try await group.next() else { throw URLError(.timedOut) }
        return first
      }
      await limiter.release()
      return result
    } catch {
      await limiter.release()
      throw error
    }
  }

  static func rkey(for epochNumber: Int) -> String {
    String(format: "%012d", epochNumber)
  }

  private func walk(did: String, head: Data) async throws -> String {
    guard let selfJSON = try await boundedFetch(did: did, rkey: "self") else {
      throw AuthorEpochResolverError.recordUnavailable
    }
    guard let current = Self.parse(selfJSON) else { throw AuthorEpochResolverError.malformedRecord }
    remember(did: did, head: current.head, json: selfJSON)
    if current.head == head { return selfJSON }
    // `parse` bounds the number to 0...maxEpochNumber, so this never overflows.
    guard current.number > 0 else { throw AuthorEpochResolverError.unknownEpochHead }

    // Newest first, in growing rounds; within a round the copies are
    // examined in the same descending order as a one-at-a-time walk.
    let lowest = max(0, current.number - Self.maxSteps)
    var top = current.number - 1
    var width = 2
    while top >= lowest {
      let bottom = max(lowest, top - width + 1)
      width = min(width * 2, Self.walkWidth)
      let candidates = Array(stride(from: top, through: bottom, by: -1))
      if let match = try await walkRound(did: did, candidates: candidates, head: head) { return match }
      top = bottom - 1
    }
    throw AuthorEpochResolverError.unknownEpochHead
  }

  /// Reads `candidates` (descending) concurrently and caches every valid copy,
  /// including any below the match; the copy whose head is `head`, if any.
  private func walkRound(did: String, candidates: [Int], head: Data) async throws -> String? {
    let fetched = try await withThrowingTaskGroup(of: (Int, String?).self) { group in
      for candidate in candidates {
        group.addTask { (candidate, try await self.boundedFetch(did: did, rkey: Self.rkey(for: candidate))) }
      }
      var byNumber: [Int: String] = [:]
      for try await (candidate, json) in group {
        if let json { byNumber[candidate] = json }
      }
      return byNumber
    }
    var match: String?
    for candidate in candidates {
      guard let json = fetched[candidate], let copy = Self.parse(json), copy.number == candidate else { continue }
      remember(did: did, head: copy.head, json: json)
      if match == nil, copy.head == head { match = json }
    }
    return match
  }

  private func remember(did: String, head: Data, json: String) {
    cache[CacheKey(did: did, head: head)] = json
  }

  private struct EpochFields: Decodable {
    struct Head: Decodable {
      let bytes: String
      enum CodingKeys: String, CodingKey { case bytes = "$bytes" }
    }

    let epochNumber: Int
    let epochHead: Head
  }

  private struct Wrapped: Decodable {
    let current: EpochFields
  }

  private struct Probe: Decodable {
    let current: AnyField?
    struct AnyField: Decodable {}
  }

  /// `(epochNumber, epochHead)` from a `mailboxKeys` record (`current`) or a
  /// bare `epochPublic`. The number must be a JSON integer in
  /// `0...maxEpochNumber`; anything else (fractions, exponents beyond Int,
  /// negatives, booleans) is malformed.
  static func parse(_ json: String) -> (number: Int, head: Data)? {
    let data = Data(json.utf8)
    let decoder = JSONDecoder()
    guard let probe = try? decoder.decode(Probe.self, from: data) else { return nil }
    let fields: EpochFields?
    if probe.current != nil {
      fields = (try? decoder.decode(Wrapped.self, from: data))?.current
    } else {
      fields = try? decoder.decode(EpochFields.self, from: data)
    }
    guard let fields, (0...maxEpochNumber).contains(fields.epochNumber),
      let head = decodeBase64(fields.epochHead.bytes)
    else { return nil }
    return (fields.epochNumber, head)
  }

  /// Accepts padded or unpadded base64 (Rust emits unpadded, Petrel padded).
  private static func decodeBase64(_ string: String) -> Data? {
    var padded = string.trimmingCharacters(in: CharacterSet(charactersIn: "="))
    let remainder = padded.count % 4
    if remainder > 0 { padded += String(repeating: "=", count: 4 - remainder) }
    return Data(base64Encoded: padded)
  }
}

extension RepoAuthorEpochResolver {
  /// Policy for unauthenticated public-repo reads against untrusted author PDS hosts.
  static let fetchPolicy = HardenedFetchPolicy(
    allowedSchemes: ["https"],
    maximumRedirects: 0,
    maximumBytes: 1_048_576,
    oversizeBehavior: .fail,
    totalTimeout: 8,
    headers: ["Accept": "application/json"]
  )

  /// Builds the unauthenticated `com.atproto.repo.getRecord` URL for an author's PDS,
  /// preserving any PDS base path and clearing fragments.
  static func getRecordURL(
    pdsURL: URL,
    did: String,
    collection: String = collection,
    rkey: String
  ) -> URL? {
    guard var components = URLComponents(url: pdsURL, resolvingAgainstBaseURL: false) else {
      return nil
    }
    var basePath = components.path
    while basePath.hasSuffix("/") { basePath.removeLast() }
    components.path = basePath + "/xrpc/com.atproto.repo.getRecord"
    components.queryItems = [
      URLQueryItem(name: "repo", value: did),
      URLQueryItem(name: "collection", value: collection),
      URLQueryItem(name: "rkey", value: rkey)
    ]
    components.fragment = nil
    return components.url
  }

  /// Fetches a single record's raw `value` JSON through `HardenedURLFetcher`.
  static func fetchRecord(
    pdsURL: URL,
    did: String,
    rkey: String,
    fetcher: HardenedURLFetcher = .shared
  ) async throws -> String? {
    guard let url = getRecordURL(pdsURL: pdsURL, did: did, collection: collection, rkey: rkey) else {
      throw AuthorEpochResolverError.unsafePDSURL
    }
    do {
      let result = try await fetcher.fetch(url, policy: fetchPolicy)
      return try recordValueJSON(statusCode: result.response.statusCode, body: result.data)
    } catch let error as HardenedFetchError {
      switch error {
      case .httpStatus(400), .httpStatus(404):
        return nil
      case .httpStatus:
        throw URLError(.badServerResponse)
      case .rejected(.unresolvableHost):
        throw URLError(.cannotFindHost)
      case .rejected:
        throw AuthorEpochResolverError.unsafePDSURL
      case .tooLarge, .tooManyRedirects, .unsupportedContent:
        throw AuthorEpochResolverError.malformedRecord
      case .timedOut:
        throw URLError(.timedOut)
      case .network:
        throw URLError(.cannotConnectToHost)
      }
    }
  }

  /// Production: `com.atproto.repo.getRecord` against the author's own PDS
  /// (resolved from their DID document), unauthenticated, as for other
  /// public-repo reads. Authoritative for the author's records and independent
  /// of whether the viewer's PDS proxies foreign repos. Issued raw through
  /// `HardenedURLFetcher` (public HTTPS only, zero redirects, 1 MiB cap) so
  /// the record `value` can be sliced out byte-for-byte.
  static func live(
    client: ATProtoClient,
    fetcher: HardenedURLFetcher = .shared
  ) -> RepoAuthorEpochResolver {
    live(
      resolvePDS: { did in try await client.resolveDIDToPDSURL(did: did) },
      fetcher: fetcher
    )
  }

  static func live(
    resolvePDS: @escaping @Sendable (_ did: String) async throws -> URL,
    fetcher: HardenedURLFetcher = .shared,
    now: @escaping @Sendable () -> Date = { Date() }
  ) -> RepoAuthorEpochResolver {
    RepoAuthorEpochResolver(
      fetch: { did, rkey in
        let pdsURL = try await resolvePDS(did)
        return try await fetchRecord(pdsURL: pdsURL, did: did, rkey: rkey, fetcher: fetcher)
      },
      now: now
    )
  }
}

// MARK: - Concurrency bound

/// FIFO counting semaphore. Each `openPost` opens a Labyrinth session (network
/// and the archive lock) on an unbounded GCD queue, so callers bound it here.
actor CircleOpenLimiter {
  private let limit: Int
  private var active = 0
  private var waiters: [CheckedContinuation<Void, Never>] = []

  init(limit: Int) {
    self.limit = max(1, limit)
  }

  func acquire() async {
    if active < limit {
      active += 1
      return
    }
    // The releasing caller hands its slot over directly.
    await withCheckedContinuation { waiters.append($0) }
  }

  func release() {
    if waiters.isEmpty {
      active = max(0, active - 1)
    } else {
      waiters.removeFirst().resume()
    }
  }
}
