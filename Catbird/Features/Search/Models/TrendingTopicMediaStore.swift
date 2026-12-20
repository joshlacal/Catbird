import Foundation
import Nuke
import Observation
import Petrel
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// Per-topic observation: one topic's preview arriving re-renders only the views showing that topic.
@MainActor @Observable
final class TopicPreviewSlot {
  var generation = 0
}

/// Account-owned raw preview cache. Only the presentation policy may extract image URLs.
@MainActor @Observable
final class TrendingTopicMediaStore {
  private struct Entry {
    let posts: [AppBskyFeedDefs.FeedViewPost]
    let quotedPosts: [String: AppBskyFeedDefs.PostView]
    let expiresAt: Date
    let generation: Int
  }
  private struct Selection {
    let generation: Int
    let token: TopicPreviewContextToken
    let preview: TrendingTopicPreview
  }
  @ObservationIgnored private var entries: [String: Entry] = [:]
  @ObservationIgnored private var slots: [String: TopicPreviewSlot] = [:]
  @ObservationIgnored private var selections: [String: Selection] = [:]
  @ObservationIgnored private var cachedPreparedMutedWords: (source: [MutedWord], prepared: TrendingTopicPreviewPolicy.PreparedMutedWords)?
  /// How long resolved trending thumbnails remain retained in account memory, matching
  /// the 15-minute feed-preview entry lifetime so returning to Search never flashes or reloads.
  static let retainedImageLifetime: TimeInterval = 900
  static let retainedImageCountLimit = 96
  static let retainedImageCostLimit = 12 * 1024 * 1024

  @ObservationIgnored private var retainedImages = TopicPreviewImageRetention<TrendingTopicImageRequests.Identity, Nuke.PlatformImage>(
    countLimit: TrendingTopicMediaStore.retainedImageCountLimit,
    costLimit: TrendingTopicMediaStore.retainedImageCostLimit,
    lifetime: TrendingTopicMediaStore.retainedImageLifetime
  )
  @ObservationIgnored private var entryGeneration = 0
  private(set) var revision = 0
  /// Subscribed labelers' definitions, keyed by the labeler set they were loaded for.
  @ObservationIgnored private var labelDefinitions: (labelers: String, definitions: ContentLabelDefinitionLookup.Definitions)?
  /// The only observed signal for definitions: it changes once per labeler set, so cards
  /// re-select their previews once instead of observing the definitions themselves.
  private(set) var labelDefinitionsGeneration = 0
  @ObservationIgnored private let gate = TopicPreviewRequestGate()
  @ObservationIgnored private var requests: [UUID: Task<Void, Never>] = [:]
  /// Requests admitted past the gate. Their fetch outlives the requesting card.
  @ObservationIgnored private var startedRequests: Set<UUID> = []
  @ObservationIgnored private var inFlightGeneratorPrefetchURIs: Set<String> = []
  @ObservationIgnored private var generatorPrefetchTasks: [UUID: Task<Void, Never>] = [:]
  @ObservationIgnored private var clusterTrendSampleURIs: [String: [ATProtocolURI]] = [:]
  @ObservationIgnored private var previewBatchInFlight: [String: Task<Void, Never>] = [:]
  @ObservationIgnored let prefetchCoordinator = TopicPreviewPrefetchCoordinator()
  /// Trend art is above-the-fold discovery content; warm it ahead of ordinary low-priority prefetch.
  @ObservationIgnored private let imagePrefetcher: ImagePrefetcher = {
    let prefetcher = ImagePrefetcher(pipeline: ImageLoadingManager.shared.pipeline, maxConcurrentRequestCount: 4)
    prefetcher.priority = .normal
    return prefetcher
  }()
  @ObservationIgnored private var imageOwnership = TopicPreviewImagePrefetchOwnership<ImageRequest, TrendingTopicImageRequests.Identity>()
  @ObservationIgnored private var lastLabelers: String?
  @ObservationIgnored private var graphObserver: NSObjectProtocol?
  @ObservationIgnored private var activityObserver: NSObjectProtocol?
  @ObservationIgnored private var inactivityObserver: NSObjectProtocol?
  @ObservationIgnored private var backgroundObserver: NSObjectProtocol?
  @ObservationIgnored private var memoryObserver: NSObjectProtocol?
  private(set) var canReusePrefetchedFeed = true
  private(set) var isActive = true
  @ObservationIgnored private var prefetchedLinksUsed: Set<String> = []
  /// Trend and trending-video lists per account, shared by Search and the timeline interstitial.
  @ObservationIgnored let lists: TrendingTopicListCache

  func labelDefinitions(for labelers: String) -> ContentLabelDefinitionLookup.Definitions? {
    labelDefinitions?.labelers == labelers ? labelDefinitions?.definitions : nil
  }

  func setLabelDefinitions(_ definitions: ContentLabelDefinitionLookup.Definitions, for labelers: String) {
    labelDefinitions = (labelers, definitions)
    labelDefinitionsGeneration += 1
  }

  func consumePrefetchedFeedReuse(for link: String) -> Bool {
    guard canReusePrefetchedFeed, prefetchedLinksUsed.count < 20 else { return false }
    return prefetchedLinksUsed.insert(link).inserted
  }

