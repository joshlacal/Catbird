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

  func accepts(mimeType: String) -> Bool {
    if acceptedMIMETypes.isEmpty && acceptedMIMEPrefixes.isEmpty { return true }
    return acceptedMIMETypes.contains(mimeType) || acceptedMIMEPrefixes.contains { mimeType.hasPrefix($0) }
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
struct HardenedFetchPeer: Sendable, Equatable {
  let isProxyConnection: Bool
  let remoteAddress: String?

  static func observations(from metrics: URLSessionTaskMetrics) -> [HardenedFetchPeer] {
    metrics.transactionMetrics
      .filter { $0.resourceFetchType == .networkLoad }
      .map { HardenedFetchPeer(isProxyConnection: $0.isProxyConnection, remoteAddress: $0.remoteAddress) }
  }

  /// True when at least one connection was made and every one reached a public address.
  /// A configured proxy resolves names itself, so its own address is not the origin's and is
  /// not judged; the pre-connect DNS check already judged the origin name.
  static func allPublic(_ peers: [HardenedFetchPeer]) -> Bool {
    guard !peers.isEmpty else { return false }
    return peers.allSatisfy { peer in
      if peer.isProxyConnection { return true }
      guard let address = peer.remoteAddress, !address.isEmpty else { return false }
      return !WebFetchURLPolicy.isBlockedAddressString(address)
    }
  }
}

/// Anonymous fetcher for untrusted URLs, shared by Ask Catbird, Web Tiles and link-card
/// thumbnails.
///
/// Every hop is checked by name (`WebFetchURLPolicy.validate`) and by every resolved address
/// before a connection is made, the response is streamed into a buffer that never exceeds the
/// policy's byte cap, and a response served by a non-public peer is discarded even when DNS
/// answered differently the second time. Requests carry no cookies, credentials or cache.
struct HardenedURLFetcher: Sendable {
  typealias PeerObserver = @Sendable (URLSessionTaskMetrics) -> [HardenedFetchPeer]

  static let shared = HardenedURLFetcher()

  let session: URLSession
  let resolver: WebFetchURLPolicy.AddressResolver
  let peerObserver: PeerObserver
  let metricsTimeout: TimeInterval

  init(
    protocolClasses: [AnyClass]? = nil,
    resolver: @escaping WebFetchURLPolicy.AddressResolver = { try await WebFetchURLPolicy.systemResolve($0) },
    peerObserver: @escaping PeerObserver = { HardenedFetchPeer.observations(from: $0) },
    metricsTimeout: TimeInterval = 2
  ) {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.httpCookieStorage = nil
    configuration.httpShouldSetCookies = false
    configuration.httpCookieAcceptPolicy = .never
    configuration.urlCredentialStorage = nil
    configuration.urlCache = nil
    configuration.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
    configuration.timeoutIntervalForRequest = 15
    configuration.timeoutIntervalForResource = 180
    configuration.httpMaximumConnectionsPerHost = 4
    configuration.waitsForConnectivity = false
    if let protocolClasses { configuration.protocolClasses = protocolClasses }
    self.session = URLSession(configuration: configuration)
    self.resolver = resolver
    self.peerObserver = peerObserver
    self.metricsTimeout = metricsTimeout
  }

  func fetch(_ url: URL, policy: HardenedFetchPolicy) async throws -> HardenedFetchResult {
    // One deadline covers the whole fetch. The first lookup runs before any URLSession task
    // exists, so it is raced against the deadline and against cancellation here; the time it
    // used is taken off what the transfer may use.
    let started = DispatchTime.now().uptimeNanoseconds
    let validated = try await Self.withinDeadline(policy.totalTimeout) { [self] in
      try await self.validateHop(url, policy: policy)
    }
    try Task.checkCancellation()
    let remaining = Self.remainingBudget(
      total: policy.totalTimeout, elapsedNanoseconds: DispatchTime.now().uptimeNanoseconds - started
    )
    guard remaining > 0 else { throw HardenedFetchError.timedOut }
    var policy = policy
    policy.totalTimeout = remaining

    var request = URLRequest(url: validated)
    request.httpMethod = "GET"
    request.httpShouldHandleCookies = false
    request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
    for (field, value) in policy.headers { request.setValue(value, forHTTPHeaderField: field) }

    let delegate = FetchTaskDelegate(
      policy: policy,
      metricsTimeout: metricsTimeout,
      peerObserver: peerObserver,
      validateHop: { [self] next in try await self.validateHop(next, policy: policy) }
    )
    let task = session.dataTask(with: request)
    task.delegate = delegate
    let outcome: FetchTaskDelegate.Outcome = await withTaskCancellationHandler {
      await withCheckedContinuation { continuation in
        delegate.start(task: task, continuation: continuation)
      }
    } onCancel: {
      task.cancel()
    }
    if Task.isCancelled { throw CancellationError() }
    return try outcome.result(requestedURL: validated)
  }

  /// Seconds left of `total` after `elapsedNanoseconds`, never negative.
  static func remainingBudget(total: TimeInterval, elapsedNanoseconds: UInt64) -> TimeInterval {
    max(0, total - TimeInterval(elapsedNanoseconds) / 1_000_000_000)
  }

  /// Runs `operation`, but stops waiting once `seconds` pass (`HardenedFetchError.timedOut`) or
  /// the caller is cancelled (`CancellationError`).
  ///
  /// The system resolver blocks in `getaddrinfo` and cannot be interrupted, so a task group
  /// would still wait for it. An abandoned lookup finishes on its own queue and its answer is
  /// dropped.
  static func withinDeadline<Value: Sendable>(
    _ seconds: TimeInterval,
    _ operation: @escaping @Sendable () async throws -> Value
  ) async throws -> Value {
    let first = FirstResult<Value>()
    let work = Task {
      do { first.finish(.success(try await operation())) } catch { first.finish(.failure(error)) }
    }
    let timer = DispatchWorkItem { first.finish(.failure(HardenedFetchError.timedOut)) }
    DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + max(0, seconds), execute: timer)
    defer {
      timer.cancel()
      work.cancel()
    }
    return try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { first.install($0) }
    } onCancel: {
      first.finish(.failure(CancellationError()))
    }
  }

  /// Checks a URL by syntax, scheme allowlist and every resolved address.
  func validateHop(_ url: URL, policy: HardenedFetchPolicy) async throws -> URL {
    do {
      let validated = try WebFetchURLPolicy.validate(url)
      guard let scheme = validated.scheme?.lowercased(), policy.allowedSchemes.contains(scheme) else {
        throw WebFetchURLPolicy.Rejection.unsupportedScheme
      }
      try await WebFetchURLPolicy.validateResolvedAddresses(of: validated, resolver: resolver)
      return validated
    } catch let rejection as WebFetchURLPolicy.Rejection {
      throw HardenedFetchError.rejected(rejection)
    }
  }
}

