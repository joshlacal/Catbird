#if os(iOS)
import AVFoundation
import CoreGraphics
import CoreMedia
import Foundation
import Nuke
import Petrel
import SwiftData
import SwiftUI
import Testing
import UIKit
@testable import Catbird

/// Benchmarks and correctness tests for the media, image, date, rich-text, and video
/// hot paths targeted by the 120Hz ProMotion performance hillclimb.
@MainActor
@Suite("Media and Image 120Hz Performance Benchmarks", .serialized)
struct MediaAndImagePerformanceTests {

  // MARK: - Timing Helper

  struct LatencyStats {
    let p50Microseconds: Double
    let p95Microseconds: Double
    let minMicroseconds: Double
    let maxMicroseconds: Double
  }

  private static func measureMicroseconds(
    warmup: Int = 4,
    iterations: Int = 20,
    _ block: () -> Void
  ) -> LatencyStats {
    for _ in 0..<warmup {
      block()
    }
    var samples: [Double] = []
    samples.reserveCapacity(iterations)
    let clock = ContinuousClock()
    for _ in 0..<iterations {
      let elapsed = clock.measure {
        block()
      }
      let us = Double(elapsed.components.seconds) * 1_000_000.0
        + Double(elapsed.components.attoseconds) / 1_000_000_000_000.0
      samples.append(us)
    }
    samples.sort()
    let p50Index = min(samples.count - 1, samples.count / 2)
    let p95Index = min(samples.count - 1, Int(Double(samples.count) * 0.95))
    return LatencyStats(
      p50Microseconds: samples[p50Index],
      p95Microseconds: samples[p95Index],
      minMicroseconds: samples.first ?? 0,
      maxMicroseconds: samples.last ?? 0
    )
  }

  private static func measureAsyncMicroseconds(
    warmup: Int = 2,
    iterations: Int = 10,
    _ block: () async throws -> Void
  ) async rethrows -> LatencyStats {
    for _ in 0..<warmup {
      try await block()
    }
    var samples: [Double] = []
    samples.reserveCapacity(iterations)
    let clock = ContinuousClock()
    for _ in 0..<iterations {
      let start = clock.now
      try await block()
      let elapsed = start.duration(to: clock.now)
      let us = Double(elapsed.components.seconds) * 1_000_000.0
        + Double(elapsed.components.attoseconds) / 1_000_000_000_000.0
      samples.append(us)
    }
    samples.sort()
    let p50Index = min(samples.count - 1, samples.count / 2)
    let p95Index = min(samples.count - 1, Int(Double(samples.count) * 0.95))
    return LatencyStats(
      p50Microseconds: samples[p50Index],
      p95Microseconds: samples[p95Index],
      minMicroseconds: samples.first ?? 0,
      maxMicroseconds: samples.last ?? 0
    )
  }

  // MARK: - (a) ImageRequestFactory + Synchronous Cache Lookup (500 Avatars & Thumbnails)

  @Test("Benchmark: ImageRequestFactory + synchronous memory-cache lookup for 500 avatars/thumbnails")
  func benchmarkImageRequestAndSyncCacheLookup500() throws {
    let pipeline = ImageLoadingManager.shared.pipeline
    let cache = pipeline.cache
    let renderer = UIGraphicsImageRenderer(size: CGSize(width: 24, height: 24))
    let syntheticImage = renderer.image { ctx in
      UIColor.systemTeal.setFill()
      ctx.fill(CGRect(x: 0, y: 0, width: 24, height: 24))
    }
    let container = ImageContainer(image: syntheticImage)

    var avatarURLs: [URL] = []
    var thumbURLs: [URL] = []
    avatarURLs.reserveCapacity(250)
    thumbURLs.reserveCapacity(250)

    for i in 0..<250 {
      let avatarURL = try #require(
        URL(string: "https://cdn.bsky.app/img/avatar/plain/did:plc:benchuser\(i % 40)/cid-\(i % 40)@jpeg")
      )
      let thumbURL = try #require(
        URL(string: "https://cdn.bsky.app/img/feed_thumbnail/plain/did:plc:benchuser\(i % 40)/thumb-\(i % 40)@jpeg")
      )
      avatarURLs.append(avatarURL)
      thumbURLs.append(thumbURL)