  init(lists: TrendingTopicListCache? = nil) {
    self.lists = lists ?? TrendingTopicListCache()
    graphObserver = NotificationCenter.default.addObserver(forName: NSNotification.Name("UserGraphChanged"),
      object: nil, queue: .main) { [weak self] _ in
        // Graph notifications may originate off the main actor. Delivery is on the main queue.
        MainActor.assumeIsolated { self?.invalidateForGraphChange() }
      }
    #if canImport(UIKit)
    setActive(UIApplication.shared.applicationState == .active)
    activityObserver = NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification,
      object: nil, queue: .main) { [weak self] _ in
        // Resume active state when returning from resign-active (Control Center / notification shade).
        MainActor.assumeIsolated { self?.setActive(true) }
      }
    inactivityObserver = NotificationCenter.default.addObserver(forName: UIApplication.willResignActiveNotification,
      object: nil, queue: .main) { [weak self] _ in
        MainActor.assumeIsolated { self?.setActive(false) }
      }
    backgroundObserver = NotificationCenter.default.addObserver(forName: UIApplication.didEnterBackgroundNotification,
      object: nil, queue: .main) { [weak self] _ in
        // Refresh viewer metadata and invalidate cached previews when entering background so external blocks/mutes are honored on next foreground.
        MainActor.assumeIsolated { self?.invalidateForSuspension() }
      }
    memoryObserver = NotificationCenter.default.addObserver(forName: UIApplication.didReceiveMemoryWarningNotification,
      object: nil, queue: .main) { [weak self] _ in
        MainActor.assumeIsolated { self?.retainedImages.removeAll() }
      }
    #endif
  }

  func setActive(_ active: Bool) {
    guard isActive != active else { return }
    // Close admission before cancellation; a late metadata response cannot reopen it.
    isActive = active
    if active {
      // Visible .task identities observe revision; departed surfaces retain no resume callbacks.
      prefetchCoordinator.setActive(true)
      revision += 1
    } else {
      prefetchCoordinator.setActive(false)
      cancelRequests()
      cancelPrefetches()
    }
  }

  deinit {
    for request in requests.values { request.cancel() }
    for task in generatorPrefetchTasks.values { task.cancel() }
    for task in previewBatchInFlight.values { task.cancel() }
    if let graphObserver { NotificationCenter.default.removeObserver(graphObserver) }
    if let activityObserver { NotificationCenter.default.removeObserver(activityObserver) }
    if let inactivityObserver { NotificationCenter.default.removeObserver(inactivityObserver) }
    if let backgroundObserver { NotificationCenter.default.removeObserver(backgroundObserver) }
    if let memoryObserver { NotificationCenter.default.removeObserver(memoryObserver) }
  }

  /// A mute, block or other graph change: drops previews and lists, including every stored trend
  /// list, since all of them predate it.
  func invalidateForGraphChange() {
    discardCachedContent()
    lists.invalidateIncludingDisk()
  }

  /// Leaving the foreground, or suspending or retiring the account: drops previews and lists, and
  /// refreshes stored trends on their next use. They stay on disk to paint the next launch.
  func invalidateForSuspension() {
    discardCachedContent()
    lists.invalidate()
  }

  private func discardCachedContent() {
    cancelRequests()
    cancelPrefetches()
    canReusePrefetchedFeed = false
    removeAllEntries()
    revision += 1
  }

  func invalidate(labelers: String) {
    guard lastLabelers != labelers else { return }
    lastLabelers = labelers
    labelDefinitions = nil
    cancelRequests()
    cancelPrefetches()
    // Trend actors and videos carry the labels of the labeler set they were fetched with.
    lists.invalidateIncludingDisk()
    removeAllEntries()
    revision += 1
  }

  func load(
    key: String,
    hydrate: (([AppBskyFeedDefs.FeedViewPost]) async -> [AppBskyFeedDefs.PostView])? = nil,
    fetch: @escaping () async throws -> [AppBskyFeedDefs.FeedViewPost]
  ) async {
    guard isActive, !Task.isCancelled else { return }
    let id = UUID()
    // Own direct row requests as well as metadata batches, so account suspension cancels both.
    let request = Task { [weak self] in
      guard let self else { return }
      await self.performLoad(id: id, key: key, hydrate: hydrate, fetch: fetch)
    }
    requests[id] = request
    defer {
      requests.removeValue(forKey: id)
      startedRequests.remove(id)
    }
    // A lazy card scrolling away or redrawing cancels its task. A request still queued at the
    // gate is dropped, but a started fetch completes and caches, so the card that reappears
    // finds the result instead of losing it and refetching. Invalidation still cancels both.
    await withTaskCancellationHandler {
      await request.value
    } onCancel: {
      Task { @MainActor [weak self] in self?.dropIfQueued(id) }
    }
  }

  private func dropIfQueued(_ id: UUID) {
    guard !startedRequests.contains(id) else { return }
    requests[id]?.cancel()
  }

  private func cancelRequests() {
    for request in requests.values { request.cancel() }
    for task in generatorPrefetchTasks.values { task.cancel() }
    for task in previewBatchInFlight.values { task.cancel() }
    generatorPrefetchTasks.removeAll()
    inFlightGeneratorPrefetchURIs.removeAll()
    previewBatchInFlight.removeAll()
  }

  func registerClusterTrendSampleURIs(_ uris: [ATProtocolURI], for key: String) {
    guard !key.isEmpty, !uris.isEmpty else { return }
    var seen = Set<String>()
    var bounded: [ATProtocolURI] = []
    bounded.reserveCapacity(min(10, uris.count))
    for uri in uris {
      let raw = uri.uriString()
      guard seen.insert(raw).inserted else { continue }
      bounded.append(uri)
      if bounded.count == 10 { break }
    }
    guard !bounded.isEmpty else { return }
    if clusterTrendSampleURIs.count >= 100 && clusterTrendSampleURIs[key] == nil {
      clusterTrendSampleURIs.removeAll(keepingCapacity: true)
    }
    clusterTrendSampleURIs[key] = bounded
  }

  func registerClusterTrends(_ trends: [ClusterTrendItem]) {
    for trend in trends {
      let uris = trend.resolvedSamplePostURIs
      if !uris.isEmpty {
        registerClusterTrendSampleURIs(uris, for: trend.resolvedFeedURIString)
      }
    }
  }

  func sampleURIs(for key: String) -> [ATProtocolURI] {
    clusterTrendSampleURIs[key] ?? []
  }

  func previewBatchTask(for cacheKey: String) -> Task<Void, Never>? {
    previewBatchInFlight[cacheKey]
  }

  func setPreviewBatchTask(_ task: Task<Void, Never>, for cacheKeys: [String]) {
    for key in cacheKeys {
      previewBatchInFlight[key] = task
    }
  }

  func clearPreviewBatchTask(for cacheKeys: [String]) {
    for key in cacheKeys {
      previewBatchInFlight.removeValue(forKey: key)
    }
  }

  /// Deduplicates candidate feed URIs against already-cached and in-flight prefetches,
  /// bounding each request to 25 URIs (a single `getFeedGenerators` batch).
  func beginGeneratorPrefetch(
    uris: [ATProtocolURI],
    alreadyCached: (String) -> Bool
  ) -> [ATProtocolURI] {
    guard isActive else { return [] }
    var batch: [ATProtocolURI] = []
    batch.reserveCapacity(min(uris.count, 25))
    var seen = Set<String>()
    for uri in uris {
      let key = uri.uriString()
      guard seen.insert(key).inserted,
            !alreadyCached(key),
            !inFlightGeneratorPrefetchURIs.contains(key)
      else { continue }
      batch.append(uri)
      if batch.count == 25 { break }
    }
    for uri in batch {
      inFlightGeneratorPrefetchURIs.insert(uri.uriString())
    }
    return batch
  }

  func registerGeneratorPrefetchTask(_ task: Task<Void, Never>, id: UUID) {
    generatorPrefetchTasks[id] = task
  }

  func finishGeneratorPrefetch(uris: [ATProtocolURI], taskID: UUID) {
    guard generatorPrefetchTasks.removeValue(forKey: taskID) != nil else { return }
    for uri in uris {
      inFlightGeneratorPrefetchURIs.remove(uri.uriString())
    }
  }

  private func performLoad(
    id: UUID,
    key: String,
    hydrate: (([AppBskyFeedDefs.FeedViewPost]) async -> [AppBskyFeedDefs.PostView])?,
    fetch: () async throws -> [AppBskyFeedDefs.FeedViewPost]
  ) async {
    guard isActive, !Task.isCancelled else { return }
    guard entries[key]?.expiresAt ?? .distantPast <= Date() else { return }
    let requestRevision = revision
    do {
      try await gate.acquire(key)
      defer { gate.release(key) }
      try Task.checkCancellation()
      guard isActive, revision == requestRevision else { return }
      guard entries[key]?.expiresAt ?? .distantPast <= Date() else { return }
      startedRequests.insert(id)
      let posts = try await fetch()
      try Task.checkCancellation()
      guard isActive, revision == requestRevision else { return }
      let quotedPosts = await hydrate?(posts) ?? []
      try Task.checkCancellation()
      guard isActive, revision == requestRevision else { return }
      cache(posts: posts, quotedPosts: quotedPosts, key: key, lifetime: 900)
    } catch is CancellationError {
      // Cancellation does not poison a later visible row's cache.
    } catch {
      guard isActive, !Task.isCancelled, revision == requestRevision else { return }
      // A failed preview remains a fully usable text topic; back navigation does not retry it.
      cache(posts: [], quotedPosts: [], key: key, lifetime: 60)
    }
  }

  private func cache(posts: [AppBskyFeedDefs.FeedViewPost], quotedPosts: [AppBskyFeedDefs.PostView], key: String, lifetime: TimeInterval) {
    let now = Date()
    for (expiredKey, entry) in entries where entry.expiresAt <= now { removeEntry(expiredKey) }
    if entries.count >= 20, let oldest = entries.min(by: { $0.value.expiresAt < $1.value.expiresAt })?.key {
      removeEntry(oldest)
    }
    var quotes: [String: AppBskyFeedDefs.PostView] = [:]
    for post in quotedPosts.prefix(TrendingTopicPreviewPolicy.maxHydratedQuotes) { quotes[post.uri.uriString()] = post }
    entryGeneration += 1
    entries[key] = Entry(posts: Array(posts.prefix(30)), quotedPosts: quotes,
      expiresAt: now.addingTimeInterval(lifetime), generation: entryGeneration)
    slot(for: key).generation += 1
  }

  /// Observers of a removed topic are notified; the next read observes a fresh slot.
  private func removeEntry(_ key: String) {
    entries.removeValue(forKey: key)
    selections.removeValue(forKey: key)
    slots.removeValue(forKey: key)?.generation += 1
  }

  private func removeAllEntries() {
    retainedImages.removeAll()
    entries.removeAll()
    selections.removeAll()
    cachedPreparedMutedWords = nil
    for slot in slots.values { slot.generation += 1 }
    slots.removeAll()
  }

  private func slot(for key: String) -> TopicPreviewSlot {
    if let slot = slots[key] { return slot }
    let slot = TopicPreviewSlot()
    slots[key] = slot
    return slot
  }

  func preview(key: String, context: TrendingTopicPreviewPolicy.Context) -> TrendingTopicPreview {
    _ = slot(for: key).generation
    var context = context
    context.quotedPosts = entries[key]?.quotedPosts ?? [:]
    return TrendingTopicPreviewPolicy.select(entries[key]?.posts ?? [], context: context)
  }

  func preparedMutedWords(
    for mutedWords: [MutedWord],
    now: Date = Date()
  ) -> TrendingTopicPreviewPolicy.PreparedMutedWords {
    if let cached = cachedPreparedMutedWords,
       cached.source == mutedWords,
       cached.prepared.nextExpiration.map({ now < $0 }) ?? true {
      return cached.prepared
    }
    let built = TrendingTopicPreviewPolicy.PreparedMutedWords(mutedWords, now: now)
    cachedPreparedMutedWords = (mutedWords, built)
    return built
  }

  func hasFreshEntry(for key: String, now: Date = Date()) -> Bool {
    guard let entry = entries[key] else { return false }
    return entry.expiresAt > now
  }

  func cachedSelection(key: String, token: TopicPreviewContextToken) -> TrendingTopicPreview? {
    guard let entry = entries[key],
          let selection = selections[key],
          selection.generation == entry.generation,
          selection.token == token else { return nil }
    return selection.preview
  }

  func entrySnapshot(
    for key: String
  ) -> (posts: [AppBskyFeedDefs.FeedViewPost], quotedPosts: [String: AppBskyFeedDefs.PostView], generation: Int)? {
    guard let entry = entries[key] else { return nil }
    return (entry.posts, entry.quotedPosts, entry.generation)
  }

  func storeSelectionIfCurrent(
    key: String,
    generation: Int,
    token: TopicPreviewContextToken,
    preview: TrendingTopicPreview
  ) {
    guard entries[key]?.generation == generation else { return }
    selections[key] = Selection(generation: generation, token: token, preview: preview)
  }

  /// Render path: selects once per cached response and context token, so scrolling past a
  /// trend card reuses the moderated preview instead of re-filtering up to thirty posts.
  func preview(
    key: String,
    token: TopicPreviewContextToken,
    context: () -> TrendingTopicPreviewPolicy.Context
  ) -> TrendingTopicPreview {
    _ = slot(for: key).generation
    guard let entry = entries[key] else { return TrendingTopicPreview() }
    if let selection = selections[key], selection.generation == entry.generation, selection.token == token {
      return selection.preview
    }
    var context = context()
    context.quotedPosts = entry.quotedPosts
    let preview = TrendingTopicPreviewPolicy.select(entry.posts, context: context)
    selections[key] = Selection(generation: entry.generation, token: token, preview: preview)
    return preview
  }

  func warmImages(
    _ preview: TrendingTopicPreview,
    participants: [TrendingTopicPreview.Participant]? = nil,
    displayScale: CGFloat,
    owner: TopicPreviewPrefetchOwner
  ) {
    guard isActive else { return }
    // Six topics, three static cards and three avatars each; never expand with scroll renders.
    let requests = TrendingTopicImageRequests.requests(for: preview, participants: participants ?? preview.participants,
      displayScale: displayScale)
    let additions = imageOwnership.append(requests, owner: owner,
      identity: TrendingTopicImageRequests.identity)
    imagePrefetcher.startPrefetching(with: additions)
    // Promote any thumbnails already decoded in Nuke's shared memory cache into account-owned
    // retention so browsing other feeds cannot evict Search's trending cards.
    for request in requests {
      let id = TrendingTopicImageRequests.identity(request)
      if retainedImages.value(for: id) == nil,
         let container = ImageLoadingManager.shared.pipeline.cache[request],
         !container.isPreview,
         let still = staticImage(container.image) {
        retainedImages.insert(still.image, for: id, cost: still.cost)
      }
    }
  }

  /// Called only for requests selected by the current moderated artwork, never to select media.
  /// Memory-only lookup avoids disk decode and an empty LazyImage state on the first frame.
  func image(for request: ImageRequest) -> Nuke.PlatformImage? {
    guard !request.options.contains(.disableMemoryCacheReads) else { return nil }
    if let image = retainedImages.value(for: TrendingTopicImageRequests.identity(request)) { return image }
    guard let container = ImageLoadingManager.shared.pipeline.cache[request], !container.isPreview else { return nil }
    return staticImage(container.image)?.image
  }
  /// No tasks are retained. Late image completion cannot repopulate an invalidated account.
  func retainImage(_ image: Nuke.PlatformImage, for request: ImageRequest, revision expectedRevision: Int) {
    guard isActive, revision == expectedRevision, !request.options.contains(.disableMemoryCacheWrites),
          let still = staticImage(image) else { return }
    retainedImages.insert(still.image, for: TrendingTopicImageRequests.identity(request), cost: still.cost)
  }

  private func staticImage(_ image: Nuke.PlatformImage) -> (image: Nuke.PlatformImage, cost: Int)? {
    #if os(macOS)
    guard let bitmap = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
    let still = Nuke.PlatformImage(cgImage: bitmap, size: image.size)
    #else
    guard let bitmap = image.cgImage else { return nil }
    let still = Nuke.PlatformImage(cgImage: bitmap, scale: image.scale, orientation: image.imageOrientation)
    #endif
    // Retain one bitmap only, without original GIF data, frames or container metadata.
    let (cost, overflow) = bitmap.bytesPerRow.multipliedReportingOverflow(by: bitmap.height)
    guard !overflow else { return nil }
    return (still, cost)
  }

  func cancelPrefetch(owner: TopicPreviewPrefetchOwner) {
    prefetchCoordinator.cancel(owner: owner)
    resetImagePrefetch(owner: owner)
  }

  func resetImagePrefetch(owner: TopicPreviewPrefetchOwner) {
    let unowned = imageOwnership.remove(owner: owner, identity: TrendingTopicImageRequests.identity)
    imagePrefetcher.stopPrefetching(with: unowned)
  }

  private func cancelPrefetches() {
    prefetchCoordinator.cancelAll()
    imagePrefetcher.stopPrefetching()
    imageOwnership.removeAll()
  }
}