/// Delivers the first of several competing results to one waiter and ignores the rest.
private final class FirstResult<Value: Sendable>: @unchecked Sendable {
  private let lock = NSLock()
  private var continuation: CheckedContinuation<Value, Error>?
  private var result: Result<Value, Error>?

  func install(_ continuation: CheckedContinuation<Value, Error>) {
    let ready = lock.withLock { () -> Result<Value, Error>? in
      if let result { return result }
      self.continuation = continuation
      return nil
    }
    if let ready { continuation.resume(with: ready) }
  }

  func finish(_ outcome: Result<Value, Error>) {
    let waiter = lock.withLock { () -> CheckedContinuation<Value, Error>? in
      guard result == nil else { return nil }
      result = outcome
      defer { continuation = nil }
      return continuation
    }
    waiter?.resume(with: outcome)
  }
}

// MARK: - Task delegate

private final class FetchTaskDelegate: NSObject, URLSessionDataDelegate, @unchecked Sendable {
  struct Outcome: Sendable {
    let failure: HardenedFetchError?
    let transportError: Bool
    let response: URLResponse?
    let data: Data
    let truncated: Bool
    let peers: [HardenedFetchPeer]?
    let mimeType: String

    func result(requestedURL: URL) throws -> HardenedFetchResult {
      if let failure { throw failure }
      guard let http = response as? HTTPURLResponse else { throw HardenedFetchError.network }
      // A transport error after some bytes arrived is a truncated read only when the caller
      // asked for truncation; otherwise the payload is incomplete.
      if transportError && !truncated { throw HardenedFetchError.network }
      guard let peers, HardenedFetchPeer.allPublic(peers) else {
        throw HardenedFetchError.rejected(.blockedHost)
      }
      return HardenedFetchResult(
        data: data, response: http, finalURL: http.url ?? requestedURL,
        mimeType: mimeType, wasTruncated: truncated
      )
    }
  }

  private let policy: HardenedFetchPolicy
  private let metricsTimeout: TimeInterval
  private let peerObserver: HardenedURLFetcher.PeerObserver
  private let validateHop: @Sendable (URL) async throws -> URL

  private let lock = NSLock()
  private var continuation: CheckedContinuation<Outcome, Never>?
  private var redirects = 0
  private var failure: HardenedFetchError?
  private var response: URLResponse?
  private var mimeType: String
  private var buffer = Data()
  private var truncated = false
  private var stoppedAtCap = false
  private var completed = false
  private var transportError = false
  private var peers: [HardenedFetchPeer]?
  private var finished = false

  init(
    policy: HardenedFetchPolicy,
    metricsTimeout: TimeInterval,
    peerObserver: @escaping HardenedURLFetcher.PeerObserver,
    validateHop: @escaping @Sendable (URL) async throws -> URL
  ) {
    self.policy = policy
    self.metricsTimeout = metricsTimeout
    self.peerObserver = peerObserver
    self.validateHop = validateHop
    self.mimeType = policy.assumedMIMEType
  }

