//
//  CatbirdHLSManifestPrioritizer.swift
//  Catbird
//

import AVFoundation
import Foundation
import Network
import ObjectiveC
import os

// MARK: - Bounded Manifest Cache

private struct HLSCachedManifest: Sendable {
  let data: Data
  let resolvedURL: URL
  let storedAt: Date
}

private struct HLSManifestCacheStore: Sendable {
  var entries: [URL: HLSCachedManifest] = [:]
  var accessOrder: [URL] = []

  mutating func value(for url: URL, now: Date, ttl: TimeInterval) -> HLSCachedManifest? {
    guard let entry = entries[url] else { return nil }
    if now.timeIntervalSince(entry.storedAt) >= ttl {
      entries.removeValue(forKey: url)
      accessOrder.removeAll { $0 == url }
      return nil
    }
    accessOrder.removeAll { $0 == url }
    accessOrder.append(url)
    return entry
  }

  mutating func store(_ manifest: HLSCachedManifest, for url: URL, maxEntries: Int) {
    entries[url] = manifest
    accessOrder.removeAll { $0 == url }
    accessOrder.append(url)
    while accessOrder.count > maxEntries {
      let evicted = accessOrder.removeFirst()
      entries.removeValue(forKey: evicted)
    }
  }

  mutating func removeAll() {
    entries.removeAll()
    accessOrder.removeAll()
  }
}

private struct HLSLoadingRequestBox: @unchecked Sendable {
  let request: AVAssetResourceLoadingRequest
}

// MARK: - AVAssetResourceLoaderDelegate Prioritizer

/// Intercepts inline Bluesky HLS multivariant `.m3u8` requests on unconstrained networks via a
/// custom URL scheme and reorders variants highest-bitrate-first so `AVPlayer` starts sharp on
/// segment 0.
///
/// Falls back transparently to the original unmodified HTTPS `.m3u8` URL on constrained networks
/// (Low Data Mode), unsatisfied paths, HTTP errors, or unrecognized/malformed playlist syntax.
final class CatbirdHLSManifestPrioritizer: NSObject, AVAssetResourceLoaderDelegate, @unchecked Sendable {
  static let shared = CatbirdHLSManifestPrioritizer()

  static let customHTTPSScheme = "catbird-hls-https"
  static let customHTTPScheme = "catbird-hls-http"
  private static let m3u8ContentType = "application/vnd.apple.mpegurl"
  private static let maxCachedManifests = 64
  private static let manifestCacheTTL: TimeInterval = 120
  private static var associatedDelegateKey: UInt8 = 0

  typealias ManifestFetcher = @Sendable (URL) async throws -> (Data, URLResponse)

  enum ResolutionOutcome: Equatable, Sendable {
    case prioritized(data: Data, resolvedURL: URL)
    case fallback(originalURL: URL)
  }

  private let logger = Logger(subsystem: "blue.catbird", category: "HLSManifestPrioritizer")
  private let pathMonitor: NWPathMonitor?
  private let monitorQueue = DispatchQueue(label: "blue.catbird.hls.path-monitor", qos: .utility)
  private let loaderQueue = DispatchQueue(label: "blue.catbird.hls.resource-loader", qos: .userInitiated)
  private let pathState: OSAllocatedUnfairLock<HLSNetworkPathSnapshot>
  private let cacheState = OSAllocatedUnfairLock(initialState: HLSManifestCacheStore())
  private let activeTasks = OSAllocatedUnfairLock<[ObjectIdentifier: Task<Void, Never>]>(initialState: [:])
  private let fetcher: ManifestFetcher
  private let eligibleURLPredicate: @Sendable (URL) -> Bool
  private let nowProvider: @Sendable () -> Date

  init(
    startMonitoring: Bool = true,
    initialPath: HLSNetworkPathSnapshot = .unsatisfied,
    eligibleURLPredicate: @escaping @Sendable (URL) -> Bool = {
      CatbirdHLSManifestPrioritizer.isBlueskyVideoHLSURL($0)
    },
    nowProvider: @escaping @Sendable () -> Date = { Date() },
    fetcher: @escaping ManifestFetcher = {
      try await CatbirdHLSManifestPrioritizer.defaultFetchManifest(url: $0)
    }
  ) {
    self.pathState = OSAllocatedUnfairLock(initialState: initialPath)
    self.eligibleURLPredicate = eligibleURLPredicate
    self.nowProvider = nowProvider
    self.fetcher = fetcher
    self.pathMonitor = startMonitoring ? NWPathMonitor() : nil
    super.init()

    if let pathMonitor {
      pathMonitor.pathUpdateHandler = { [weak self] path in
        self?.updatePathSnapshot(HLSNetworkPathSnapshot(path: path))
      }
      pathMonitor.start(queue: monitorQueue)
    }
  }