/// Prefetch and display use identical resized requests so the shared pipeline can coalesce them.
@MainActor
enum TrendingTopicImageRequests {
  /// Matches frozen Nuke's TaskLoadImageKey, including ordered processor identities.
  struct Identity: Hashable {
    // periphery:ignore - read only through the synthesized Hashable conformance.
    let imageID: String?
    let cachePolicy: URLRequest.CachePolicy
    let allowsCellularAccess: Bool
    // periphery:ignore - read only through the synthesized Hashable conformance.
    let scale: Float
    // periphery:ignore - read only through the synthesized Hashable conformance.
    let thumbnail: ImageRequest.ThumbnailOptions?
    // periphery:ignore - read only through the synthesized Hashable conformance.
    let options: ImageRequest.Options
    // periphery:ignore - read only through the synthesized Hashable conformance.
    let processors: [AnyHashable]
  }

  static func identity(_ request: ImageRequest) -> Identity {
    let resource = request.urlRequest
    return Identity(imageID: request.imageId,
      cachePolicy: resource?.cachePolicy ?? .useProtocolCachePolicy,
      allowsCellularAccess: resource?.allowsCellularAccess ?? true,
      scale: (request.userInfo[.scaleKey] as? NSNumber)?.floatValue ?? 1,
      thumbnail: request.userInfo[.thumbnailKey] as? ImageRequest.ThumbnailOptions,
      options: request.options, processors: request.processors.map(\.hashableIdentifier))
  }