      if let avatarReq = ImageRequestFactory.avatar(avatarURL, pointSize: 48, scale: 3.0) {
        cache[avatarReq] = container
      }
      let thumbReq = ImageLoadingManager.thumbnailRequest(
        for: thumbURL,
        targetSize: CGSize(width: 320, height: 180)
      )
      cache[thumbReq] = container
    }

    var hitCount = 0
    let stats = Self.measureMicroseconds(warmup: 5, iterations: 25) {
      var hits = 0
      for i in 0..<250 {
        if let req = ImageRequestFactory.avatar(avatarURLs[i], pointSize: 48, scale: 3.0),
           cache[req]?.image != nil {
          hits &+= 1
        }
        let thumbReq = ImageLoadingManager.thumbnailRequest(
          for: thumbURLs[i],
          targetSize: CGSize(width: 320, height: 180)
        )
        if cache[thumbReq]?.image != nil {
          hits &+= 1
        }
      }
      hitCount = hits
    }

    #expect(hitCount == 500)
    print(
      String(
        format: "BENCH_RESULT [ImageRequest+SyncCache 500] p50=%.1f us p95=%.1f us min=%.1f us max=%.1f us",
        stats.p50Microseconds, stats.p95Microseconds, stats.minMicroseconds, stats.maxMicroseconds
      )
    )
  }

  // MARK: - (b) DateManager Formatting 1,000 Timestamps

  @Test("Benchmark: DateManager shortTimeAgoString formatting 1,000 timestamps")
  func benchmarkDateManager1000Timestamps() {
    let now = Date()
    let calendar = Calendar.current
    var dates: [Date] = []
    dates.reserveCapacity(1000)

    for i in 0..<1000 {
      switch i % 6 {
      case 0:
        dates.append(now.addingTimeInterval(-Double(i % 45))) // "now"
      case 1:
        dates.append(now.addingTimeInterval(-Double((i % 59) + 1) * 60)) // "1m"..."59m"
      case 2:
        dates.append(now.addingTimeInterval(-Double((i % 22) + 1) * 3600)) // "1h"..."22h"
      case 3:
        dates.append(calendar.date(byAdding: .day, value: -((i % 25) + 1), to: now) ?? now) // "1d"..."25d"
      case 4:
        dates.append(calendar.date(byAdding: .month, value: -((i % 10) + 1), to: now) ?? now) // "1mo"..."10mo"
      default:
        dates.append(calendar.date(byAdding: .year, value: -((i % 4) + 1), to: now) ?? now) // "1y"..."4y"
      }
    }

    // Correctness check across buckets before timing
    #expect(shortTimeAgoString(from: now) == "now")
    if let fiveMin = calendar.date(byAdding: .minute, value: -5, to: now) {
      #expect(shortTimeAgoString(from: fiveMin) == "5m")
    }
    if let fourHours = calendar.date(byAdding: .hour, value: -4, to: now) {
      #expect(shortTimeAgoString(from: fourHours) == "4h")
    }
    if let threeDays = calendar.date(byAdding: .day, value: -3, to: now) {
      #expect(shortTimeAgoString(from: threeDays) == "3d")
    }
    if let twoMonths = calendar.date(byAdding: .month, value: -2, to: now) {
      #expect(shortTimeAgoString(from: twoMonths) == "2mo")
    }
    if let oneYear = calendar.date(byAdding: .year, value: -1, to: now) {
      #expect(shortTimeAgoString(from: oneYear) == "1y")
    }

    var totalCodeUnits = 0
    let stats = Self.measureMicroseconds(warmup: 5, iterations: 25) {
      var chars = 0
      for date in dates {
        chars &+= shortTimeAgoString(from: date).utf8.count
      }
      totalCodeUnits = chars
    }

    #expect(totalCodeUnits >= 2000)
    print(
      String(
        format: "BENCH_RESULT [DateManager 1000 timestamps] p50=%.1f us p95=%.1f us min=%.1f us max=%.1f us",
        stats.p50Microseconds, stats.p95Microseconds, stats.minMicroseconds, stats.maxMicroseconds
      )
    )
  }

  // MARK: - (c) PostAttributedText / TappableTextView Rendering 200 Faceted Posts

  @Test("Benchmark: PostAttributedText & TappableTextView rendering/sizing 200 faceted posts")
  func benchmarkFacetedPostText200() async throws {
    let client = await ATProtoClient(baseURL: try #require(URL(string: "https://bench-text.invalid")))
    let appState = AppState(userDID: "did:plc:benchtext", client: client, regulatoryChecker: BenchNoAgePrompt())
    let scene = SceneNavigationContext(appState: appState, sceneID: UUID())
    defer {
      scene.invalidate()
      appState.cleanup()
    }

    let fontManager = FontManager()
    fontManager.lineSpacing = "tight"
    fontManager.dynamicTypeEnabled = false

    var facetedStrings: [AttributedString] = []
    facetedStrings.reserveCapacity(200)
    for i in 0..<200 {
      var attr = AttributedString(
        "Post #\(i): Shipping 120Hz ProMotion scrolling with @alice\(i % 12).bsky.social on #swiftui — details at https://catbird.blue/p/\(i) right now!"
      )
      if let mentionRange = attr.range(of: "@alice\(i % 12).bsky.social") {
        attr[mentionRange].link = URL(string: "mention://did%3Aplc%3Aalice\(i % 12)")
      }
      if let tagRange = attr.range(of: "#swiftui") {
        attr[tagRange].link = URL(string: "tag://swiftui")
      }
      if let urlRange = attr.range(of: "https://catbird.blue/p/\(i)") {
        attr[urlRange].link = URL(string: "https://catbird.blue/p/\(i)")
      }
      attr = attr.applyingPostBodyLinkAccent(highlightLinks: true, linkStyle: "color")
      facetedStrings.append(attr)
    }

    let font = UIFont.systemFont(ofSize: 16)
    let fontContext = EnvironmentValues().fontResolutionContext
    var totalHeight: CGFloat = 0

    // Measure TightLinkedPostText conversion + layout sizing (called repeatedly during cell sizing)
    let adapterStats = Self.measureMicroseconds(warmup: 3, iterations: 15) {
      var heightSum: CGFloat = 0
      for attr in facetedStrings {
        let nsText = TightLinkedPostText.makeText(
          attr,
          font: font,
          color: .label,
          kerning: 0.2,
          factor: 1.075,
          fontContext: fontContext
        )
        // Simulate initial + confirmation sizeThatFits passes during collection view layout
        heightSum += TightLinkedPostText.measuredHeight(for: nsText, width: 324)
        heightSum += TightLinkedPostText.measuredHeight(for: nsText, width: 324)
      }
      totalHeight = heightSum
    }

    #expect(totalHeight > 4000)

    // Measure hosted TappableTextView sizing across all 200 faceted posts
    let hostController = UIHostingController(
      rootView: TappableTextView(attributedString: facetedStrings[0], textSize: 16)
        .environment(appState)
        .environment(scene)
        .environment(\.fontManager, fontManager)
        .fixedSize(horizontal: false, vertical: true)
    )
    var hostedHeightSum: CGFloat = 0
    let hostedStats = Self.measureMicroseconds(warmup: 2, iterations: 8) {
      var sum: CGFloat = 0
      for attr in facetedStrings {
        hostController.rootView = TappableTextView(attributedString: attr, textSize: 16)
          .environment(appState)
          .environment(scene)
          .environment(\.fontManager, fontManager)
          .fixedSize(horizontal: false, vertical: true)
        sum += hostController.sizeThatFits(
          in: CGSize(width: 324, height: CGFloat.greatestFiniteMagnitude)
        ).height
      }
      hostedHeightSum = sum
    }

    #expect(hostedHeightSum > 2000)
    print(
      String(
        format: "BENCH_RESULT [PostAttributedText 200x2] p50=%.1f us p95=%.1f us | [TappableTextView 200] p50=%.1f us p95=%.1f us",
        adapterStats.p50Microseconds, adapterStats.p95Microseconds,
        hostedStats.p50Microseconds, hostedStats.p95Microseconds
      )
    )
  }

  // MARK: - (d) VideoAssetManager & VideoFeedPlayerPool Reuse

  @Test("Benchmark: VideoFeedPlayerPool 120-item scroll reuse + VideoAssetManager shared clip lookup")
  func benchmarkVideoPoolAndAssetReuse() async throws {
    let clipURL = try await Self.makeTinyMP4Clip()
    let cid = CIDString(CID.fromDAGCBOR(Data("bench-video-cid".utf8)))

    // 1. Measure VideoFeedPlayerPool sliding window over 120 items reusing 3 players
    let fixturePlayers = (0..<VideoFeedPlayerPool.poolSize).map { _ in BenchFixturePlayer() }
    let itemsByIndex = (0..<120).map { _ in BenchFixturePlayerItem() }
    let pool = VideoFeedPlayerPool(
      players: fixturePlayers,
      audioSession: BenchNoOpAudioSession()
    ) { url in
      let idx = Int(url.lastPathComponent) ?? 0
      return itemsByIndex[idx % itemsByIndex.count]
    }
    let sources: [(index: Int, url: URL)] = (0..<120).map {
      ($0, URL(fileURLWithPath: "/bench-video-pool/\($0)"))
    }

    let poolStats = Self.measureMicroseconds(warmup: 4, iterations: 20) {
      for active in 0..<120 {
        let sliceStart = max(0, active - 1)
        let sliceEnd = min(sources.count - 1, active + 1)
        pool.prewarm(activeIndex: active, items: Array(sources[sliceStart...sliceEnd]))
        pool.play(feedIndex: active)
      }
      pool.pauseAll()
    }
    pool.cleanup()
    #expect(pool.playbackState == .idle)

    // 2. Measure VideoAssetManager.prepareAsset across 40 VideoModels sharing the same clip URL
    //    (mirrors --feed-perf-content=videos where 120 posts reference the same local clip)
    let models = (0..<40).map { i in
      VideoModel(
        id: "bench-post-\(i)-\(UUID().uuidString)",
        url: clipURL,
        type: i.isMultiple(of: 2)
          ? .hlsStream(playlistURL: clipURL, cid: cid, aspectRatio: .init(width: 16, height: 9))
          : .bskyGif(playlistURL: clipURL, cid: cid, aspectRatio: .init(width: 16, height: 9)),
        aspectRatio: 16.0 / 9.0
      )
    }
    let assets = VideoAssetManager()
    async let firstLoad = assets.prepareAsset(for: models[0])
    async let secondLoad = assets.prepareAsset(for: models[1])
    let (first, second) = try await (firstLoad, secondLoad)
    #expect(first === second)

    await assets.prewarm(models[0])
    async let firstPlayback = assets.preparePlayer(for: models[0])
    async let secondPlayback = assets.preparePlayer(for: models[1])
    let (firstPlayer, secondPlayer) = try await (firstPlayback, secondPlayback)
    #expect(firstPlayer !== secondPlayer)
    #expect(firstPlayer.currentItem !== secondPlayer.currentItem)

    let assetStats = try await Self.measureAsyncMicroseconds(warmup: 1, iterations: 6) {
      for model in models {
        _ = try await assets.prepareAsset(for: model)
      }
    }

    print(
      String(
        format: "BENCH_RESULT [VideoFeedPlayerPool 120] p50=%.1f us p95=%.1f us | [VideoAssetManager 40 shared-URL] p50=%.1f us p95=%.1f us",
        poolStats.p50Microseconds, poolStats.p95Microseconds,
        assetStats.p50Microseconds, assetStats.p95Microseconds
      )
    )
  }

  @Test("Feed HLS startup waits for data without dropping preview caps")
  func hlsFeedPreviewWaitsForBuffer() {
    let url = URL(string: "https://example.invalid/video/playlist.m3u8?session=test")!
    let item = AVPlayerItem(url: url)
    let player = AVPlayer(playerItem: item)
    player.automaticallyWaitsToMinimizeStalling = false

    player.configureForFeedPreview()

    #expect(player.automaticallyWaitsToMinimizeStalling)
    #expect(player.isMuted)
    #expect(item.preferredForwardBufferDuration == 2)
    #expect(item.preferredPeakBitRate == 1_200_000)
    #expect(item.preferredMaximumResolution == CGSize(width: 960, height: 540))

    let localClip = AVPlayer(url: URL(fileURLWithPath: "/fixture/video.mp4"))
    localClip.configureForFeedPreview()
    #expect(!localClip.automaticallyWaitsToMinimizeStalling)
  }

  @Test("Correctness: Commit 9d84272b video/GIF autoplay, manual start, and fullscreen unmute/remute")
  func verifyAutoplayAndMuteSemantics() async throws {
    let coordinator = VideoCoordinator(observeLifecycle: false)
    let configuration = ModelConfiguration(isStoredInMemoryOnly: true)
    let container = try ModelContainer(for: AppSettingsModel.self, configurations: configuration)
    let settings = AppSettings()
    settings.initialize(with: container.mainContext, accountDID: "did:plc:mediafixture")
    settings.autoplayVideos = false
    coordinator.appSettings = settings
    #expect(!settings.autoplayVideos)

    let url = URL(fileURLWithPath: "/bench-video-semantics/clip.mp4")
    let cid = CIDString(CID.fromDAGCBOR(Data("semantics-cid".utf8)))
    let gifModel = VideoModel(
      id: "semantics-gif-\(UUID().uuidString)",
      url: url,
      type: .bskyGif(playlistURL: url, cid: cid, aspectRatio: nil),
      aspectRatio: 1.0
    )
    let videoModel1 = VideoModel(
      id: "semantics-vid-z-newer-\(UUID().uuidString)",
      url: url,
      type: .hlsStream(playlistURL: url, cid: cid, aspectRatio: nil),
      aspectRatio: 16.0 / 9.0
    )
    let videoModel2 = VideoModel(
      id: "semantics-vid-a-older-\(UUID().uuidString)",
      url: url,
      type: .hlsStream(playlistURL: url, cid: cid, aspectRatio: nil),
      aspectRatio: 16.0 / 9.0
    )

    let gifPlayer = BenchFixturePlayer()
    let vidPlayer1 = BenchFixturePlayer()
    let vidPlayer2 = BenchFixturePlayer()
    gifPlayer.replaceCurrentItem(with: BenchFixturePlayerItem())
    vidPlayer1.replaceCurrentItem(with: BenchFixturePlayerItem())
    vidPlayer2.replaceCurrentItem(with: BenchFixturePlayerItem())

    defer {
      coordinator.forceUnregister(gifModel.id)
      coordinator.forceUnregister(videoModel1.id)
      coordinator.forceUnregister(videoModel2.id)
    }

    coordinator.register(gifModel, player: gifPlayer)
    coordinator.register(videoModel1, player: vidPlayer1)
    coordinator.register(videoModel2, player: vidPlayer2)
    coordinator.updateVisibility(true, for: gifModel.id)
    coordinator.updateVisibility(true, for: videoModel1.id)
    coordinator.updateVisibility(true, for: videoModel2.id)

    try await Task.sleep(for: .milliseconds(30))

    // GIFs loop silently even when autoplayVideos is false; regular videos stay paused
    #expect(gifModel.isPlaying == true)
    #expect(videoModel1.isPlaying == false)
    #expect(videoModel2.isPlaying == false)

    // User manually starts videoModel1 with autoplay off -> must NOT be re-paused on update
    coordinator.forcePlayVideo(videoModel1.id)
    #expect(videoModel1.isPlaying == true)
    coordinator.autoplayPreferenceDidChange()
    try await Task.sleep(for: .milliseconds(30))
    #expect(videoModel1.isPlaying == true)

    // Enabling autoplayVideos keeps one top video playing + visible GIF playing
    settings.autoplayVideos = true
    coordinator.autoplayPreferenceDidChange()
    try await Task.sleep(for: .milliseconds(30))
    #expect(gifModel.isPlaying == true)
    #expect(videoModel1.isPlaying != videoModel2.isPlaying)

    // Let the older video autoplay before the newer row enters the viewport.
    let olderDate = Date(timeIntervalSince1970: 100)
    let newerDate = Date(timeIntervalSince1970: 200)
    coordinator.updateVisibility(false, for: videoModel1.id)
    coordinator.updateVisibility(true, for: videoModel2.id, postDate: olderDate)
    try await Task.sleep(for: .milliseconds(90))
    #expect(videoModel2.isPlaying)

    coordinator.updateVisibility(true, for: videoModel1.id, postDate: newerDate)
    try await Task.sleep(for: .milliseconds(30))
    #expect(videoModel1.isPlaying)
    #expect(!videoModel2.isPlaying)

    coordinator.updateVisibility(false, for: videoModel1.id)
    try await Task.sleep(for: .milliseconds(90))
    #expect(!videoModel1.isPlaying)
    #expect(videoModel2.isPlaying)

    // Fullscreen unmute & remute on dismiss
    #expect(videoModel1.isMuted == true)
    coordinator.setUnmuted(videoModel1.id, unmuted: true)
    #expect(videoModel1.isMuted == false)
    #expect(vidPlayer1.isMuted == false)
    coordinator.setUnmuted(videoModel1.id, unmuted: false)
    #expect(videoModel1.isMuted == true)
    #expect(vidPlayer1.isMuted == true)

    // Scrolling GIF offscreen pauses it after visibility debounce
    coordinator.updateVisibility(false, for: gifModel.id)
    try await Task.sleep(for: .milliseconds(90))
    #expect(gifModel.isPlaying == false)
  }

  @Test("Autoplay picks the visible video nearest the middle of the screen, not the newest post")
  func autoplayFollowsViewportCenter() async throws {
    let coordinator = VideoCoordinator(observeLifecycle: false)
    let configuration = ModelConfiguration(isStoredInMemoryOnly: true)
    let container = try ModelContainer(for: AppSettingsModel.self, configurations: configuration)
    let settings = AppSettings()
    settings.initialize(with: container.mainContext, accountDID: "did:plc:viewportfixture")
    settings.autoplayVideos = true
    coordinator.appSettings = settings

    let url = URL(fileURLWithPath: "/bench-video-viewport/clip.mp4")
    let cid = CIDString(CID.fromDAGCBOR(Data("viewport-cid".utf8)))
    func makeModel(_ name: String) -> VideoModel {
      VideoModel(
        id: "viewport-\(name)-\(UUID().uuidString)",
        url: url,
        type: .hlsStream(playlistURL: url, cid: cid, aspectRatio: nil),
        aspectRatio: 16.0 / 9.0
      )
    }
    let middleModel = makeModel("middle")
    let bottomModel = makeModel("bottom")
    let middlePlayer = BenchFixturePlayer()
    let bottomPlayer = BenchFixturePlayer()
    middlePlayer.replaceCurrentItem(with: BenchFixturePlayerItem())
    bottomPlayer.replaceCurrentItem(with: BenchFixturePlayerItem())

    let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 400, height: 800))
    let middleView = UIView(frame: CGRect(x: 0, y: 300, width: 400, height: 200))
    let bottomView = UIView(frame: CGRect(x: 0, y: 620, width: 400, height: 200))
    window.addSubview(middleView)
    window.addSubview(bottomView)
    window.isHidden = false

    defer {
      coordinator.forceUnregister(middleModel.id)
      coordinator.forceUnregister(bottomModel.id)
      window.isHidden = true
    }

    coordinator.register(middleModel, player: middlePlayer)
    coordinator.register(bottomModel, player: bottomPlayer)
    // The bottom post is newer, which used to win; the middle one is where the user is looking.
    coordinator.updateVisibility(
      true, for: middleModel.id, postDate: Date(timeIntervalSince1970: 100), anchor: middleView)
    coordinator.updateVisibility(
      true, for: bottomModel.id, postDate: Date(timeIntervalSince1970: 200), anchor: bottomView)
    try await Task.sleep(for: .milliseconds(30))
    #expect(middleModel.isPlaying)
    #expect(!bottomModel.isPlaying)

    // Scrolling the bottom row into the middle hands playback over.
    middleView.frame.origin.y = -60
    bottomView.frame.origin.y = 320
    coordinator.viewportDidScroll()
    try await Task.sleep(for: .milliseconds(30))
    #expect(bottomModel.isPlaying)
    #expect(!middleModel.isPlaying)

    // A small nudge toward the other row does not flip playback back.
    let distanceGap = VideoCoordinator.viewportCenterHysteresis / 2
    middleView.frame.origin.y = 300 - distanceGap
    bottomView.frame.origin.y = 300 + distanceGap * 2
    try await Task.sleep(for: .milliseconds(200))
    coordinator.viewportDidScroll()
    try await Task.sleep(for: .milliseconds(30))
    #expect(bottomModel.isPlaying)
  }

  // MARK: - Test Fixtures

  private struct BenchNoAgePrompt: AgeRegulatoryChecking {
    func preflight() async -> PlatformAgeSignal {
      PlatformAgeSignal(requirement: .none, ageBand: nil, significantChangeConsentRequired: false)
    }
    @MainActor
    func requestAgeBand(from viewController: UIViewController) async throws -> AgeBand? { nil }
  }

  private final class BenchNoOpAudioSession: VideoPlaybackAudioSession {
    func acquireVideoPlayback(owner: UUID) {}
    func releaseVideoPlayback(owner: UUID) {}
  }

  private final class BenchFixturePlayerItem: AVPlayerItem, @unchecked Sendable {
    override var status: AVPlayerItem.Status { .readyToPlay }
    override var duration: CMTime { CMTime(seconds: 4, preferredTimescale: 600) }
    override var loadedTimeRanges: [NSValue] { [] }
    init() {
      super.init(asset: AVMutableComposition(), automaticallyLoadedAssetKeys: [] as [String])
    }
  }

  private final class BenchFixturePlayer: AVPlayer, @unchecked Sendable {
    var storedItem: AVPlayerItem?
    var simulatedStatus: AVPlayer.TimeControlStatus = .paused
    override var currentItem: AVPlayerItem? { storedItem }
    override var timeControlStatus: AVPlayer.TimeControlStatus { simulatedStatus }
    override func replaceCurrentItem(with item: AVPlayerItem?) { storedItem = item }
    override func play() { simulatedStatus = .playing }
    override func playImmediately(atRate rate: Float) { simulatedStatus = .playing }
    override func pause() { simulatedStatus = .paused }
    override func seek(to time: CMTime) {}
    override func seek(
      to time: CMTime,
      toleranceBefore: CMTime,
      toleranceAfter: CMTime,
      completionHandler: @escaping @Sendable (Bool) -> Void
    ) {
      completionHandler(true)
    }
    override func addPeriodicTimeObserver(
      forInterval interval: CMTime,
      queue: DispatchQueue?,
      using block: @escaping @Sendable (CMTime) -> Void
    ) -> Any { NSObject() }
    override func removeTimeObserver(_ observer: Any) {}
  }

  private static func makeTinyMP4Clip() async throws -> URL {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("catbird-media-perf-tests", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let url = dir.appendingPathComponent("tiny-bench-clip.mp4")
    if FileManager.default.fileExists(atPath: url.path) { return url }

    let partial = dir.appendingPathComponent("tiny-bench-clip-\(UUID().uuidString).mp4")
    let width = 64, height = 64, frames = 6
    let writer = try AVAssetWriter(outputURL: partial, fileType: .mp4)
    let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
      AVVideoCodecKey: AVVideoCodecType.h264,
      AVVideoWidthKey: width,
      AVVideoHeightKey: height,
    ])
    input.expectsMediaDataInRealTime = false
    let adaptor = AVAssetWriterInputPixelBufferAdaptor(
      assetWriterInput: input,
      sourcePixelBufferAttributes: [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
        kCVPixelBufferWidthKey as String: width,
        kCVPixelBufferHeightKey as String: height,
      ]
    )
    writer.add(input)
    guard writer.startWriting() else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
    writer.startSession(atSourceTime: .zero)
    for frame in 0..<frames {
      while !input.isReadyForMoreMediaData {
        try await Task.sleep(for: .milliseconds(2))
      }
      var buffer: CVPixelBuffer?
      guard let pool = adaptor.pixelBufferPool,
            CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer) == kCVReturnSuccess,
            let buffer else {
        throw CocoaError(.fileWriteUnknown)
      }
      CVPixelBufferLockBaseAddress(buffer, [])
      if let base = CVPixelBufferGetBaseAddress(buffer) {
        memset(base, Int32(40 + frame * 10), CVPixelBufferGetBytesPerRow(buffer) * height)
      }
      CVPixelBufferUnlockBaseAddress(buffer, [])
      guard adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: 30)) else {
        throw writer.error ?? CocoaError(.fileWriteUnknown)
      }
    }
    input.markAsFinished()
    await writer.finishWriting()
    guard writer.status == .completed else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
    if !FileManager.default.fileExists(atPath: url.path) {
      try FileManager.default.moveItem(at: partial, to: url)
    }
    return url
  }
}
#endif
