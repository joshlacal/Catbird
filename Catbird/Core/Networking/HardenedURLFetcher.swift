import CatbirdNetGuard
import Foundation

/// What a `HardenedURLFetcher` request may do: schemes, redirects, size, time and content types.
struct HardenedFetchPolicy: Sendable {
  enum OversizeBehavior: Sendable {
    /// Abort the transfer and throw `HardenedFetchError.tooLarge`.
    case fail
    /// Stop reading at the cap and return the prefix, marked as truncated.
    case truncate
  }

  var allowedSchemes: Set<String> = ["https"]
  var maximumRedirects = 0
  var maximumBytes: Int
  var oversizeBehavior: OversizeBehavior = .fail
  /// Exact MIME types accepted, lowercased. Empty with no prefixes accepts any type.
  var acceptedMIMETypes: Set<String> = []
  var acceptedMIMEPrefixes: [String] = []
  /// Used when the response names no MIME type.
  var assumedMIMEType = "application/octet-stream"
  /// Wall-clock limit for the whole fetch, redirects included.
  var totalTimeout: TimeInterval = 20
  var headers: [String: String] = [:]
  var httpMethod = "GET"

  func accepts(mimeType: String) -> Bool {
    if acceptedMIMETypes.isEmpty && acceptedMIMEPrefixes.isEmpty { return true }
    return acceptedMIMETypes.contains(mimeType)
      || acceptedMIMEPrefixes.contains { mimeType.hasPrefix($0) }
  }
}

enum HardenedFetchError: Error, Equatable, Sendable {
  case rejected(WebFetchURLPolicy.Rejection)
  case httpStatus(Int)
  case unsupportedContent(String)
  case tooManyRedirects
  case tooLarge(limit: Int)
  case timedOut
  case network
}

struct HardenedFetchResult: Sendable {
  let data: Data
  let response: HTTPURLResponse
  let finalURL: URL
  /// Lowercased MIME type, or the policy's assumed type when the response names none.
  let mimeType: String
  let wasTruncated: Bool
}

/// One network transaction's connected peer, as `URLSessionTaskMetrics` reports it.
typealias HardenedFetchPeer = NetGuardPeerObservation

/// Anonymous fetcher for untrusted URLs, shared by Ask Catbird, Web Tiles and link-card
/// thumbnails.
///
/// Thin domain adapter over `NetGuardBoundedSession`. Every hop is checked by name
/// (`WebFetchURLPolicy.validate`) and by every resolved address before a connection is made,
/// the response is streamed into a buffer that never exceeds the policy's byte cap, and a
/// response served by a non-public peer is discarded even when DNS answered differently the
/// second time. Requests carry no cookies, credentials or cache.
struct HardenedURLFetcher: Sendable {
  typealias PeerObserver = NetGuardPeerObserver

  static let shared = HardenedURLFetcher()

  let boundedSession: NetGuardBoundedSession
  var session: URLSession { boundedSession.underlyingSession }
  let resolver: WebFetchURLPolicy.AddressResolver
  let peerObserver: PeerObserver
  let metricsTimeout: TimeInterval

  init(
    protocolClasses: [AnyClass]? = nil,
    resolver: @escaping WebFetchURLPolicy.AddressResolver = {
      try await WebFetchURLPolicy.systemResolve($0)
    },
    peerObserver: @escaping PeerObserver = { HardenedFetchPeer.observations(from: $0) },
    metricsTimeout: TimeInterval = 2
  ) {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.timeoutIntervalForRequest = 15
    configuration.timeoutIntervalForResource = 180
    configuration.httpMaximumConnectionsPerHost = 4
    configuration.waitsForConnectivity = false
    let guards = NetGuardSessionGuards(
      resolver: .async(resolver),
      peerObserver: peerObserver,
      metricsTimeout: metricsTimeout
    )
    self.boundedSession = NetGuardBoundedSession(
      configuration: configuration,
      protocolClasses: protocolClasses,
      guards: guards
    )
    self.resolver = resolver
    self.peerObserver = peerObserver
    self.metricsTimeout = metricsTimeout
  }