  static let cardSize = CGSize(width: 62, height: 72)
  static let avatarSize = CGSize(width: 26, height: 26)

  /// Priority is not part of the load identity, so visible rows raise a coalesced prefetch.
  static func request(_ url: URL, size: CGSize, displayScale: CGFloat, priority: ImageRequest.Priority = .low) -> ImageRequest {
    if let req = ImageRequestFactory.image(url, pointSize: size, scale: displayScale, contentMode: .aspectFill, priority: priority) {
      return req
    }
    let pixels = CGSize(width: size.width * displayScale, height: size.height * displayScale)
    return ImageRequest(url: url, processors: [
      ImageProcessors.Resize(size: pixels, unit: .pixels, contentMode: .aspectFill)
    ], priority: priority)
  }

  static func avatarRequest(_ url: URL, size: CGSize, displayScale: CGFloat, priority: ImageRequest.Priority = .low) -> ImageRequest {
    if let req = ImageRequestFactory.avatar(url, pointSize: size.width, scale: displayScale, contentMode: .aspectFill, priority: priority) {
      return req
    }
    return request(url, size: size, displayScale: displayScale, priority: priority)
  }

  static func requests(
    for preview: TrendingTopicPreview,
    participants: [TrendingTopicPreview.Participant]? = nil,
    displayScale: CGFloat
  ) -> [ImageRequest] {
    preview.media.prefix(3).map { request($0.url, size: cardSize, displayScale: displayScale, priority: .normal) }
      + (participants ?? preview.participants).prefix(3).map { avatarRequest($0.avatar, size: avatarSize, displayScale: displayScale, priority: .normal) }
  }
}

extension AppState {
  @MainActor
  var topicPreviewLabelers: String {
    ((try? preferencesManager.getLocalPreferences())?.labelers ?? []).map { $0.did.didString() }.sorted().joined(separator: ",")
  }

  @MainActor
  var topicPreviewAppliedLabelers: String {
    preferencesManager.appliedAcceptLabelerDIDs?.sorted().joined(separator: ",") ?? "unapplied"
  }

  @MainActor
  var topicPreviewLabelerScopeIsCurrent: Bool {
    guard let preferences = try? preferencesManager.getLocalPreferences() else { return false }
    return TrendingTopicPreviewPolicy.permitsLabelerScope(local: preferences.labelers.map { $0.did.didString() },
      applied: preferencesManager.appliedAcceptLabelerDIDs)
  }

  @MainActor
  func topicPreview(for link: String) -> TrendingTopicPreview {
    topicArtwork(for: link, actors: nil).preview
  }

  /// Moderated "who is chatting" avatars for a trend; empty whenever previews are not permitted.
  @MainActor
  func topicParticipants(for link: String, actors: [AppBskyActorDefs.ProfileViewBasic]) -> [TrendingTopicPreview.Participant] {
    topicArtwork(for: link, actors: actors).participants ?? []
  }

  @MainActor
  func loadTopicPreview(for link: String, sampleURIs: [ATProtocolURI]? = nil) async {
    guard trendingTopicMediaStore.isActive, !isAccountSwitchSuspended, appSettings.showTrendingTopics, topicPreviewLabelerScopeIsCurrent,
          (try? preferencesManager.getLocalPreferences()) != nil,
          let client = atProtoClient else { return }
    let clusterTrendID = ClusterTrendItem.parseTrendFeedURI(link)
    let globalFeedURI = clusterTrendID == nil ? TrendingTopicPreviewPolicy.feedURI(for: link) : nil
    guard clusterTrendID != nil || globalFeedURI != nil else { return }
    if let sampleURIs, clusterTrendID != nil, !sampleURIs.isEmpty {
      trendingTopicMediaStore.registerClusterTrendSampleURIs(sampleURIs, for: link)
    }
    let labelers = topicPreviewLabelers
    let viewerDID = userDID
    let cacheKey = labelers + "|" + link
    if let inFlightBatch = trendingTopicMediaStore.previewBatchTask(for: cacheKey) {
      await inFlightBatch.value
    }
    if trendingTopicMediaStore.labelDefinitions(for: labelers) != nil,
       trendingTopicMediaStore.hasFreshEntry(for: cacheKey) {
      return
    }
    await loadTopicPreviewLabelDefinitions(client: client)
    if trendingTopicMediaStore.hasFreshEntry(for: cacheKey) {
      return
    }
    await withTopicPreviewAccountOperation {
      await trendingTopicMediaStore.load(
        key: cacheKey,
        hydrate: { posts in
          await self.hydrateQuotedPreviewPosts(in: posts, client: client, viewerDID: viewerDID, labelers: labelers)
        },
        fetch: {
          try await self.fetchTopicPreviewPosts(
            link: link, sampleURIs: sampleURIs, client: client, viewerDID: viewerDID, labelers: labelers)
        }
      )
    }
  }

