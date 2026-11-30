import Darwin
import Foundation
import Petrel
import SwiftData
import Testing

@testable import Catbird

@Suite("Feed Pipeline Performance", .serialized)
struct FeedPipelinePerformanceTests {

  #if os(iOS)
  @Test("Filtering reevaluates server embed presentation for the same record")
  @MainActor
  func filterReflectsUpdatedEmbed() throws {
    let plain = try FeedRowTestPosts.cachedPost().feedViewPost
    let withMedia = try FeedRowTestPosts.cachedPost(withImageEmbed: true).feedViewPost
    #expect(plain.post.cid == withMedia.post.cid)
    let settings = FeedTunerSettings(
      hideReplies: false, hideRepliesByUnfollowed: false, hideRepliesByLikeCount: nil,
      hideReposts: false, hideQuotePosts: false, hideNonPreferredLanguages: false,
      preferredLanguages: [], mutedUsers: [], blockedUsers: [],
      hideLinks: false, onlyTextPosts: false, onlyMediaPosts: true, hiddenPosts: [], currentUserDid: nil
    )
    let service = ContentFilterService()
    #expect(!service.shouldShowFeedViewPost(plain, settings: settings))
    #expect(service.shouldShowFeedViewPost(withMedia, settings: settings))
  }
  #endif

  // MARK: - Timing Harness

  struct Stats: Sendable {
    let name: String
    let iterations: Int
    let p50Micros: Double
    let p95Micros: Double
    let minMicros: Double
    let meanMicros: Double
  }

  private static func measureSync(
    _ name: String,
    warmup: Int = 3,
    iterations: Int = 15,
    block: () throws -> Void
  ) rethrows -> Stats {
    for _ in 0..<warmup {
      try block()
    }
    var samples: [Double] = []
    samples.reserveCapacity(iterations)
    for _ in 0..<iterations {
      let start = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
      try block()
      let end = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
      samples.append(Double(end &- start) / 1_000.0)
    }
    return summarize(name: name, samples: samples)
  }

  private static func measureAsync(
    _ name: String,
    warmup: Int = 3,
    iterations: Int = 15,
    block: () async throws -> Void
  ) async rethrows -> Stats {
    for _ in 0..<warmup {
      try await block()
    }
    var samples: [Double] = []
    samples.reserveCapacity(iterations)
    for _ in 0..<iterations {
      let start = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
      try await block()
      let end = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
      samples.append(Double(end &- start) / 1_000.0)
    }
    return summarize(name: name, samples: samples)
  }

  private static func summarize(name: String, samples: [Double]) -> Stats {
    let sorted = samples.sorted()
    let count = sorted.count
    let p50 = count > 0 ? sorted[count / 2] : 0
    let p95Index = min(max(0, count - 1), Int(Double(count) * 0.95))
    let p95 = count > 0 ? sorted[p95Index] : 0
    let minVal = sorted.first ?? 0
    let mean = count > 0 ? sorted.reduce(0, +) / Double(count) : 0
    let stats = Stats(
      name: name,
      iterations: count,
      p50Micros: p50,
      p95Micros: p95,
      minMicros: minVal,
      meanMicros: mean
    )
    let formatted = String(
      format: "FEED_PIPELINE_BENCH %@ p50=%.1fus p95=%.1fus min=%.1fus mean=%.1fus (n=%d)",
      name, p50, p95, minVal, mean, count
    )
    print(formatted)
    return stats
  }

  // MARK: - Deterministic Synthetic 400-Post Timeline Fixture

  private struct FixtureCorpus {
    let rawPosts: [AppBskyFeedDefs.FeedViewPost]
    let mutedWords: [MutedWord]
    let filterSettings: FeedTunerSettings
    let smartRules: [FeedFilterRule]
    let accountDID: String
  }