  func fetch(_ url: URL, policy: HardenedFetchPolicy) async throws -> HardenedFetchResult {
    var request = URLRequest(url: url)
    request.httpMethod = policy.httpMethod
    request.httpShouldHandleCookies = false
    request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
    for (field, value) in policy.headers {
      request.setValue(value, forHTTPHeaderField: field)
    }

    let netGuardPolicy = NetGuardHTTPRequestPolicy(
      maximumBytes: policy.maximumBytes,
      oversizeBehavior: policy.oversizeBehavior == .truncate ? .truncate : .fail,
      redirectPolicy: .follow(
        maxRedirects: policy.maximumRedirects,
        validateHop: { [self] next in try await self.validateHop(next, policy: policy) }
      ),
      requireSuccessStatus: true,
      acceptedMIMETypes: policy.acceptedMIMETypes,
      acceptedMIMEPrefixes: policy.acceptedMIMEPrefixes,
      assumedMIMEType: policy.assumedMIMEType,
      totalTimeout: policy.totalTimeout
    )

    do {
      let response = try await boundedSession.perform(
        request,
        policy: netGuardPolicy,
        validateInitialHop: { [self] initial in try await self.validateHop(initial, policy: policy) }
      )
      if Task.isCancelled { throw CancellationError() }
      return HardenedFetchResult(
        data: response.data,
        response: response.response,
        finalURL: response.finalURL,
        mimeType: response.mimeType,
        wasTruncated: response.wasTruncated
      )
    } catch {
      if Task.isCancelled { throw CancellationError() }
      throw Self.mapError(error)
    }
  }

  /// Seconds left of `total` after `elapsedNanoseconds`, never negative.
  static func remainingBudget(total: TimeInterval, elapsedNanoseconds: UInt64) -> TimeInterval {
    NetGuardDNSResolver.remainingBudget(total: total, elapsedNanoseconds: elapsedNanoseconds)
  }

  /// Runs `operation`, but stops waiting once `seconds` pass (`HardenedFetchError.timedOut`) or
  /// the caller is cancelled (`CancellationError`).
  static func withinDeadline<Value: Sendable>(
    _ seconds: TimeInterval,
    _ operation: @escaping @Sendable () async throws -> Value
  ) async throws -> Value {
    try await NetGuardDeadlineRace.runAsync(
      timeout: seconds,
      timeoutError: HardenedFetchError.timedOut,
      operation: operation
    )
  }

  /// Checks a URL by syntax, scheme allowlist and every resolved address.
  func validateHop(_ url: URL, policy: HardenedFetchPolicy) async throws -> URL {
    do {
      let validated = try WebFetchURLPolicy.validate(url)
      guard let scheme = validated.scheme?.lowercased(), policy.allowedSchemes.contains(scheme)
      else {
        throw WebFetchURLPolicy.Rejection.unsupportedScheme
      }
      try await WebFetchURLPolicy.validateResolvedAddresses(of: validated, resolver: resolver)
      return validated
    } catch let rejection as WebFetchURLPolicy.Rejection {
      throw HardenedFetchError.rejected(rejection)
    }
  }

  private static func mapError(_ error: any Error) -> any Error {
    if error is CancellationError || error is HardenedFetchError {
      return error
    }
    if let rejection = error as? WebFetchURLPolicy.Rejection {
      return HardenedFetchError.rejected(rejection)
    }
    if let netGuardError = error as? NetGuardError {
      switch netGuardError {
      case .missingHost: return HardenedFetchError.rejected(.invalidURL)
      case .blockedHost: return HardenedFetchError.rejected(.blockedHost)
      case .unresolvableHost: return HardenedFetchError.rejected(.unresolvableHost)
      }
    }
    guard let fetchError = error as? NetGuardHTTPFetchError else {
      return HardenedFetchError.network
    }
    switch fetchError {
    case .blockedHost: return HardenedFetchError.rejected(.blockedHost)
    case .unresolvableHost: return HardenedFetchError.rejected(.unresolvableHost)
    case .missingHost, .invalidURL: return HardenedFetchError.rejected(.invalidURL)
    case .httpStatus(let code): return HardenedFetchError.httpStatus(code)
    case .unsupportedContent(let mime): return HardenedFetchError.unsupportedContent(mime)
    case .tooManyRedirects: return HardenedFetchError.tooManyRedirects
    case .tooLarge(let limit): return HardenedFetchError.tooLarge(limit: limit)
    case .timedOut: return HardenedFetchError.timedOut
    case .nonHTTPResponse: return HardenedFetchError.network
    case .underlying(let inner): return mapError(inner)
    }
  }
}