  /// Preview posts for one trend link: a cluster trend's samples or feed, else a Global trend feed.
  @MainActor
  private func fetchTopicPreviewPosts(
    link: String,
    sampleURIs: [ATProtocolURI]?,
    client: ATProtoClient,
    viewerDID: String,
    labelers: String
  ) async throws -> [AppBskyFeedDefs.FeedViewPost] {
    try Task.checkCancellation()
    guard trendingTopicMediaStore.isActive, !isAccountSwitchSuspended, userDID == viewerDID else {
      throw CancellationError()
    }
    if let trendID = ClusterTrendItem.parseTrendFeedURI(link) {
      return try await fetchClusterTrendPreviewPosts(
        trendID: trendID,
        candidateURIs: sampleURIs ?? trendingTopicMediaStore.sampleURIs(for: link),
        client: client,
        viewerDID: viewerDID,
        labelers: labelers
      )
    }
    guard let uri = TrendingTopicPreviewPolicy.feedURI(for: link) else { throw CancellationError() }
    return try await fetchGlobalTopicPreviewPosts(
      uri: uri,
      link: link,
      client: client,
      viewerDID: viewerDID,
      labelers: labelers
    )
  }

  /// Preview posts for a localized cluster trend: its sample posts when known, else its trend feed.
  @MainActor
  private func fetchClusterTrendPreviewPosts(
    trendID: String,
    candidateURIs: [ATProtocolURI],
    client: ATProtoClient,
    viewerDID: String,
    labelers: String
  ) async throws -> [AppBskyFeedDefs.FeedViewPost] {
    if !candidateURIs.isEmpty {
      let boundedURIs = Array(candidateURIs.prefix(10))
      let postsByURI = try await fetchHydratedPostsByURI(
        uris: boundedURIs,
        client: client,
        viewerDID: viewerDID,
        labelers: labelers
      )
      return LiveCatbirdIntelligenceService.assembleOrderedFeedViewPosts(
        orderedURIs: boundedURIs.map { $0.uriString() },
        hydratedPostsByURI: postsByURI
      )
    }
    let result = try await LiveCatbirdIntelligenceService.fetchClusterTrendFeedPosts(
      client: client,
      trendId: trendID,
      limit: 12
    )
    guard trendingTopicMediaStore.isActive, !isAccountSwitchSuspended, userDID == viewerDID,
      topicPreviewLabelers == labelers, topicPreviewLabelerScopeIsCurrent
    else { throw CancellationError() }
    return result.posts
  }

  /// Preview posts for a Global trend feed, reusing an already hydrated account feed when possible.
  @MainActor
  private func fetchGlobalTopicPreviewPosts(
    uri: ATProtocolURI,
    link: String,
    client: ATProtoClient,
    viewerDID: String,
    labelers: String
  ) async throws -> [AppBskyFeedDefs.FeedViewPost] {
    // Reuse an already hydrated account feed when it has the default labeler scope.
    // Custom labeler subscriptions need a new response with their accepted-labeler header.
    if labelers.isEmpty, trendingTopicMediaStore.consumePrefetchedFeedReuse(for: link),
      let cached = await getPrefetchedFeed(.feed(uri))
    {
      return Array(cached.posts.prefix(30))
    }
    try Task.checkCancellation()
    guard trendingTopicMediaStore.isActive, !isAccountSwitchSuspended,
      userDID == viewerDID
    else { throw CancellationError() }
    let (status, response) = try await BlueskyTopicsHeader.performFeed(feedURI: uri.uriString(), client: client) {
      try await client.app.bsky.feed.getFeed(input: .init(feed: uri, limit: 12))
    }
    guard trendingTopicMediaStore.isActive, !isAccountSwitchSuspended, userDID == viewerDID,
      topicPreviewLabelers == labelers, topicPreviewLabelerScopeIsCurrent
    else { throw CancellationError() }
    guard status == 200, let response else { throw FeedPreviewError.fetchFailed(status) }
    return response.feed
  }

  @MainActor
  private func hydrateQuotedPreviewPosts(
    in posts: [AppBskyFeedDefs.FeedViewPost],
    client: ATProtoClient,
    viewerDID: String,
    labelers: String
  ) async -> [AppBskyFeedDefs.PostView] {
    let uris = TrendingTopicPreviewPolicy.quotedPostURIs(in: posts)
    guard !uris.isEmpty, trendingTopicMediaStore.isActive, !Task.isCancelled, !isAccountSwitchSuspended,
          userDID == viewerDID, topicPreviewLabelers == labelers,
          topicPreviewLabelerScopeIsCurrent else { return [] }
    // Quote views omit thread-mute state. One bounded read resolves it under the same gate/header.
    let result = try? await client.app.bsky.feed.getPosts(input: .init(uris: uris))
    guard trendingTopicMediaStore.isActive, !Task.isCancelled, !isAccountSwitchSuspended, userDID == viewerDID,
          topicPreviewLabelers == labelers, topicPreviewLabelerScopeIsCurrent,
          let (status, response) = result, status == 200 else { return [] }
    return response?.posts ?? []
  }

  @MainActor
  private func fetchHydratedPostsByURI(
    uris: [ATProtocolURI],
    client: ATProtoClient,
    viewerDID: String,
    labelers: String
  ) async throws -> [String: AppBskyFeedDefs.PostView] {
    var deduplicated: [ATProtocolURI] = []
    var seen = Set<String>()
    for uri in uris {
      let raw = uri.uriString()
      if seen.insert(raw).inserted {
        deduplicated.append(uri)
      }
    }
    guard !deduplicated.isEmpty else { return [:] }
    var hydratedByURI: [String: AppBskyFeedDefs.PostView] = [:]
    hydratedByURI.reserveCapacity(deduplicated.count)
    for start in stride(from: 0, to: deduplicated.count, by: 25) {
      try Task.checkCancellation()
      guard trendingTopicMediaStore.isActive, !isAccountSwitchSuspended, userDID == viewerDID,
            topicPreviewLabelers == labelers, topicPreviewLabelerScopeIsCurrent else {
        throw CancellationError()
      }
      let chunk = Array(deduplicated[start..<min(start + 25, deduplicated.count)])
      let (status, output) = try await client.app.bsky.feed.getPosts(input: .init(uris: chunk))
      guard trendingTopicMediaStore.isActive, !isAccountSwitchSuspended, userDID == viewerDID,
            topicPreviewLabelers == labelers, topicPreviewLabelerScopeIsCurrent else {
        throw CancellationError()
      }
      guard (200..<300).contains(status), let output else {
        throw FeedPreviewError.fetchFailed(status)
      }
      for post in output.posts {
        hydratedByURI[post.uri.uriString()] = post
      }
    }
    return hydratedByURI
  }