  func start(task: URLSessionDataTask, continuation: CheckedContinuation<Outcome, Never>) {
    lock.withLock { self.continuation = continuation }
    let deadline = policy.totalTimeout
    DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + deadline) { [weak self, weak task] in
      guard let self else { return }
      let timedOut = self.lock.withLock { () -> Bool in
        guard !self.completed, !self.finished else { return false }
        if self.failure == nil { self.failure = .timedOut }
        return true
      }
      if timedOut { task?.cancel() }
    }
    task.resume()
  }

  private func fail(_ error: HardenedFetchError, cancelling task: URLSessionTask) {
    lock.withLock { if failure == nil { failure = error } }
    task.cancel()
  }

  func urlSession(
    _ session: URLSession,
    task: URLSessionTask,
    willPerformHTTPRedirection response: HTTPURLResponse,
    newRequest request: URLRequest,
    completionHandler: @escaping @Sendable (URLRequest?) -> Void
  ) {
    let count = lock.withLock { () -> Int in
      redirects += 1
      return redirects
    }
    guard count <= policy.maximumRedirects else {
      completionHandler(nil)
      fail(.tooManyRedirects, cancelling: task)
      return
    }
    guard let url = request.url else {
      completionHandler(nil)
      fail(.rejected(.invalidURL), cancelling: task)
      return
    }
    let validateHop = self.validateHop
    Task {
      do {
        _ = try await validateHop(url)
        var next = request
        next.httpShouldHandleCookies = false
        next.setValue(nil, forHTTPHeaderField: "Authorization")
        next.setValue(nil, forHTTPHeaderField: "Cookie")
        completionHandler(next)
      } catch let error as HardenedFetchError {
        completionHandler(nil)
        self.fail(error, cancelling: task)
      } catch {
        completionHandler(nil)
        self.fail(.network, cancelling: task)
      }
    }
  }

  func urlSession(
    _ session: URLSession,
    dataTask: URLSessionDataTask,
    didReceive response: URLResponse,
    completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void
  ) {
    let verdict = lock.withLock { () -> HardenedFetchError? in
      self.response = response
      guard let http = response as? HTTPURLResponse else { return .network }
      guard (200...299).contains(http.statusCode) else { return .httpStatus(http.statusCode) }
      let type = (http.mimeType ?? policy.assumedMIMEType).lowercased()
      mimeType = type
      guard policy.accepts(mimeType: type) else { return .unsupportedContent(type) }
      if policy.oversizeBehavior == .fail, http.expectedContentLength > Int64(policy.maximumBytes) {
        return .tooLarge(limit: policy.maximumBytes)
      }
      if http.expectedContentLength > 0 {
        buffer.reserveCapacity(min(Int(http.expectedContentLength), policy.maximumBytes, 4 * 1_048_576))
      }
      return nil
    }
    if let verdict {
      lock.withLock { if failure == nil { failure = verdict } }
      completionHandler(.cancel)
    } else {
      completionHandler(.allow)
    }
  }

  func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
    let shouldCancel = lock.withLock { () -> Bool in
      guard failure == nil, !stoppedAtCap else { return true }
      let room = policy.maximumBytes - buffer.count
      if data.count <= room {
        buffer.append(data)
        return false
      }
      switch policy.oversizeBehavior {
      case .fail:
        failure = .tooLarge(limit: policy.maximumBytes)
      case .truncate:
        buffer.append(data.prefix(max(room, 0)))
        truncated = true
        stoppedAtCap = true
      }
      return true
    }
    if shouldCancel { dataTask.cancel() }
  }

  func urlSession(_ session: URLSession, task: URLSessionTask, didFinishCollecting metrics: URLSessionTaskMetrics) {
    let observed = peerObserver(metrics)
    lock.withLock { peers = observed }
    finishIfReady()
  }

  func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
    let waitForMetrics = lock.withLock { () -> Bool in
      completed = true
      if error != nil, !stoppedAtCap {
        // Ask Catbird semantics: bytes already read before a mid-stream failure are a
        // truncated page; with `.fail` the incomplete payload is rejected in `result`.
        transportError = true
        if policy.oversizeBehavior == .truncate, !buffer.isEmpty, failure == nil { truncated = true }
      }
      return peers == nil
    }
    if waitForMetrics {
      // Metrics normally arrive just before completion. If they never do, the peer is
      // unknown and the response is discarded.
      DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + metricsTimeout) { [weak self] in
        guard let self else { return }
        self.lock.withLock { if self.peers == nil { self.peers = [] } }
        self.finishIfReady()
      }
    }
    finishIfReady()
  }

  private func finishIfReady() {
    let ready = lock.withLock { () -> (CheckedContinuation<Outcome, Never>, Outcome)? in
      guard completed, peers != nil, !finished, let continuation else { return nil }
      finished = true
      self.continuation = nil
      let outcome = Outcome(
        failure: failure, transportError: transportError, response: response, data: buffer,
        truncated: truncated, peers: peers, mimeType: mimeType
      )
      return (continuation, outcome)
    }
    if let (continuation, outcome) = ready { continuation.resume(returning: outcome) }
  }
}
