#if os(iOS)
import Foundation
import OSLog
import Petrel
import QuartzCore
import SwiftUI
import Testing
import UIKit
@testable import Catbird

@MainActor
@Suite("FeedScrollingPerformanceTests", .serialized)
struct FeedScrollingPerformanceTests {
  private static let logger = Logger(subsystem: "blue.catbird.tests", category: "FeedScrollingPerf")

  private struct NoAgePrompt: AgeRegulatoryChecking {
    func preflight() async -> PlatformAgeSignal { .none }
    func requestAgeBand(from viewController: UIViewController) async throws -> AgeBand? { nil }
  }

  private struct Stats {
    let p50Us: Double
    let p95Us: Double
    let meanUs: Double
    let minUs: Double
    let maxUs: Double

    static func compute(_ samplesUs: [Double]) -> Stats {
      guard !samplesUs.isEmpty else {
        return Stats(p50Us: 0, p95Us: 0, meanUs: 0, minUs: 0, maxUs: 0)
      }
      let sorted = samplesUs.sorted()
      let p50Index = min(sorted.count - 1, max(0, Int(Double(sorted.count - 1) * 0.50)))
      let p95Index = min(sorted.count - 1, max(0, Int(Double(sorted.count - 1) * 0.95)))
      let mean = sorted.reduce(0, +) / Double(sorted.count)
      return Stats(
        p50Us: sorted[p50Index],
        p95Us: sorted[p95Index],
        meanUs: mean,
        minUs: sorted.first ?? 0,
        maxUs: sorted.last ?? 0
      )
    }
  }

  private static func microseconds(_ duration: Duration) -> Double {
    let c = duration.components
    return Double(c.seconds) * 1_000_000.0 + Double(c.attoseconds) / 1_000_000_000_000.0
  }

  private static func report(_ name: String, samplesUs: [Double], itemCount: Int = 1) -> Stats {
    let stats = Stats.compute(samplesUs)
    let perItemP50 = itemCount > 0 ? stats.p50Us / Double(itemCount) : stats.p50Us
    let line = String(
      format: "[PERF] %@: p50=%.1fµs p95=%.1fµs mean=%.1fµs min=%.1fµs max=%.1fµs (per-item p50=%.2fµs, n=%d)",
      name, stats.p50Us, stats.p95Us, stats.meanUs, stats.minUs, stats.maxUs, perItemP50, samplesUs.count
    )
    print(line)
    logger.notice("\(line, privacy: .public)")
    return stats
  }

  // MARK: - Deterministic Synthetic Fixture Builders