  private static func buildCorpus(count: Int = 400) throws -> FixtureCorpus {
    let accountDID = "did:plc:benchviewer000000000000"
    let baseEpoch = 1_750_000_000.0
    let labelerDID = try DID(didString: "did:plc:benchlabeler00000000000")

    let authors: [AppBskyActorDefs.ProfileViewBasic] = try (0..<40).map { idx in
      let didString = String(format: "did:plc:benchauthor%012d", idx)
      let isFollowed = idx % 3 != 0
      let viewer: AppBskyActorDefs.ViewerState? = isFollowed
        ? AppBskyActorDefs.ViewerState(
            muted: false,
            mutedByList: nil,
            blockedBy: false,
            blocking: nil,
            blockingByList: nil,
            following: try ATProtocolURI(
              uriString: "at://\(accountDID)/app.bsky.graph.follow/f\(idx)"
            ),
            followedBy: nil,
            knownFollowers: nil,
            activitySubscription: nil
          )
        : nil
      return AppBskyActorDefs.ProfileViewBasic(
        did: try DID(didString: didString),
        handle: try Handle(handleString: "author\(idx).bsky.social"),
        displayName: "Author \(idx)",
        pronouns: nil,
        avatar: nil,
        associated: nil,
        viewer: viewer,
        labels: nil,
        createdAt: nil,
        verification: nil,
        status: nil,
        debug: nil
      )
    }

    var rawPosts: [AppBskyFeedDefs.FeedViewPost] = []
    rawPosts.reserveCapacity(count)

    var index = 0
    while index < count {
      let author = authors[index % authors.count]
      let createdDate = Date(timeIntervalSince1970: baseEpoch - Double(index * 15))
      let timestamp = ATProtocolDate(date: createdDate)

      // Every 10th group is a 3-post self-thread (root + parent + reply; plus occasional root bump)
      if index % 10 == 0 && index + 2 < count {
        let rootURI = try ATProtocolURI(
          uriString: "at://\(author.did.didString())/app.bsky.feed.post/root-\(index)"
        )
        let rootCID = CIDString(CID.fromDAGCBOR(Data("cid-root-\(index)".utf8)))
        let rootRecord = AppBskyFeedPost(
          text: "Thread root \(index) discussing distributed protocol architecture and timeline rendering performance.",
          entities: nil,
          facets: nil,
          reply: nil,
          embed: nil,
          langs: [LanguageCodeContainer(languageCode: "en")],
          labels: nil,
          tags: ["atproto", "swift"],
          createdAt: ATProtocolDate(date: createdDate.addingTimeInterval(-60))
        )
        let rootPost = AppBskyFeedDefs.PostView(
          uri: rootURI,
          cid: rootCID,
          author: author,
          record: .knownType(rootRecord),
          embed: nil,
          bookmarkCount: 1,
          replyCount: 2,
          repostCount: 3,
          likeCount: 15,
          quoteCount: 0,
          indexedAt: ATProtocolDate(date: createdDate.addingTimeInterval(-60)),
          viewer: nil,
          labels: nil,
          threadgate: nil,
          debug: nil
        )

        let midURI = try ATProtocolURI(
          uriString: "at://\(author.did.didString())/app.bsky.feed.post/mid-\(index)"
        )
        let midCID = CIDString(CID.fromDAGCBOR(Data("cid-mid-\(index)".utf8)))
        let midReplyRef = AppBskyFeedPost.ReplyRef(
          root: ComAtprotoRepoStrongRef(uri: rootURI, cid: rootCID),
          parent: ComAtprotoRepoStrongRef(uri: rootURI, cid: rootCID)
        )
        let midRecord = AppBskyFeedPost(
          text: "Second post in thread \(index) with café accents and smooth 120Hz frame pacing details.",
          entities: nil,
          facets: nil,
          reply: midReplyRef,
          embed: nil,
          langs: [LanguageCodeContainer(languageCode: "en")],
          labels: nil,
          tags: nil,
          createdAt: ATProtocolDate(date: createdDate.addingTimeInterval(-30))
        )
        let midPost = AppBskyFeedDefs.PostView(
          uri: midURI,
          cid: midCID,
          author: author,
          record: .knownType(midRecord),
          embed: nil,
          bookmarkCount: 0,
          replyCount: 1,
          repostCount: 1,
          likeCount: 8,
          quoteCount: 0,
          indexedAt: ATProtocolDate(date: createdDate.addingTimeInterval(-30)),
          viewer: nil,
          labels: nil,
          threadgate: nil,
          debug: nil
        )

        let leafURI = try ATProtocolURI(
          uriString: "at://\(author.did.didString())/app.bsky.feed.post/leaf-\(index)"
        )
        let leafCID = CIDString(CID.fromDAGCBOR(Data("cid-leaf-\(index)".utf8)))
        let leafReplyRef = AppBskyFeedPost.ReplyRef(
          root: ComAtprotoRepoStrongRef(uri: rootURI, cid: rootCID),
          parent: ComAtprotoRepoStrongRef(uri: midURI, cid: midCID)
        )
        let leafRecord = AppBskyFeedPost(
          text: "Final reply \(index) wrapping up the self-thread with benchmarks and measurements.",
          entities: nil,
          facets: nil,
          reply: leafReplyRef,
          embed: nil,
          langs: [LanguageCodeContainer(languageCode: "en")],
          labels: nil,
          tags: nil,
          createdAt: timestamp
        )
        let leafPost = AppBskyFeedDefs.PostView(
          uri: leafURI,
          cid: leafCID,
          author: author,
          record: .knownType(leafRecord),
          embed: nil,
          bookmarkCount: 2,
          replyCount: 0,
          repostCount: 2,
          likeCount: 21,
          quoteCount: 0,
          indexedAt: timestamp,
          viewer: nil,
          labels: nil,
          threadgate: nil,
          debug: nil
        )

        // Emit root entry + triggering leaf entry so FeedTuner consolidates duplicate root threads
        rawPosts.append(
          AppBskyFeedDefs.FeedViewPost(
            post: rootPost, reply: nil, reason: nil, feedContext: "ctx-\(index)", reqId: "req-\(index)"
          )
        )
        rawPosts.append(
          AppBskyFeedDefs.FeedViewPost(
            post: midPost,
            reply: AppBskyFeedDefs.ReplyRef(
              root: .appBskyFeedDefsPostView(rootPost),
              parent: .appBskyFeedDefsPostView(rootPost),
              grandparentAuthor: nil
            ),
            reason: nil,
            feedContext: "ctx-\(index)",
            reqId: "req-\(index)"
          )
        )
        rawPosts.append(
          AppBskyFeedDefs.FeedViewPost(
            post: leafPost,
            reply: AppBskyFeedDefs.ReplyRef(
              root: .appBskyFeedDefsPostView(rootPost),
              parent: .appBskyFeedDefsPostView(midPost),
              grandparentAuthor: author
            ),
            reason: nil,
            feedContext: "ctx-\(index)",
            reqId: "req-\(index)"
          )
        )
        index += 3
        continue
      }

      let uri = try ATProtocolURI(
        uriString: "at://\(author.did.didString())/app.bsky.feed.post/post-\(index)"
      )
      let cid = CIDString(CID.fromDAGCBOR(Data("cid-post-\(index)".utf8)))

      // Include occasional muted keywords, Unicode text, tags, quotes, reposts, and labels
      let text: String
      var tags: [String]? = nil
      if index % 23 == 0 {
        text = "Breaking crypto giveaway spoiler alert in post \(index) right now!"
      } else if index % 17 == 0 {
        text = "Unicode check \(index): Spaziergang auf der Straße zum Café 🎉🌊日本語テスト"
        tags = ["travel", "photography"]
      } else {
        text = "Timeline post \(index) sharing thoughts on Swift concurrency, ProMotion 120Hz scrolling, and federated timelines across servers."
        if index % 5 == 0 {
          tags = ["swiftui", "iosdev"]
        }
      }

      var embed: AppBskyFeedDefs.PostViewEmbedUnion? = nil
      var recordEmbed: AppBskyFeedPost.AppBskyFeedPostEmbedUnion? = nil
      if index % 7 == 0 {
        let quotedAuthor = authors[(index + 5) % authors.count]
        let quotedURI = try ATProtocolURI(
          uriString: "at://\(quotedAuthor.did.didString())/app.bsky.feed.post/quoted-\(index)"
        )
        let quotedCID = CIDString(CID.fromDAGCBOR(Data("cid-quoted-\(index)".utf8)))
        let quotedPostRecord = AppBskyFeedPost(
          text: "Quoted context post \(index) referenced inline.",
          entities: nil,
          facets: nil,
          reply: nil,
          embed: nil,
          langs: [LanguageCodeContainer(languageCode: "en")],
          labels: nil,
          tags: nil,
          createdAt: ATProtocolDate(date: createdDate.addingTimeInterval(-300))
        )
        let viewRecord = AppBskyEmbedRecord.ViewRecord(
          uri: quotedURI,
          cid: quotedCID,
          author: quotedAuthor,
          value: .knownType(quotedPostRecord),
          labels: nil,
          replyCount: 1,
          repostCount: 2,
          likeCount: 9,
          quoteCount: 1,
          embeds: nil,
          indexedAt: ATProtocolDate(date: createdDate.addingTimeInterval(-300))
        )
        embed = .appBskyEmbedRecordView(
          AppBskyEmbedRecord.View(record: .appBskyEmbedRecordViewRecord(viewRecord))
        )
        recordEmbed = .appBskyEmbedRecord(
          AppBskyEmbedRecord(record: ComAtprotoRepoStrongRef(uri: quotedURI, cid: quotedCID))
        )
      }

      let labels: [ComAtprotoLabelDefs.Label]? = (index % 29 == 0)
        ? [
            ComAtprotoLabelDefs.Label(
              ver: 1,
              src: labelerDID,
              uri: URI(uriString: uri.uriString()),
              cid: cid,
              val: (index % 58 == 0) ? "porn" : "nudity",
              neg: nil,
              cts: timestamp,
              exp: nil,
              sig: nil
            )
          ]
        : nil

      let viewer: AppBskyFeedDefs.ViewerState? = (index % 20 == 0)
        ? AppBskyFeedDefs.ViewerState(
            repost: nil,
            like: try ATProtocolURI(uriString: "at://\(accountDID)/app.bsky.feed.like/like-\(index)"),
            bookmarked: index % 40 == 0,
            threadMuted: nil,
            replyDisabled: nil,
            embeddingDisabled: nil,
            pinned: nil,
            knownLikers: nil
          )
        : nil

      let record = AppBskyFeedPost(
        text: text,
        entities: nil,
        facets: nil,
        reply: nil,
        embed: recordEmbed,
        langs: [LanguageCodeContainer(languageCode: "en")],
        labels: nil,
        tags: tags,
        createdAt: timestamp
      )

      let postView = AppBskyFeedDefs.PostView(
        uri: uri,
        cid: cid,
        author: author,
        record: .knownType(record),
        embed: embed,
        bookmarkCount: index % 4,
        replyCount: index % 15,
        repostCount: index % 25,
        likeCount: (index % 90) + 1,
        quoteCount: index % 6,
        indexedAt: timestamp,
        viewer: viewer,
        labels: labels,
        threadgate: nil,
        debug: nil
      )

      let reason: AppBskyFeedDefs.FeedViewPostReasonUnion? = (index % 8 == 0)
        ? .appBskyFeedDefsReasonRepost(
            AppBskyFeedDefs.ReasonRepost(
              by: authors[(index + 2) % authors.count],
              uri: nil,
              cid: nil,
              indexedAt: ATProtocolDate(date: createdDate.addingTimeInterval(5))
            )
          )
        : nil

      rawPosts.append(
        AppBskyFeedDefs.FeedViewPost(
          post: postView,
          reply: nil,
          reason: reason,
          feedContext: "ctx-\(index)",
          reqId: "req-\(index)"
        )
      )
      index += 1
    }

    // 25 realistic muted words (content, hashtag, exclude-following, diacritics, phrases)
    let rawWordValues: [(String, [String], String?)] = [
      ("spoiler", ["content"], nil),
      ("crypto giveaway", ["content"], nil),
      ("#nftdrop", ["tag"], nil),
      ("airdrop", ["content", "tag"], "exclude-following"),
      ("wordle", ["content"], nil),
      ("connections puzzle", ["content"], nil),
      ("elon", ["content"], "exclude-following"),
      ("engagement bait", ["content"], nil),
      ("like and repost", ["content"], nil),
      ("follow back", ["content"], "exclude-following"),
      ("#promo", ["tag"], nil),
      ("#ad", ["tag"], nil),
      ("sponsored post", ["content"], nil),
      ("unpopular opinion", ["content"], "exclude-following"),
      ("hot take", ["content"], nil),
      ("breaking news alert", ["content"], nil),
      ("clickbait", ["content"], nil),
      ("betting odds", ["content"], nil),
      ("parlay", ["content", "tag"], nil),
      ("casino", ["content"], nil),
      ("onlyfans", ["content", "tag"], nil),
      ("telegram link", ["content"], nil),
      ("whatsapp group", ["content"], nil),
      ("dm for promo", ["content"], nil),
      ("fünfzig rabatt", ["content"], "exclude-following"),
    ]
    let mutedWords: [MutedWord] = rawWordValues.enumerated().map { idx, spec in
      MutedWord(
        id: "mw-\(idx)",
        value: spec.0,
        targets: spec.1,
        actorTarget: spec.2,
        expiresAt: nil
      )
    }

    let policy = ModerationPolicy(
      accountDID: accountDID,
      serverAdultContentEnabled: false,
      contentLabelPrefs: [
        ContentLabelPreference(labelerDid: nil, label: "porn", visibility: "hide"),
        ContentLabelPreference(labelerDid: nil, label: "nudity", visibility: "warn"),
      ],
      labelerDIDs: [labelerDID.didString()],
      labelerDefinitions: [:],
      isConfirmed: true
    )

    let settings = FeedTunerSettings(
      mutedWords: mutedWords,
      hideReplies: false,
      hideRepliesByUnfollowed: true,
      hideRepliesByLikeCount: 2,
      hideReposts: false,
      hideQuotePosts: false,
      hideNonPreferredLanguages: true,
      preferredLanguages: ["en"],
      mutedUsers: ["did:plc:benchauthor000000000039"],
      blockedUsers: ["did:plc:benchauthor000000000038"],
      hideLinks: false,
      onlyTextPosts: false,
      onlyMediaPosts: false,
      hiddenPosts: ["at://did:plc:benchauthor000000000001/app.bsky.feed.post/post-1"],
      currentUserDid: accountDID,
      moderationPolicy: policy
    )

    var smartRules: [FeedFilterRule] = []
    smartRules.reserveCapacity(8)
    for idx in 0..<8 {
      let roles: Set<FeedFilterActorRole> = (idx % 2 == 0) ? [.contentAuthor] : [.repostActor]
      let kinds: Set<FeedFilterPostKind> = (idx % 2 == 0) ? [.reply, .quote] : [.repost]
      let groups: [SemanticPredicateGroup] = (idx % 3 == 0)
        ? [SemanticPredicateGroup(alternatives: [.tone(.anger), .topic("politics")])]
        : []
      let action: FeedFilterAction = (idx % 2 == 0) ? .collapse : .hide
      smartRules.append(
        FeedFilterRule(
          accountDID: accountDID,
          rawText: "Filter rule \(idx)",
          targetActorDID: String(format: "did:plc:benchauthor%012d", idx * 4),
          actorRoles: roles,
          postKinds: kinds,
          semanticGroups: groups,
          action: action
        )
      )
    }

    return FixtureCorpus(
      rawPosts: rawPosts,
      mutedWords: mutedWords,
      filterSettings: settings,
      smartRules: smartRules,
      accountDID: accountDID
    )
  }