  /// Custom labels block previews until their labeler definitions are known; one shared,
  /// account-scoped request (the feed's own cache) resolves them for every trend.
  @MainActor
  private func loadTopicPreviewLabelDefinitions(client: ATProtoClient) async {
    let labelers = topicPreviewLabelers
    guard trendingTopicMediaStore.labelDefinitions(for: labelers) == nil,
          let preferences = try? preferencesManager.getLocalPreferences() else { return }
    let viewerDID = userDID
    guard let definitions = try? await withTopicPreviewLabelerIO({
      try await ContentLabelDefinitionLookup.subscribedDefinitions(appState: self, preferences: preferences, client: client)
    }), userDID == viewerDID, topicPreviewLabelers == labelers else { return }
    trendingTopicMediaStore.setLabelDefinitions(definitions, for: labelers)
  }

  @MainActor
  private func withTopicPreviewLabelerIO(
    _ operation: @MainActor () async throws -> ContentLabelDefinitionLookup.Definitions
  ) async throws -> ContentLabelDefinitionLookup.Definitions? {
    var result: ContentLabelDefinitionLookup.Definitions?
    var failure: Error?
    await withTopicPreviewAccountOperation {
      do { result = try await operation() } catch { failure = error }
    }
    if let failure { throw failure }
    return result
  }

  @MainActor
  func topicPreviewPrefetchIdentity(links: [String]) -> String {
    "\(userDID)|\(topicPreviewLabelers)|\(topicPreviewAppliedLabelers)|\(trendingTopicMediaStore.revision)|"
      + TopicPreviewPrefetchCoordinator.boundedLinks(links).joined(separator: "|")
  }

  /// Preferred entry point: trend actors let avatars warm before any preview feed responds.
  @MainActor
  func prefetchTopicPreviews(trends: [AppBskyUnspeccedDefs.TrendView], displayScale: CGFloat, owner: TopicPreviewPrefetchOwner) {
    let actors = Dictionary(trends.map { ($0.link, $0.actors) }, uniquingKeysWith: { first, _ in first })
    prefetchTopicPreviews(links: trends.map(\.link), actors: actors, displayScale: displayScale, owner: owner)
  }

  /// Hydrates visible cluster trends in batched `getPosts` calls (`<=25` URIs per call)
  /// and runs the exact same moderation + Nuke bitmap retention pipeline as Global Trends.
  @MainActor
  func prefetchTopicPreviews(clusterTrends: [ClusterTrendItem], displayScale: CGFloat, owner: TopicPreviewPrefetchOwner) {
    trendingTopicMediaStore.registerClusterTrends(clusterTrends)
    guard trendingTopicMediaStore.isActive, !isAccountSwitchSuspended, appSettings.showTrendingTopics,
          topicPreviewLabelerScopeIsCurrent, (try? preferencesManager.getLocalPreferences()) != nil,
          let client = atProtoClient else { return }
    let links = TopicPreviewPrefetchCoordinator.boundedLinks(clusterTrends.map(\.resolvedFeedURIString))
    guard !links.isEmpty else { return }

    let viewerDID = userDID
    let labelers = topicPreviewLabelers
    let revision = trendingTopicMediaStore.revision
    let identity = topicPreviewPrefetchIdentity(links: links)

    let uncachedWithSamples = uncachedClusterTrendsWithSamples(clusterTrends, links: links, labelers: labelers)
    if !uncachedWithSamples.isEmpty {
      let batchKeys = uncachedWithSamples.map { labelers + "|" + $0.resolvedFeedURIString }
      let batchTask = Task { @MainActor [weak self] in
        guard let self else { return }
        defer { self.trendingTopicMediaStore.clearPreviewBatchTask(for: batchKeys) }
        await self.hydrateClusterTrendBatch(
          uncachedWithSamples,
          client: client,
          viewerDID: viewerDID,
          labelers: labelers,
          revision: revision
        )
      }
      trendingTopicMediaStore.setPreviewBatchTask(batchTask, for: batchKeys)
    }
    // Trends without sample posts ask Nest for moderated candidates instead of reading each trend feed.
    startServerTopicPreviewBatch(
      links: links,
      client: client,
      viewerDID: viewerDID,
      labelers: labelers,
      revision: revision
    )

    let coordinator = trendingTopicMediaStore.prefetchCoordinator
    let started = coordinator.start(owner: owner, identity: identity, links: links) { [weak self] link in
      guard let self, self.trendingTopicMediaStore.isActive, !Task.isCancelled else { return }
      await self.loadTopicPreview(for: link)
      guard self.trendingTopicMediaStore.isActive, !Task.isCancelled, !self.isAccountSwitchSuspended,
        self.userDID == viewerDID,
        self.topicPreviewLabelers == labelers, self.topicPreviewLabelerScopeIsCurrent,
        self.trendingTopicMediaStore.revision == revision
      else { return }
      let artwork = await self.preselectTopicArtworkOffMain(for: link, actors: [])
      guard self.trendingTopicMediaStore.isActive, !Task.isCancelled, !self.isAccountSwitchSuspended,
        self.userDID == viewerDID,
        self.topicPreviewLabelers == labelers, self.topicPreviewLabelerScopeIsCurrent,
        self.trendingTopicMediaStore.revision == revision
      else { return }
      self.trendingTopicMediaStore.warmImages(
        artwork.preview, participants: artwork.participants,
        displayScale: displayScale, owner: owner)
    }
    if started {
      trendingTopicMediaStore.resetImagePrefetch(owner: owner)
    }
  }

  /// True while a topic-preview operation started for this account, labeler set and store revision may still write.
  @MainActor
  private func topicPreviewScopeIsCurrent(viewerDID: String, labelers: String, revision: Int) -> Bool {
    trendingTopicMediaStore.isActive && !Task.isCancelled && !isAccountSwitchSuspended
      && userDID == viewerDID && topicPreviewLabelers == labelers
      && topicPreviewLabelerScopeIsCurrent && trendingTopicMediaStore.revision == revision
  }

  /// Bounded, de-duplicated cluster trends that have sample posts and no fresh or in-flight preview.
  @MainActor
  private func uncachedClusterTrendsWithSamples(
    _ clusterTrends: [ClusterTrendItem],
    links: [String],
    labelers: String
  ) -> [ClusterTrendItem] {
    let boundedLinkSet = Set(links)
    var seenLinks = Set<String>()
    return clusterTrends.filter { trend in
      let key = trend.resolvedFeedURIString
      guard boundedLinkSet.contains(key), seenLinks.insert(key).inserted else { return false }
      let cacheKey = labelers + "|" + key
      let hasFresh =
        trendingTopicMediaStore.labelDefinitions(for: labelers) != nil
        && trendingTopicMediaStore.hasFreshEntry(for: cacheKey)
      return !hasFresh
        && !trend.resolvedSamplePostURIs.isEmpty
        && trendingTopicMediaStore.previewBatchTask(for: cacheKey) == nil
    }
  }