  deinit {
    pathMonitor?.cancel()
    let tasks = activeTasks.withLock { store -> [Task<Void, Never>] in
      let all = Array(store.values)
      store.removeAll()
      return all
    }
    for task in tasks {
      task.cancel()
    }
  }

  var currentPathSnapshot: HLSNetworkPathSnapshot {
    pathState.withLock { $0 }
  }

  func updatePathSnapshot(_ snapshot: HLSNetworkPathSnapshot) {
    pathState.withLock { $0 = snapshot }
  }

  func clearCache() {
    cacheState.withLock { $0.removeAll() }
  }

  func shouldPrioritize(url: URL) -> Bool {
    eligibleURLPredicate(url) && currentPathSnapshot.shouldPrioritizeHighestBitrate
  }

  /// Builds an `AVURLAsset` routed through the manifest prioritizer when `url` is an eligible
  /// HLS playlist and the current network path is unconstrained; otherwise returns a plain
  /// `AVURLAsset` pointing directly to the unmodified URL.
  func makeAsset(for url: URL, options: [String: Any]? = nil) -> AVURLAsset {
    guard shouldPrioritize(url: url), let customURL = Self.rewrittenURL(for: url) else {
      return AVURLAsset(url: url, options: options)
    }

    let asset = AVURLAsset(url: customURL, options: options)
    asset.resourceLoader.setDelegate(self, queue: loaderQueue)
    objc_setAssociatedObject(
      asset,
      &Self.associatedDelegateKey,
      self,
      .OBJC_ASSOCIATION_RETAIN_NONATOMIC
    )
    return asset
  }

  // MARK: - AVAssetResourceLoaderDelegate

  func resourceLoader(
    _ resourceLoader: AVAssetResourceLoader,
    shouldWaitForLoadingOfRequestedResource loadingRequest: AVAssetResourceLoadingRequest
  ) -> Bool {
    guard let requestedURL = loadingRequest.request.url,
      let originalURL = Self.originalURL(from: requestedURL)
    else {
      return false
    }

    guard shouldPrioritize(url: originalURL) else {
      Self.redirectToOriginal(loadingRequest, originalURL: originalURL)
      return true
    }

    let now = nowProvider()
    if let cached = cacheState.withLock({
      $0.value(for: originalURL, now: now, ttl: Self.manifestCacheTTL)
    }) {
      Self.fulfill(loadingRequest, with: cached.data, resolvedURL: cached.resolvedURL)
      return true
    }

    let requestKey = ObjectIdentifier(loadingRequest)
    let box = HLSLoadingRequestBox(request: loadingRequest)
    let task = Task(priority: .userInitiated) { [weak self] in
      guard let self else { return }
      defer {
        self.activeTasks.withLock { _ = $0.removeValue(forKey: requestKey) }
      }

      let outcome = await self.fetchAndPrioritizeManifest(for: originalURL)
      guard !Task.isCancelled else { return }

      self.loaderQueue.async {
        guard !box.request.isCancelled, !box.request.isFinished else { return }
        switch outcome {
        case .prioritized(let data, let resolvedURL):
          Self.fulfill(box.request, with: data, resolvedURL: resolvedURL)
        case .fallback(let targetURL):
          Self.redirectToOriginal(box.request, originalURL: targetURL)
        }
      }
    }

    activeTasks.withLock { $0[requestKey] = task }
    return true
  }

  func resourceLoader(
    _ resourceLoader: AVAssetResourceLoader,
    didCancel loadingRequest: AVAssetResourceLoadingRequest
  ) {
    let requestKey = ObjectIdentifier(loadingRequest)
    let cancelledTask = activeTasks.withLock { $0.removeValue(forKey: requestKey) }
    cancelledTask?.cancel()
  }