  // MARK: - Benchmark (a): CachedFeedViewPost & PostShadowManager Hot Path

  @Test("Benchmark (a): Construct & repeatedly read 400 CachedFeedViewPost + PostShadow hot path")
  @MainActor
  func benchmarkCachedFeedViewPostAndPostShadowHotPath() throws {
    let corpus = try Self.buildCorpus(count: 400)
    #expect(corpus.rawPosts.count == 400)

    var constructed: [CachedFeedViewPost] = []
    let constructStats = Self.measureSync("a1_cachedPostConstruct400", warmup: 2, iterations: 12) {
      var batch: [CachedFeedViewPost] = []
      batch.reserveCapacity(corpus.rawPosts.count)
      for raw in corpus.rawPosts {
        if let cached = CachedFeedViewPost(from: raw, feedType: "timeline") {
          batch.append(cached)
        }
      }
      constructed = batch
    }
    #expect(constructed.count == 400)
    #expect(constructStats.p50Micros > 0)

    // Simulate 5 hot-path passes across all 400 items (scroll layout, filtering, signature check, quotes)
    var checksum = 0
    let readStats = Self.measureSync("a2_cachedPostHotRead400x5", warmup: 3, iterations: 20) {
      var localSum = 0
      for _ in 0..<5 {
        for item in constructed {
          if let box = try? item.feedViewPostBox {
            localSum &+= box.value.post.likeCount ?? 0
          }
          if let uri = item.postURIString {
            localSum &+= uri.utf8.count
          }
          if let viewer = item.viewer, viewer.like != nil {
            localSum &+= 1
          }
          if let mainPost = item.mainFeedPost {
            localSum &+= mainPost.text.utf8.count
          }
          localSum &+= item.ancillaryFeedPosts().count
          if item.isThreadSlice {
            localSum &+= item.sliceItems?.count ?? 0
          }
        }
      }
      checksum = localSum
    }
    #expect(checksum > 0)
    #expect(readStats.p50Micros > 0)
  }