  /// Hydrates every trend's sample posts in one batched request and caches each trend's ordered preview.
  @MainActor
  private func hydrateClusterTrendBatch(
    _ trends: [ClusterTrendItem],
    client: ATProtoClient,
    viewerDID: String,
    labelers: String,
    revision: Int
  ) async {
    guard topicPreviewScopeIsCurrent(viewerDID: viewerDID, labelers: labelers, revision: revision) else { return }
    await loadTopicPreviewLabelDefinitions(client: client)
    guard topicPreviewScopeIsCurrent(viewerDID: viewerDID, labelers: labelers, revision: revision) else { return }

    let perTrendSampleCap = min(8, max(4, 25 / max(1, trends.count)))
    let allSampleURIs = trends.flatMap { $0.resolvedSamplePostURIs.prefix(perTrendSampleCap) }
    await withTopicPreviewAccountOperation {
      do {
        let postsByURI = try await self.fetchHydratedPostsByURI(
          uris: allSampleURIs,
          client: client,
          viewerDID: viewerDID,
          labelers: labelers
        )
        for trend in trends {
          guard self.topicPreviewScopeIsCurrent(viewerDID: viewerDID, labelers: labelers, revision: revision) else {
            return
          }
          let cacheKey = labelers + "|" + trend.resolvedFeedURIString
          guard !self.trendingTopicMediaStore.hasFreshEntry(for: cacheKey) else { continue }
          let ordered = trend.resolvedSamplePostURIs.prefix(perTrendSampleCap).map { $0.uriString() }
          let assembled = LiveCatbirdIntelligenceService.assembleOrderedFeedViewPosts(
            orderedURIs: ordered,
            hydratedPostsByURI: postsByURI
          )
          await self.trendingTopicMediaStore.load(
            key: cacheKey,
            hydrate: { posts in
              await self.hydrateQuotedPreviewPosts(in: posts, client: client, viewerDID: viewerDID, labelers: labelers)
            },
            fetch: { assembled }
          )
        }
      } catch is CancellationError {
        // Cancellation never poisons the preview cache.
      } catch {
        for trend in trends {
          guard self.trendingTopicMediaStore.isActive, !Task.isCancelled,
            self.trendingTopicMediaStore.revision == revision
          else { return }
          let cacheKey = labelers + "|" + trend.resolvedFeedURIString
          await self.trendingTopicMediaStore.load(key: cacheKey) {
            throw error
          }
        }
      }
    }
  }

  /// Asks Nest once for moderated preview candidates for every visible trend that has no fresh,
  /// in-flight or sample-backed preview. A trend Nest cannot serve keeps its own per-trend path,
  /// because `loadTopicPreview` waits for this batch and then finds no cached entry.
  @MainActor
  private func startServerTopicPreviewBatch(
    links: [String],
    client: ATProtoClient,
    viewerDID: String,
    labelers: String,
    revision: Int
  ) {
    let requests = serverTopicPreviewRequests(links: links, labelers: labelers)
    guard !requests.isEmpty else { return }
    let batchKeys = requests.map { labelers + "|" + $0.link }
    let batchTask = Task { @MainActor [weak self] in
      guard let self else { return }
      defer { self.trendingTopicMediaStore.clearPreviewBatchTask(for: batchKeys) }
      await self.hydrateServerTopicPreviewBatch(
        requests,
        client: client,
        viewerDID: viewerDID,
        labelers: labelers,
        revision: revision
      )
    }
    trendingTopicMediaStore.setPreviewBatchTask(batchTask, for: batchKeys)
  }

  /// Bounded, de-duplicated trend links Nest serves and this account has no fresh or in-flight preview for.
  @MainActor
  private func serverTopicPreviewRequests(links: [String], labelers: String) -> [TrendTopicPreviewCandidates.Request] {
    var requests: [TrendTopicPreviewCandidates.Request] = []
    var seenFeeds = Set<String>()
    for link in links {
      guard let feed = TrendTopicPreviewCandidates.requestFeedURI(for: link), seenFeeds.insert(feed).inserted else {
        continue
      }
      let cacheKey = labelers + "|" + link
      guard !trendingTopicMediaStore.hasFreshEntry(for: cacheKey),
        trendingTopicMediaStore.previewBatchTask(for: cacheKey) == nil
      else { continue }
      // Localized trends with known sample posts hydrate those samples directly.
      if ClusterTrendItem.parseTrendFeedURI(link) != nil, !trendingTopicMediaStore.sampleURIs(for: link).isEmpty {
        continue
      }
      requests.append(TrendTopicPreviewCandidates.Request(link: link, feed: feed))
      if requests.count == TrendTopicPreviewCandidates.maxFeedsPerRequest { break }
    }
    return requests
  }

  /// Fetches Nest's candidates, hydrates all of them under the viewer's session in batched
  /// `getPosts` calls, and caches each served trend's ordered preview. Nothing is cached for a
  /// trend Nest marks unavailable, or when Nest or hydration fails, so those trends fall back.
  @MainActor
  private func hydrateServerTopicPreviewBatch(
    _ requests: [TrendTopicPreviewCandidates.Request],
    client: ATProtoClient,
    viewerDID: String,
    labelers: String,
    revision: Int
  ) async {
    guard topicPreviewScopeIsCurrent(viewerDID: viewerDID, labelers: labelers, revision: revision) else { return }
    await loadTopicPreviewLabelDefinitions(client: client)
    guard topicPreviewScopeIsCurrent(viewerDID: viewerDID, labelers: labelers, revision: revision) else { return }

    await withTopicPreviewAccountOperation {
      guard
        let outcomes = try? await TrendTopicPreviewCandidates.fetch(feeds: requests.map(\.feed), client: client),
        self.topicPreviewScopeIsCurrent(viewerDID: viewerDID, labelers: labelers, revision: revision)
      else { return }
      let served = TrendTopicPreviewCandidates.servedLinks(requests, outcomes: outcomes)
      guard !served.isEmpty else { return }
      let candidateURIs = served.flatMap(\.uris).compactMap { try? ATProtocolURI(uriString: $0) }
      guard
        let postsByURI = try? await self.fetchHydratedPostsByURI(
          uris: candidateURIs,
          client: client,
          viewerDID: viewerDID,
          labelers: labelers
        )
      else { return }
      for entry in served {
        guard self.topicPreviewScopeIsCurrent(viewerDID: viewerDID, labelers: labelers, revision: revision) else {
          return
        }
        let cacheKey = labelers + "|" + entry.link
        guard !self.trendingTopicMediaStore.hasFreshEntry(for: cacheKey) else { continue }
        let assembled = LiveCatbirdIntelligenceService.assembleOrderedFeedViewPosts(
          orderedURIs: entry.uris,
          hydratedPostsByURI: postsByURI
        )
        await self.trendingTopicMediaStore.load(
          key: cacheKey,
          hydrate: { posts in
            await self.hydrateQuotedPreviewPosts(in: posts, client: client, viewerDID: viewerDID, labelers: labelers)
          },
          fetch: { assembled }
        )
      }
    }
  }