  /// Fetches, validates, and rewrites a multivariant playlist, returning `.fallback` on any HTTP,
  /// network, path-constraint, or syntax failure so callers transparently fall back.
  func fetchAndPrioritizeManifest(for originalURL: URL) async -> ResolutionOutcome {
    guard shouldPrioritize(url: originalURL) else {
      return .fallback(originalURL: originalURL)
    }

    let now = nowProvider()
    if let cached = cacheState.withLock({
      $0.value(for: originalURL, now: now, ttl: Self.manifestCacheTTL)
    }) {
      return .prioritized(data: cached.data, resolvedURL: cached.resolvedURL)
    }

    do {
      let (data, response) = try await fetcher(originalURL)
      guard !Task.isCancelled else { return .fallback(originalURL: originalURL) }

      if let httpResponse = response as? HTTPURLResponse,
        !(200...299).contains(httpResponse.statusCode)
      {
        logger.debug(
          "HLS manifest fetch HTTP \(httpResponse.statusCode); falling back to unmodified URL"
        )
        return .fallback(originalURL: originalURL)
      }

      let effectiveURL = response.url ?? originalURL
      guard let playlistText = String(data: data, encoding: .utf8),
        let rewritten = CatbirdHLSManifestRewriter.prioritize(
          playlistText,
          resolvingRelativeTo: effectiveURL
        ),
        let rewrittenData = rewritten.data(using: .utf8)
      else {
        logger.debug("HLS manifest unrecognized or malformed; falling back to unmodified URL")
        return .fallback(originalURL: originalURL)
      }

      let entry = HLSCachedManifest(
        data: rewrittenData,
        resolvedURL: effectiveURL,
        storedAt: nowProvider()
      )
      cacheState.withLock {
        $0.store(entry, for: originalURL, maxEntries: Self.maxCachedManifests)
      }
      return .prioritized(data: rewrittenData, resolvedURL: effectiveURL)
    } catch {
      if !(error is CancellationError) {
        logger.debug(
          "HLS manifest fetch failed (\(error.localizedDescription, privacy: .public)); falling back"
        )
      }
      return .fallback(originalURL: originalURL)
    }
  }
}

// MARK: - URL Scheme & Response Helpers

extension CatbirdHLSManifestPrioritizer {
  /// Returns `true` for inline Bluesky HLS playlist URLs (`video.bsky.app` / `video.cdn.bsky.app`).
  static func isBlueskyVideoHLSURL(_ url: URL) -> Bool {
    guard let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http",
      let host = url.host?.lowercased()
    else {
      return false
    }
    let matchesHost =
      host == "video.bsky.app"
      || host.hasSuffix(".video.bsky.app")
      || host == "video.cdn.bsky.app"
      || host.hasSuffix(".video.cdn.bsky.app")
    return matchesHost && url.pathExtension.lowercased() == "m3u8"
  }

  static func rewrittenURL(for originalURL: URL) -> URL? {
    guard var components = URLComponents(url: originalURL, resolvingAgainstBaseURL: false),
      let scheme = components.scheme?.lowercased()
    else {
      return nil
    }
    switch scheme {
    case "https": components.scheme = customHTTPSScheme
    case "http": components.scheme = customHTTPScheme
    default: return nil
    }
    return components.url
  }

  static func originalURL(from customURL: URL) -> URL? {
    guard var components = URLComponents(url: customURL, resolvingAgainstBaseURL: false),
      let scheme = components.scheme?.lowercased()
    else {
      return nil
    }
    switch scheme {
    case customHTTPSScheme: components.scheme = "https"
    case customHTTPScheme: components.scheme = "http"
    default: return nil
    }
    return components.url
  }

  private static func defaultFetchManifest(url: URL) async throws -> (Data, URLResponse) {
    var request = URLRequest(url: url)
    request.timeoutInterval = 8
    request.cachePolicy = .useProtocolCachePolicy
    return try await URLSession.shared.data(for: request)
  }

  private static func fulfill(
    _ loadingRequest: AVAssetResourceLoadingRequest,
    with data: Data,
    resolvedURL: URL
  ) {
    if let infoRequest = loadingRequest.contentInformationRequest {
      infoRequest.contentType = m3u8ContentType
      infoRequest.isByteRangeAccessSupported = true
      infoRequest.contentLength = Int64(data.count)
    }

    loadingRequest.response = HTTPURLResponse(
      url: resolvedURL,
      statusCode: 200,
      httpVersion: "HTTP/1.1",
      headerFields: [
        "Content-Type": m3u8ContentType,
        "Content-Length": "\(data.count)"
      ]
    )

    if let dataRequest = loadingRequest.dataRequest {
      let requestedOffset = Int(dataRequest.requestedOffset)
      if requestedOffset >= 0, requestedOffset < data.count {
        let availableCount = data.count - requestedOffset
        let responseLength =
          dataRequest.requestsAllDataToEndOfResource
          ? availableCount
          : min(availableCount, max(0, dataRequest.requestedLength))
        dataRequest.respond(with: data.subdata(in: requestedOffset..<(requestedOffset + responseLength)))
      }
    }

    loadingRequest.finishLoading()
  }

  private static func redirectToOriginal(
    _ loadingRequest: AVAssetResourceLoadingRequest,
    originalURL: URL
  ) {
    loadingRequest.redirect = URLRequest(url: originalURL)
    loadingRequest.response = HTTPURLResponse(
      url: originalURL,
      statusCode: 302,
      httpVersion: "HTTP/1.1",
      headerFields: ["Location": originalURL.absoluteString]
    )
    loadingRequest.finishLoading()
  }
}