  @Test("Benchmark (a3): PostShadowManager 400-post hydration & scroll merge")
  func benchmarkPostShadowHydrateAndMerge400() async throws {
    let corpus = try Self.buildCorpus(count: 400)
    let manager = PostShadowManager()

    // Seed 15 optimistic user decisions
    for idx in stride(from: 0, to: 300, by: 20) {
      let uri = corpus.rawPosts[idx].post.uri.uriString()
      await manager.setLiked(postUri: uri, isLiked: true)
    }

    var mergedLikes = 0
    let shadowStats = await Self.measureAsync("a3_postShadowHydrateAndMerge400", warmup: 2, iterations: 15) {
      await withTaskGroup(of: Void.self) { group in
        for entry in corpus.rawPosts {
          group.addTask {
            await manager.updateShadow(forUri: entry.post.uri.uriString()) { shadow in
              shadow.hydrateFromServer(
                likeUri: entry.post.viewer?.like,
                repostUri: entry.post.viewer?.repost,
                authoritative: true
              )
            }
          }
        }
      }
      var count = 0
      for entry in corpus.rawPosts {
        let merged = await manager.mergeShadow(post: entry.post)
        if merged.viewer?.like != nil {
          count += 1
        }
      }
      mergedLikes = count
    }
    #expect(mergedLikes > 0)
    #expect(shadowStats.p50Micros > 0)
  }