  @MainActor
  func prefetchTopicPreviews(
    links: [String],
    actors: [String: [AppBskyActorDefs.ProfileViewBasic]] = [:],
    displayScale: CGFloat,
    owner: TopicPreviewPrefetchOwner
  ) {
    guard trendingTopicMediaStore.isActive, !isAccountSwitchSuspended, appSettings.showTrendingTopics, topicPreviewLabelerScopeIsCurrent else { return }
    let links = TopicPreviewPrefetchCoordinator.boundedLinks(links)
    let viewerDID = userDID
    let labelers = topicPreviewLabelers
    let revision = trendingTopicMediaStore.revision
    let identity = topicPreviewPrefetchIdentity(links: links)
    if (try? preferencesManager.getLocalPreferences()) != nil, let client = atProtoClient {
      startServerTopicPreviewBatch(
        links: links,
        client: client,
        viewerDID: viewerDID,
        labelers: labelers,
        revision: revision
      )
    }
    let started = trendingTopicMediaStore.prefetchCoordinator.start(owner: owner, identity: identity, links: links) { [weak self] link in
      guard let self, self.trendingTopicMediaStore.isActive, !Task.isCancelled else { return }
      await self.loadTopicPreview(for: link)
      guard self.trendingTopicMediaStore.isActive, !Task.isCancelled, !self.isAccountSwitchSuspended, self.userDID == viewerDID,
            self.topicPreviewLabelers == labelers, self.topicPreviewLabelerScopeIsCurrent,
            self.trendingTopicMediaStore.revision == revision else { return }
      // Pre-evaluate preview selection off-main so launch warmup & scrolling hit the memoized
      // selection cache instead of folding muted words across 30 posts on the main thread.
      let artwork = await self.preselectTopicArtworkOffMain(for: link, actors: actors[link] ?? [])
      guard self.trendingTopicMediaStore.isActive, !Task.isCancelled, !self.isAccountSwitchSuspended, self.userDID == viewerDID,
            self.topicPreviewLabelers == labelers, self.topicPreviewLabelerScopeIsCurrent,
            self.trendingTopicMediaStore.revision == revision else { return }
      self.trendingTopicMediaStore.warmImages(artwork.preview, participants: artwork.participants,
        displayScale: displayScale, owner: owner)
    }
    // A running or completed batch with this identity already warmed these avatars.
    guard started else { return }
    trendingTopicMediaStore.resetImagePrefetch(owner: owner)
    // Trend actors arrive with getTrends; their avatars need no preview round trip.
    for link in links {
      let participants = topicParticipants(for: link, actors: actors[link] ?? [])
      guard !participants.isEmpty else { continue }
      trendingTopicMediaStore.warmImages(TrendingTopicPreview(), participants: participants,
        displayScale: displayScale, owner: owner)
    }
  }

  @MainActor
  func cancelTopicPreviewPrefetch(owner: TopicPreviewPrefetchOwner) {
    trendingTopicMediaStore.cancelPrefetch(owner: owner)
  }

  /// Synchronously seeds a lightweight title/description placeholder for a trending topic
  /// and returns its resolved feed generator `ATProtocolURI` if known without network I/O.
  @MainActor
  @discardableResult
  func seedTrendingFeedPlaceholder(for trend: AppBskyUnspeccedDefs.TrendView) -> ATProtocolURI? {
    guard let uri = TrendingTopicPreviewPolicy.feedURI(for: trend.link) else { return nil }
    let trimmedDisplayName = trend.displayName.trimmingCharacters(in: .whitespacesAndNewlines)
    let title = trimmedDisplayName.isEmpty ? trend.topic : trimmedDisplayName
    let description = TrendingTopicPresentation.description(for: trend)
    feedGeneratorInfoCache.seedPlaceholder(
      FeedGeneratorPlaceholder(displayName: title, description: description),
      forFeedURI: uri.uriString()
    )
    return uri
  }

  /// Synchronously seeds a title/description placeholder for a localized cluster trend feed
  /// (`at://did:web:intel.catbird.blue/app.bsky.feed.generator/trend-<id>`) and returns its URI.
  @MainActor
  @discardableResult
  func seedClusterTrendFeedPlaceholder(for trend: ClusterTrendItem) -> ATProtocolURI? {
    guard let uri = trend.resolvedFeedURI else { return nil }
    let title = trend.resolvedDisplayName
    let description = TrendingTopicPresentation.description(for: trend)
    feedGeneratorInfoCache.seedPlaceholder(
      FeedGeneratorPlaceholder(displayName: title, description: description),
      forFeedURI: uri.uriString()
    )
    return uri
  }

  @MainActor
  func seedTrendingFeedPlaceholders(_ trends: [AppBskyUnspeccedDefs.TrendView]) {
    for trend in trends {
      _ = seedTrendingFeedPlaceholder(for: trend)
    }
  }

  /// Seeds lightweight placeholders synchronously and prefetches full `GeneratorView`
  /// metadata for all trending topic feeds in a single batched `getFeedGenerators` call.
  @MainActor
  func prefetchTrendingFeedGenerators(for trends: [AppBskyUnspeccedDefs.TrendView]) {
    guard !trends.isEmpty else { return }
    seedTrendingFeedPlaceholders(trends)
    guard trendingTopicMediaStore.isActive,
          !isAccountSwitchSuspended,
          appSettings.showTrendingTopics,
          let client = atProtoClient
    else { return }

    let candidateURIs = trends.compactMap { TrendingTopicPreviewPolicy.feedURI(for: $0.link) }
    let missingURIs = trendingTopicMediaStore.beginGeneratorPrefetch(
      uris: candidateURIs,
      alreadyCached: { [weak self] uriString in
        self?.feedGeneratorInfoCache.generator(for: uriString) != nil
      }
    )
    guard !missingURIs.isEmpty else { return }

    let viewerDID = userDID
    let taskID = UUID()
    let task = Task { @MainActor [weak self] in
      defer {
        self?.trendingTopicMediaStore.finishGeneratorPrefetch(uris: missingURIs, taskID: taskID)
      }
      guard let self,
            !Task.isCancelled,
            self.trendingTopicMediaStore.isActive,
            !self.isAccountSwitchSuspended,
            self.userDID == viewerDID
      else { return }

      await self.withTopicPreviewAccountOperation {
        do {
          let (status, output) = try await client.app.bsky.feed.getFeedGenerators(
            input: .init(feeds: missingURIs)
          )
          guard !Task.isCancelled,
                self.trendingTopicMediaStore.isActive,
                !self.isAccountSwitchSuspended,
                self.userDID == viewerDID,
                status == 200,
                let feeds = output?.feeds
          else { return }
          self.feedGeneratorInfoCache.store(feeds)
        } catch {
          // Non-fatal: placeholder title/description remains cached and FeedScreen fetches on open.
        }
      }
    }
    trendingTopicMediaStore.registerGeneratorPrefetchTask(task, id: taskID)
  }
}