  private static func makeAppState(_ label: String) async throws -> AppState {
    let client = await ATProtoClient(baseURL: try #require(URL(string: "https://\(label).invalid")))
    return AppState(userDID: "did:plc:\(label)", client: client, regulatoryChecker: NoAgePrompt())
  }

  private static func makeFacetedFeedPosts(count: Int) throws -> [AppBskyFeedPost] {
    var posts: [AppBskyFeedPost] = []
    posts.reserveCapacity(count)
    let referenceDate = Date(timeIntervalSince1970: 1_730_000_000)

    for i in 0..<count {
      let hasEmojiPrefix = (i % 4 == 1)
      let hasCJKTag = (i % 6 == 2)
      let prefix = hasEmojiPrefix
        ? "👩🏽‍💻 Perf update #\(i) 🏳️‍🌈: check "
        : "Timeline benchmark post #\(i) covering 120Hz ProMotion frame pacing with "
      let mentionText = "@alice\(i % 25).bsky.social"
      let middle = " and read details at "
      let linkText = "https://catbird.blue/perf/\(i)"
      let suffixGap = " under "
      let tagValue = hasCJKTag ? "日本語\(i % 9)" : "catbird\(i % 12)"
      let tagText = "#\(tagValue)"
      let tail = (i % 3 == 0)
        ? " while keeping layout caches warm across forward and reverse flings."
        : "!"

      let fullText = prefix + mentionText + middle + linkText + suffixGap + tagText + tail

      let mentionStart = prefix.utf8.count
      let mentionEnd = mentionStart + mentionText.utf8.count
      let linkStart = mentionEnd + middle.utf8.count
      let linkEnd = linkStart + linkText.utf8.count
      let tagStart = linkEnd + suffixGap.utf8.count
      let tagEnd = tagStart + tagText.utf8.count

      let facets: [AppBskyRichtextFacet] = [
        AppBskyRichtextFacet(
          index: .init(byteStart: mentionStart, byteEnd: mentionEnd),
          features: [
            .appBskyRichtextFacetMention(
              .init(did: try DID(didString: "did:plc:alice\(i % 25)"))
            )
          ]
        ),
        AppBskyRichtextFacet(
          index: .init(byteStart: linkStart, byteEnd: linkEnd),
          features: [
            .appBskyRichtextFacetLink(.init(uri: URI(uriString: linkText)))
          ]
        ),
        AppBskyRichtextFacet(
          index: .init(byteStart: tagStart, byteEnd: tagEnd),
          features: [
            .appBskyRichtextFacetTag(.init(tag: tagValue))
          ]
        ),
      ]

      posts.append(
        AppBskyFeedPost(
          text: fullText,
          entities: nil,
          facets: facets,
          reply: nil,
          embed: nil,
          langs: [LanguageCodeContainer(languageCode: "en")],
          labels: nil,
          tags: nil,
          createdAt: ATProtocolDate(date: referenceDate.addingTimeInterval(-Double(i * 180 + 120)))
        )
      )
    }
    return posts
  }

  private static func makeMixedTimelinePosts(count: Int, allNative: Bool = false) throws -> [CachedFeedViewPost] {
    let facetedRecords = try makeFacetedFeedPosts(count: count)
    let now = Date()
    var result: [CachedFeedViewPost] = []
    result.reserveCapacity(count)

    for i in 0..<count {
      let record = facetedRecords[i]
      let useFacets = (i % 2 == 0)
      let text = useFacets
        ? record.text
        : "Plain native post #\(i) with variable length: " + String(repeating: "smooth 120Hz scrolling ", count: 1 + (i % 6))
      let facets = useFacets ? record.facets : nil
      let isImageEmbed = !allNative && (i % 10 == 3)
      let isReply = !allNative && (i % 10 == 6)
      let isRepost = !allNative && (i % 10 == 9)
      let authorIndex = i % 32
      let isVerified = (authorIndex % 5 == 0)
      let authorDID = isVerified ? VerificationBadge.selfVerifiedDID : "did:plc:benchauthor\(authorIndex)"
      let displayName = (authorIndex % 11 == 0) ? "   " : "Author \(authorIndex)"

      let cached = try FeedRowTestPosts.cachedPost(
        text: text,
        likeCount: (i * 17) % 1400,
        displayName: displayName,
        withImageEmbed: isImageEmbed,
        asReply: isReply,
        asRepost: isRepost,
        facets: facets,
        postKey: "perfrow-\(i)",
        authorDID: authorDID,
        liked: (i % 7 == 0),
        reposted: (i % 13 == 0),
        handle: "author\(authorIndex).bsky.social",
        replyCount: i % 45,
        repostCount: (i * 3) % 120,
        createdAt: now.addingTimeInterval(-Double((i + 2) * 180 + 15))
      )
      result.append(cached)
    }
    return result
  }

  // MARK: - (a) Cold & Warm 400-Row NativeFeedRowPreparer + FeedRowLayoutStore Pass

  @Test("Benchmark (a): Cold and warm 400-row NativeFeedRowPreparer + FeedRowLayoutStore layout pass")
  func benchmarkColdAndWarm400RowPreparationAndLayout() async throws {
    let appState = try await Self.makeAppState("perf400prep")
    defer { appState.cleanup() }
    let sceneContext = SceneNavigationContext(appState: appState, sceneID: UUID())
    defer { sceneContext.invalidate() }

    let posts = try Self.makeMixedTimelinePosts(count: 400)
    let byID = Dictionary(uniqueKeysWithValues: posts.map { ($0.id, $0) })
    let signatures = byID.mapValues(FeedPostContentSignature.init)
    let postIDs = posts.map(\.id)
    let traits = UITraitCollection { t in
      t.horizontalSizeClass = .compact
      t.displayScale = 3.0
      t.preferredContentSizeCategory = .large
    }
    let width: CGFloat = 402
    let clock = ContinuousClock()

    var coldSamplesUs: [Double] = []
    var warmSamplesUs: [Double] = []

    for iteration in 0..<9 {
      let coordinator = NativeFeedRowCoordinator(
          navigationPath: .constant(CatbirdNavigationPath()),
        appState: appState,
        sceneContext: sceneContext,
        prepareBatch: { batch in NativeFeedRowPreparation.prepare(batch) }
      )
      coordinator.beginSnapshot(posts: byID, signatures: signatures, traits: traits)
      coordinator.didApplySnapshot()

      let settings = try #require(coordinator.preparer.delegate?.preparationSettings)
      let entries: [NativeFeedRowPreparation.Entry] = posts.map { cached in
        .classify(
          postID: cached.id,
          signature: signatures[cached.id]!,
          source: NativeFeedRowSupport.Entry(cached)
        )
      }
      let fullBatch = NativeFeedRowPreparation.Batch(
        id: iteration + 1,
        generation: coordinator.preparer.generation,
        width: width,
        settings: settings,
        entries: entries
      )

      // Measure COLD 400-row classify + text build + layout measurement pass
      let coldStart = clock.now
      let prepared = NativeFeedRowPreparation.prepare(fullBatch)
      for item in prepared {
        if let layout = item.layout {
          coordinator.layoutStore.insert(layout)
        }
      }
      let coldElapsed = Self.microseconds(coldStart.duration(to: clock.now))
      if iteration >= 2 { coldSamplesUs.append(coldElapsed) }
      #expect(prepared.count == 400)

      // Feed prepared results through preparer over all 400 IDs so coordinator caches are warm
      for chunkStart in stride(from: 0, to: postIDs.count, by: NativeFeedRowPreparation.batchSize) {
        let chunkEnd = min(postIDs.count, chunkStart + NativeFeedRowPreparation.batchSize)
        coordinator.prepareRows(forPostIDs: Array(postIDs[chunkStart..<chunkEnd]), boundsWidth: width)
        await coordinator.preparer.waitForPreparationForTesting()
      }

      let computedBeforeWarm = coordinator.layoutStore.computedOnCallCount
      let mainDecisionsBeforeWarm = coordinator.mainActorDecisionCount

      // Measure WARM 400-row lookup + content assembly + layout cache hit pass
      let warmStart = clock.now
      var nativeCount = 0
      var totalHeight: CGFloat = 0
      for id in postIDs {
        if let row = coordinator.nativeRow(forPostID: id),
           let content = coordinator.content(for: row, width: width) {
          nativeCount += 1
          totalHeight += content.layout.height
        }
      }
      let warmElapsed = Self.microseconds(warmStart.duration(to: clock.now))
      if iteration >= 2 { warmSamplesUs.append(warmElapsed) }

      #expect(nativeCount > 250)
      #expect(totalHeight > 20_000)
      #expect(coordinator.mainActorDecisionCount == mainDecisionsBeforeWarm)
      #expect(coordinator.layoutStore.computedOnCallCount == computedBeforeWarm)
    }

    let coldStats = Self.report("400-row COLD NativeFeedRowPreparation + Layout", samplesUs: coldSamplesUs, itemCount: 400)
    let warmStats = Self.report("400-row WARM Coordinator + FeedRowLayoutStore lookup", samplesUs: warmSamplesUs, itemCount: 400)
    #expect(coldStats.p50Us > 0)
    #expect(warmStats.p50Us < coldStats.p50Us)
  }

  // MARK: - (b) NativeFeedPostCell Configure + Reuse Pass Across 200 Mixed Posts

  @Test("Benchmark (b): NativeFeedPostCell configure + reuse + layout pass across 200 posts")
  func benchmarkNativeFeedPostCellConfigureAndReuse200() async throws {
    let appState = try await Self.makeAppState("perf200cell")
    defer { appState.cleanup() }
    let sceneContext = SceneNavigationContext(appState: appState, sceneID: UUID())
    defer { sceneContext.invalidate() }

    let posts = try Self.makeMixedTimelinePosts(count: 200, allNative: true)
    let byID = Dictionary(uniqueKeysWithValues: posts.map { ($0.id, $0) })
    let signatures = byID.mapValues(FeedPostContentSignature.init)
    let traits = UITraitCollection { t in
      t.horizontalSizeClass = .compact
      t.displayScale = 3.0
      t.preferredContentSizeCategory = .large
    }
    let width: CGFloat = 402

    let coordinator = NativeFeedRowCoordinator(
        navigationPath: .constant(CatbirdNavigationPath()),
      appState: appState,
      sceneContext: sceneContext
    )
    coordinator.beginSnapshot(posts: byID, signatures: signatures, traits: traits)
    coordinator.didApplySnapshot()
    for start in stride(from: 0, to: posts.count, by: NativeFeedRowPreparation.batchSize) {
      let end = min(posts.count, start + NativeFeedRowPreparation.batchSize)
      coordinator.prepareRows(forPostIDs: posts[start..<end].map(\.id), boundsWidth: width)
      await coordinator.preparer.waitForPreparationForTesting()
    }

    let typography = try #require(coordinator.typography)
    let rows: [NativeFeedRowCoordinator.Row] = try posts.map { post in
      try #require(coordinator.nativeRow(forPostID: post.id))
    }

    // Pool of 10 reusable cells, matching an onscreen 120Hz viewport
    let cellPool = (0..<10).map { _ in
      NativeFeedPostCell(frame: CGRect(x: 0, y: 0, width: width, height: 120))
    }
    let fittingSeed = UICollectionViewLayoutAttributes(forCellWith: IndexPath(item: 0, section: 0))
    fittingSeed.size = CGSize(width: width, height: 44)

    let clock = ContinuousClock()
    var passSamplesUs: [Double] = []

    for iteration in 0..<11 {
      let start = clock.now
      var heightSum: CGFloat = 0
      for (index, row) in rows.enumerated() {
        let cell = cellPool[index % cellPool.count]
        cell.prepareForReuse()
        if let content = coordinator.content(for: row, width: width) {
          cell.configure(
            content,
            typography: typography,
            actions: coordinator.actions(for: row),
            shadowUpdates: coordinator.shadowUpdates(for: row)
          )
          fittingSeed.size = CGSize(width: width, height: 44)
          let fitted = cell.preferredLayoutAttributesFitting(fittingSeed)
          cell.frame = CGRect(x: 0, y: 0, width: width, height: fitted.size.height)
          cell.layoutIfNeeded()
          heightSum += fitted.size.height
        }
      }
      let elapsedUs = Self.microseconds(start.duration(to: clock.now))
      if iteration >= 2 { passSamplesUs.append(elapsedUs) }
      #expect(heightSum > 15_000)
    }

    for cell in cellPool { cell.prepareForReuse() }
    let stats = Self.report("200-cell NativeFeedPostCell configure + reuse + layout", samplesUs: passSamplesUs, itemCount: 200)
    #expect(stats.p50Us > 0)
  }

  // MARK: - (c) BatchUpdateCoordinator & Diffable Snapshot Update Pass

  @Test("Benchmark (c): BatchUpdateCoordinator + 400-item diffable snapshot & TrendingInterstitial pass")
  func benchmarkBatchUpdateAndDiffableSnapshot() async throws {
    let appState = try await Self.makeAppState("perfsnapshot")
    defer { appState.cleanup() }
    let savedTopics = appState.appSettings.showTrendingTopics
    let savedVideos = appState.appSettings.showTrendingVideos
    defer {
      appState.appSettings.showTrendingTopics = savedTopics
      appState.appSettings.showTrendingVideos = savedVideos
    }
    appState.appSettings.showTrendingTopics = true
    appState.appSettings.showTrendingVideos = true

    let allPosts = try Self.makeMixedTimelinePosts(count: 420)
    let initialPosts = Array(allPosts.prefix(400))
    let host = try NativeFeedRowControllerHost(appState: appState, posts: initialPosts)
    defer { host.tearDown() }
    host.controller.enableUpdateDiagnostics()

    let clock = ContinuousClock()

    // 1. Initial 400-post snapshot apply
    let initialStart = clock.now
    await host.controller.performUpdate()
    host.window.layoutIfNeeded()
    host.controller.collectionView.layoutIfNeeded()
    let initialApplyUs = Self.microseconds(initialStart.duration(to: clock.now))
    _ = Self.report("Initial 400-post diffable snapshot apply", samplesUs: [initialApplyUs], itemCount: 400)

    // 2. Non-structural / no-op snapshot updates (e.g. cursor/cachedAt metadata changes)
    var noopSamplesUs: [Double] = []
    for i in 0..<11 {
      initialPosts[i % initialPosts.count].cursor = "cursor-\(i)"
      initialPosts[i % initialPosts.count].cachedAt = Date()
      let start = clock.now
      await host.controller.performUpdate()
      let elapsed = Self.microseconds(start.duration(to: clock.now))
      if i >= 2 { noopSamplesUs.append(elapsed) }
    }
    let skippedAfterNoop = try #require(host.controller.updateDiagnostics?.skippedSnapshots)
    #expect(skippedAfterNoop >= 11)
    _ = Self.report("400-post non-structural coalesced performUpdate (skipped apply)", samplesUs: noopSamplesUs, itemCount: 400)

    // 3. BatchUpdateCoordinator readiness check hot path (200 checks)
    let batchCoordinator = BatchUpdateCoordinator()
    batchCoordinator.resetStabilityTimer()
    try await Task.sleep(for: .milliseconds(60))
    var batchCheckSamplesUs: [Double] = []
    for i in 0..<11 {
      let start = clock.now
      var readyCount = 0
      for _ in 0..<200 {
        if batchCoordinator.isReady(for: .liveUpdate, collectionView: host.controller.collectionView) {
          readyCount += 1
        }
      }
      let elapsed = Self.microseconds(start.duration(to: clock.now))
      if i >= 2 { batchCheckSamplesUs.append(elapsed) }
      #expect(readyCount == 200)
    }
    _ = Self.report("200x BatchUpdateCoordinator.isReady check", samplesUs: batchCheckSamplesUs, itemCount: 200)

    // 4. TrendingInterstitialCell configure + layout pass (index-6 probeEntry path)
    let trends: [AppBskyUnspeccedDefs.TrendView] = (0..<6).map { idx in
      .init(
        topic: "topic-\(idx)",
        displayName: "Trending Topic #\(idx)",
        description: "High-velocity 120Hz ProMotion discussion around topic \(idx)",
        link: "/profile/did:plc:perf/feed/topic-\(idx)",
        startedAt: ATProtocolDate(date: Date(timeIntervalSince1970: 1_730_000_000)),
        postCount: (idx + 1) * 2_400,
        status: "hot",
        category: "technology",
        actors: []
      )
    }
    let trendingContent = TrendingFeedContent(trends: trends, videos: [])
    let sceneContext = SceneNavigationContext(appState: appState, sceneID: UUID())
    defer { sceneContext.invalidate() }
    TrendingInterstitialCell.clearSharedCardPoolsForTesting()
    defer { TrendingInterstitialCell.clearSharedCardPoolsForTesting() }

    _ = TrendingInterstitialCell.prepareFirstDisplay(
      .init(content: trendingContent, appState: appState, sceneContext: sceneContext),
      width: 402,
      traits: host.controller.collectionView.traitCollection
    )

    var trendingSamplesUs: [Double] = []
    for i in 0..<11 {
      let cell = TrendingInterstitialCell(frame: .zero)
      let start = clock.now
      cell.configure(.init(content: trendingContent, appState: appState, sceneContext: sceneContext))
      let height = cell.systemLayoutSizeFitting(
        CGSize(width: 402, height: 0),
        withHorizontalFittingPriority: .required,
        verticalFittingPriority: .fittingSizeLevel
      ).height
      cell.frame = CGRect(x: 0, y: 0, width: 402, height: height)
      cell.layoutIfNeeded()
      let elapsed = Self.microseconds(start.duration(to: clock.now))
      if i >= 2 { trendingSamplesUs.append(elapsed) }
      #expect(height > 0)
    }
    _ = Self.report("TrendingInterstitialCell dequeue + configure + layout (after warmup)", samplesUs: trendingSamplesUs, itemCount: 1)
  }

  // MARK: - (d) FeedPostTextBuilder Rich-Text Facet Building

  @Test("Benchmark (d): FeedPostTextBuilder 200 faceted posts + rich-text parity")
  func benchmarkFeedPostTextBuilder200FacetedPosts() throws {
    let posts = try Self.makeFacetedFeedPosts(count: 200)
    let fontManager = FontManager()
    let typography = FeedRowTypography.resolved(
      fontManager: fontManager,
      boldText: false,
      contentSize: .large
    )

    let clock = ContinuousClock()
    var buildSamplesUs: [Double] = []

    for iteration in 0..<11 {
      let start = clock.now
      var totalLength = 0
      for post in posts {
        let attr = FeedPostTextBuilder.build(
          post: post,
          typography: typography,
          linkStyle: .color,
          textColor: .label,
          linkColor: .systemBlue
        )
        totalLength &+= attr.length
      }
      let elapsed = Self.microseconds(start.duration(to: clock.now))
      if iteration >= 2 { buildSamplesUs.append(elapsed) }
      #expect(totalLength > 10_000)
    }

    let stats = Self.report("200-post FeedPostTextBuilder faceted build", samplesUs: buildSamplesUs, itemCount: 200)
    #expect(stats.p50Us > 0)

    // Verify exact link run parity against Petrel's reference facetsAsAttributedString
    for post in posts.prefix(24) {
      let built = FeedPostTextBuilder.build(
        post: post,
        typography: typography,
        linkStyle: .both,
        textColor: .label,
        linkColor: .systemBlue
      )
      let reference = post.facetsAsAttributedString
      #expect(built.string == post.text)

      var expectedRuns: [(NSRange, URL)] = []
      for run in reference.runs {
        if let url = run.link {
          let range = NSRange(run.range, in: reference)
          expectedRuns.append((range, url))
        }
      }

      var actualRuns: [(NSRange, URL)] = []
      built.enumerateAttribute(.feedLink, in: NSRange(location: 0, length: built.length)) { value, range, _ in
        if let url = value as? URL {
          actualRuns.append((range, url))
          #expect(built.attribute(.foregroundColor, at: range.location, effectiveRange: nil) as? UIColor == .systemBlue)
          #expect(built.attribute(.underlineStyle, at: range.location, effectiveRange: nil) as? Int == NSUnderlineStyle.single.rawValue)
        }
      }

      #expect(actualRuns.count == expectedRuns.count)
      for (actual, expected) in zip(actualRuns, expectedRuns) {
        #expect(actual.0 == expected.0)
        #expect(actual.1 == expected.1)
      }
    }
  }

  // MARK: - (e) AdaptiveFrameRateManager ProMotion Pacing Report

  @available(iOS 18.0, *)
  @Test("Benchmark (e): AdaptiveFrameRateManager ProMotion scroll frame rate check")
  func checkAdaptiveFrameRateManagerProMotion() {
    for velocity: CGFloat in [-3_000, -50, 50, 250, 750, 3_000] {
      let promotion = AdaptiveFrameRateManager.VelocityFrameRate.frameRate(for: velocity, isProMotion: true)
      #expect(promotion.minimum >= 80)
      #expect(promotion.maximum == 120)
      #expect(promotion.preferred == 120)

      let standard = AdaptiveFrameRateManager.VelocityFrameRate.frameRate(for: velocity, isProMotion: false)
      #expect(standard.minimum == 60)
      #expect(standard.maximum == 60)
      #expect(standard.preferred == 60)
    }
  }
}
#endif