  // MARK: - Benchmark (b): FeedTuner Consolidation & Slice Preparation

  @Test("Benchmark (b): FeedTuner consolidating 400 mixed thread/repost/quote posts")
  func benchmarkFeedTuner400() async throws {
    let corpus = try Self.buildCorpus(count: 400)
    let tuner = FeedTuner()

    var resultSlices: [FeedSlice] = []
    let tunerStats = await Self.measureAsync("b1_feedTunerConsolidate400", warmup: 3, iterations: 15) {
      resultSlices = await tuner.tune(corpus.rawPosts, filterSettings: .default)
    }
    #expect(!resultSlices.isEmpty)
    // 3-post self-threads (every 10th group) consolidate 3 raw entries into 1 thread slice
    #expect(resultSlices.count < corpus.rawPosts.count)
    #expect(tunerStats.p50Micros > 0)

    var preparedSlices: [PreparedFeedSlice] = []
    let prepareStats = try await Self.measureAsync("b2_preparedFeedSlice400", warmup: 2, iterations: 12) {
      preparedSlices = try await PreparedFeedSlice.prepare(resultSlices)
    }
    #expect(preparedSlices.count == resultSlices.count)
    #expect(prepareStats.p50Micros > 0)
  }

  // MARK: - Benchmark (c): ContentFilterService + 25 Muted Words + Moderation + SmartFilter

  @Test("Benchmark (c): ContentFilterService + SmartFilter evaluating 400 posts against 25 rules")
  @MainActor
  func benchmarkContentFilterAndSmartFilter400() async throws {
    let corpus = try Self.buildCorpus(count: 400)
    let service = ContentFilterService()
    let tuner = FeedTuner()
    let slices = await tuner.tune(corpus.rawPosts, filterSettings: .default)

    // Seed SmartFilter rules & semantic feature cache entries to exercise lookup + pruning path
    let defaultsSuite = "blue.catbird.bench.smartfilter.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: defaultsSuite))
    defer { defaults.removePersistentDomain(forName: defaultsSuite) }
    let ruleStore = SmartFilterRuleStore(defaults: defaults)
    for rule in corpus.smartRules {
      try await ruleStore.save(rule)
    }
    for (idx, slice) in slices.prefix(120).enumerated() {
      if let item = slice.items.last {
        let key = PostSemanticFeatureCache.Key(
          accountDID: corpus.accountDID,
          cid: item.post.cid.string,
          classifierVersion: 1,
          modelGeneration: "bench-os"
        )
        await PostSemanticFeatureCache.shared.insert(
          PostSemanticFeatures(
            topics: idx % 4 == 0 ? ["politics"] : ["swift"],
            tones: idx % 5 == 0 ? [.anger] : [.neutral],
            behaviors: []
          ),
          for: key
        )
      }
    }

    var filteredCount = 0
    let coldFilterStats = Self.measureSync("c1_contentFilter400x25MutedWords", warmup: 3, iterations: 15) {
      ModerationDecisionCache.shared.invalidate()
      var kept = 0
      for post in corpus.rawPosts {
        if service.shouldShowFeedViewPost(post, settings: corpus.filterSettings) {
          kept += 1
        }
      }
      filteredCount = kept
    }
    #expect(filteredCount > 0 && filteredCount < corpus.rawPosts.count)
    #expect(coldFilterStats.p50Micros > 0)

    let cachedPosts = corpus.rawPosts.compactMap { CachedFeedViewPost(from: $0, feedType: "timeline") }
    var reappliedCount = 0
    let warmFilterStats = Self.measureSync("c2_contentFilterWarmReapply400", warmup: 3, iterations: 20) {
      var kept = 0
      for cached in cachedPosts {
        if let box = try? cached.feedViewPostBox,
           service.shouldShowFeedViewPost(box.value, settings: corpus.filterSettings) {
          kept += 1
        }
      }
      reappliedCount = kept
    }
    #expect(reappliedCount == filteredCount)
    #expect(warmFilterStats.p50Micros > 0)

    var smartDecisionCount = 0
    let smartStats = await Self.measureAsync("c3_smartFilterEvaluate400", warmup: 2, iterations: 15) {
      let rules = await ruleStore.rules(for: corpus.accountDID)
      let rulesByActor = Dictionary(grouping: rules, by: \.targetActorDID)
      var matched = 0
      for slice in slices {
        guard let candidate = SmartFilterCoordinator.candidate(from: slice) else { continue }
        var relevant = rulesByActor[candidate.authorDID] ?? []
        if let repostDID = candidate.repostActorDID, let repostRules = rulesByActor[repostDID] {
          relevant.append(contentsOf: repostRules)
        }
        guard !relevant.isEmpty else { continue }
        let key = PostSemanticFeatureCache.Key(
          accountDID: corpus.accountDID,
          cid: candidate.cid,
          classifierVersion: 1,
          modelGeneration: "bench-os"
        )
        let features = await PostSemanticFeatureCache.shared.features(for: key)
        let decision = FeedRuleEngine.evaluate(candidate, rules: relevant, semanticFeatures: features)
        if decision != .unaffected {
          matched += 1
        }
      }
      smartDecisionCount = matched
    }
    #expect(smartDecisionCount > 0)
    #expect(smartStats.p50Micros > 0)
  }

  // MARK: - Benchmark (d): FeedHeadMerge & Incremental Refresh / Gap Scan

  @Test("Benchmark (d): FeedHeadMerge incremental refresh merge + 400-row gap proximity scan")
  @MainActor
  func benchmarkFeedHeadMergeAndGapScan400() throws {
    let corpus = try Self.buildCorpus(count: 450)
    let allCached = corpus.rawPosts.compactMap { CachedFeedViewPost(from: $0, feedType: "timeline") }
    #expect(allCached.count == 450)

    let freshPage = Array(allCached[0..<50])
    let existingRows = Array(allCached[50..<450])
    let overlappingFresh = Array(allCached[25..<75])

    var mergedCount = 0
    var nearGapHits = 0
    let mergeStats = Self.measureSync("d1_feedHeadMergeAndGapScan400", warmup: 3, iterations: 20) {
      let sig1 = FeedHeadMerge.isSignificant(fresh: freshPage, existing: existingRows)
      let sig2 = FeedHeadMerge.isSignificant(fresh: overlappingFresh, existing: existingRows)
      let ov = FeedHeadMerge.overlaps(overlappingFresh, existingRows)
      let merged = FeedHeadMerge.merge(
        fresh: freshPage,
        freshCursor: "cursor-gap-1",
        above: existingRows,
        gaps: [],
        tracksGaps: true
      )
      mergedCount = merged.posts.count + (sig1 ? 1 : 0) + (sig2 ? 1 : 0) + (ov ? 1 : 0)

      // Simulate scrolling past all 450 rows checking hasFeedGap(near: postID)
      let indexByID = FeedHeadMerge.indexByID(for: merged.posts)
      var hits = 0
      for post in merged.posts {
        if FeedHeadMerge.gap(near: post.id, in: merged.posts, gaps: merged.gaps, indexByID: indexByID) != nil {
          hits += 1
        }
      }
      nearGapHits = hits
    }
    #expect(mergedCount >= 450)
    #expect(nearGapHits > 0)
    #expect(mergeStats.p50Micros > 0)
  }

  // MARK: - Benchmark (e) & Correctness: Zero-Hop Sync Paths & Detached SwiftData Persistence

  @Test("Benchmark (e): Zero-hop PostShadow batch+sync merge, SmartFilterCoordinator, and detached SwiftData round-trip")
  @MainActor
  func benchmarkZeroHopSyncPathsAndDetachedPersistence() async throws {
    let corpus = try Self.buildCorpus(count: 400)
    let manager = PostShadowManager()

    for idx in stride(from: 0, to: 300, by: 20) {
      let uri = corpus.rawPosts[idx].post.uri.uriString()
      await manager.setLiked(postUri: uri, isLiked: true)
    }

    var syncMergedLikes = 0
    let syncShadowStats = await Self.measureAsync("e1_postShadowBatchHydrateAndSyncMerge400", warmup: 3, iterations: 20) {
      await manager.batchHydrateFromServer(corpus.rawPosts, authoritative: true)
      var count = 0
      for entry in corpus.rawPosts {
        let merged = manager.mergeShadow(post: entry.post)
        if merged.viewer?.like != nil {
          count += 1
        }
      }
      syncMergedLikes = count
    }
    #expect(syncMergedLikes > 0)
    #expect(syncShadowStats.p50Micros > 0)

    // Compare snapshot reads with the actor-owned state after hydration.
    for entry in corpus.rawPosts.prefix(60) {
      let asyncMerged = await manager.reconcileAndMergeShadow(post: entry.post)
      let syncMerged = manager.mergeShadow(post: entry.post)
      #expect(syncMerged.viewer?.like == asyncMerged.viewer?.like)
      #expect(syncMerged.likeCount == asyncMerged.likeCount)
    }

    // Verify SmartFilterCoordinator non-hopping evaluation path
    let tuner = FeedTuner()
    let slices = await tuner.tune(corpus.rawPosts, filterSettings: .default)
    let defaultsSuite = "blue.catbird.bench.smartcoord.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: defaultsSuite))
    defer { defaults.removePersistentDomain(forName: defaultsSuite) }
    let ruleStore = SmartFilterRuleStore(defaults: defaults)
    for rule in corpus.smartRules {
      try await ruleStore.save(rule)
    }
    let featureCache = PostSemanticFeatureCache(maximumEntries: 512)
    for (idx, slice) in slices.prefix(120).enumerated() {
      if let item = slice.items.last {
        await featureCache.insert(
          PostSemanticFeatures(
            topics: idx % 4 == 0 ? ["politics"] : ["swift"],
            tones: idx % 5 == 0 ? [.anger] : [.neutral],
            behaviors: []
          ),
          for: PostSemanticFeatureCache.Key(
            accountDID: corpus.accountDID,
            cid: item.post.cid.string,
            classifierVersion: 1,
            modelGeneration: ProcessInfo.processInfo.operatingSystemVersionString
          )
        )
      }
    }
    let coordinator = SmartFilterCoordinator.shared
    var coordDecisions: [String: FeedFilterDecision] = [:]
    let coordStats = await Self.measureAsync("e2_smartFilterCoordinator400", warmup: 3, iterations: 20) {
      coordDecisions = await coordinator.evaluateDecisions(
        for: slices,
        accountDID: corpus.accountDID,
        ruleStore: ruleStore,
        featureCache: featureCache,
        scheduleSemanticWork: false
      )
    }
    #expect(!coordDecisions.isEmpty)
    #expect(coordStats.p50Micros > 0)

    // Verify detached SwiftData persistence round-trip does not attach live UI models to background ModelContext
    let schema = Schema([
      PersistedScrollPosition.self,
      PersistedFeedState.self,
      FeedContinuityInfo.self,
      CachedFeedViewPost.self,
    ])
    let container = try ModelContainer(for: schema, configurations: [ModelConfiguration(isStoredInMemoryOnly: true)])
    let persistActor = PersistentFeedStateManager(modelContainer: container)
    let uiPosts = Array(corpus.rawPosts.prefix(40)).compactMap { CachedFeedViewPost(from: $0, feedType: "timeline") }
    #expect(uiPosts.allSatisfy { $0.modelContext == nil })

    await persistActor.saveFeedRecords(uiPosts.map { $0.asRecord() }, for: "timeline", cursor: "cursor-40")
    #expect(uiPosts.allSatisfy { $0.modelContext == nil })

    let restored = try #require(await persistActor.loadFeedBundle(for: "timeline"))
    #expect(restored.posts.count == 40)
    #expect(restored.cursor == "cursor-40")
    #expect(restored.posts.allSatisfy { $0.modelContext == nil })
    #expect(restored.posts.map(\.id) == uiPosts.map(\.id))
  }
}
