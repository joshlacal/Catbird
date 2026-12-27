#if os(iOS)
import Foundation
import OSLog
import Petrel
import SwiftUI
import Testing
import UIKit
@testable import Catbird

@Suite("SurfacesPerformanceTests", .serialized)
@MainActor
struct SurfacesPerformanceTests {
  private static let logger = Logger(subsystem: "blue.catbird.tests", category: "SurfacesPerf")

  private static func microseconds(_ duration: Duration) -> Double {
    let c = duration.components
    return Double(c.seconds) * 1_000_000.0 + Double(c.attoseconds) / 1_000_000_000_000.0
  }

  private static func percentile(_ sortedMicros: [Double], p: Double) -> Double {
    guard !sortedMicros.isEmpty else { return 0 }
    let idx = min(sortedMicros.count - 1, max(0, Int(Double(sortedMicros.count - 1) * p)))
    return sortedMicros[idx]
  }

  private static func reportMetric(_ label: String, samples: [Double], extra: String = "") {
    let sorted = samples.sorted()
    let p50 = percentile(sorted, p: 0.50)
    let p95 = percentile(sorted, p: 0.95)
    let minVal = sorted.first ?? 0
    let suffix = extra.isEmpty ? "" : " | \(extra)"
    let line = String(
      format: "SURFACES_PERF [%@] p50=%.1fµs p95=%.1fµs min=%.1fµs (n=%d)%@",
      label, p50, p95, minVal, sorted.count, suffix
    )
    print(line)
    logger.notice("\(line, privacy: .public)")
  }

  // MARK: - Fixtures

  private static func makeThreadFixture(replyCount: Int = 200) -> (
    items: [ThreadRowBuilder.Item],
    otherItems: [ThreadRowBuilder.Item],
    pending: [ThreadRowBuilder.Item]
  ) {
    let did = "did:plc:threadbench0001"
    func uri(_ slug: String) -> ATProtocolURI {
      try! ATProtocolURI(uriString: "at://\(did)/app.bsky.feed.post/\(slug)")
    }

    var items: [ThreadRowBuilder.Item] = [
      ThreadRowBuilder.Item(
        uri: uri("ancestor-root"),
        depth: -2,
        content: .post(recordParentID: nil, isOpThread: false, moreReplies: 0, moreParents: true)
      ),
      ThreadRowBuilder.Item(
        uri: uri("ancestor-parent"),
        depth: -1,
        content: .post(
          recordParentID: uri("ancestor-root").uriString(),
          isOpThread: false,
          moreReplies: 0,
          moreParents: false
        )
      ),
      ThreadRowBuilder.Item(
        uri: uri("anchor"),
        depth: 0,
        content: .post(
          recordParentID: uri("ancestor-parent").uriString(),
          isOpThread: true,
          moreReplies: 4,
          moreParents: false
        )
      ),
    ]

    let anchorID = uri("anchor").uriString()

    // 1) Deep OP continuation chain (35 posts deep) to exercise deep linear & tree flattening
    let opChainCount = min(35, replyCount / 4)
    var prevOpID = anchorID
    for i in 0..<opChainCount {
      let itemURI = uri("op-chain-\(i)")
      items.append(
        ThreadRowBuilder.Item(
          uri: itemURI,
          depth: i + 1,
          content: .post(
            recordParentID: prevOpID,
            isOpThread: i < opChainCount - 3,
            moreReplies: i % 5 == 0 ? 2 : 0,
            moreParents: false
          )
        )
      )
      prevOpID = itemURI.uriString()
    }

    // 2) Wide + deep nested conversation branches (remaining replies up to depth 9)
    let remaining = max(0, replyCount - opChainCount)
    var branchParentIDs: [String] = [anchorID]
    var branchDepths: [Int] = [0]

    for i in 0..<remaining {
      let itemURI = uri("reply-\(i)")
      let startNewTopBranch = (i % 12 == 0)
      let parentID: String
      let depth: Int
      if startNewTopBranch {
        parentID = anchorID
        depth = 1
        branchParentIDs = [anchorID, itemURI.uriString()]
        branchDepths = [0, 1]
      } else {
        let slot = min(branchParentIDs.count - 1, (i % 8) + 1)
        let idx = min(slot, branchParentIDs.count - 1)
        parentID = branchParentIDs[idx]
        depth = branchDepths[idx] + 1
        if branchParentIDs.count <= idx + 1 {
          branchParentIDs.append(itemURI.uriString())
          branchDepths.append(depth)
        } else {
          branchParentIDs[idx + 1] = itemURI.uriString()
          branchDepths[idx + 1] = depth
        }
      }

      let content: ThreadRowBuilder.Item.Content
      if i % 29 == 28 {
        content = .tombstone(.blocked)
      } else {
        content = .post(
          recordParentID: parentID,
          isOpThread: false,
          moreReplies: (depth >= 6 || i % 7 == 0) ? 3 : 0,
          moreParents: false
        )
      }
      items.append(ThreadRowBuilder.Item(uri: itemURI, depth: depth, content: content))
    }

    var otherItems: [ThreadRowBuilder.Item] = []
    for i in 0..<20 {
      let itemURI = uri("other-\(i)")
      otherItems.append(
        ThreadRowBuilder.Item(
          uri: itemURI,
          depth: (i % 3) + 1,
          content: .post(
            recordParentID: i % 3 == 0 ? anchorID : uri("other-\(i - 1)").uriString(),
            isOpThread: false,
            moreReplies: i % 4 == 0 ? 1 : 0,
            moreParents: false
          )
        )
      )
    }

    let pending: [ThreadRowBuilder.Item] = (0..<3).map { i in
      ThreadRowBuilder.Item(
        uri: uri("optimistic-\(i)"),
        depth: 1,
        content: .post(
          recordParentID: i == 0 ? anchorID : uri("reply-\(i * 12)").uriString(),
          isOpThread: false,
          moreReplies: 0,
          moreParents: false
        )
      )
    }

    return (items, otherItems, pending)
  }

  private static func makeRawNotifications(count: Int = 300) -> [AppBskyNotificationListNotifications.Notification] {
    let baseDate = Date(timeIntervalSince1970: 1_732_000_000)
    let cid = CIDString(CID.fromDAGCBOR(Data("notif-bench-cid".utf8)))
    let followedURI = try! ATProtocolURI(uriString: "at://did:plc:viewer0001/app.bsky.graph.follow/3l2s5xxv6fn2c")
    var result: [AppBskyNotificationListNotifications.Notification] = []
    result.reserveCapacity(count)

    for i in 0..<count {
      let authorDID = try! DID(didString: "did:plc:notifauthor\(String(format: "%04d", i % 90))")
      let handle = try! Handle(handleString: "user\(i % 90).bsky.social")
      let isFollowed = (i % 2 == 0)
      let viewer = isFollowed ? AppBskyActorDefs.ViewerState(following: followedURI) : AppBskyActorDefs.ViewerState()
      let author = AppBskyActorDefs.ProfileView(
        did: authorDID,
        handle: handle,
        displayName: "Notification User \(i % 90)",
        pronouns: nil,
        description: nil,
        avatar: nil,
        associated: nil,
        indexedAt: nil,
        createdAt: nil,
        viewer: viewer,
        labels: nil,
        verification: nil,
        status: nil,
        debug: nil
      )

      let reason: String
      let subjectString: String?
      let uriString: String
      let indexedAt = baseDate.addingTimeInterval(-Double(i) * 420) // ~7 min apart

      switch i % 10 {
      case 0, 1, 2, 3:
        reason = "like"
        subjectString = "at://did:plc:viewer0001/app.bsky.feed.post/target-\(i % 20)"
        uriString = "at://\(authorDID.didString())/app.bsky.feed.like/item-\(i)"
      case 4, 5:
        reason = "repost"
        subjectString = "at://did:plc:viewer0001/app.bsky.feed.post/target-\(i % 15)"
        uriString = "at://\(authorDID.didString())/app.bsky.feed.repost/item-\(i)"
      case 6:
        reason = "follow"
        subjectString = nil
        uriString = "at://\(authorDID.didString())/app.bsky.graph.follow/item-\(i)"
      case 7:
        reason = "reply"
        subjectString = "at://did:plc:viewer0001/app.bsky.feed.post/root-\(i % 10)"
        uriString = "at://\(authorDID.didString())/app.bsky.feed.post/reply-\(i)"
      case 8:
        reason = "subscribed-post"
        subjectString = "at://did:plc:subauthor\(i % 4)/app.bsky.actor.profile/self"
        uriString = "at://did:plc:subauthor\(i % 4)/app.bsky.feed.post/sub-\(i)"
      default:
        reason = (i % 20 == 9) ? "mention" : "quote"
        subjectString = nil
        uriString = "at://\(authorDID.didString())/app.bsky.feed.post/mq-\(i)"
      }

      let itemCid = CIDString(CID.fromDAGCBOR(Data("notif-cid-\(i)".utf8)))
      result.append(
        AppBskyNotificationListNotifications.Notification(
          uri: try! ATProtocolURI(uriString: uriString),
          cid: itemCid.string.isEmpty ? cid : itemCid,
          author: author,
          reason: reason,
          reasonSubject: subjectString.flatMap { try? ATProtocolURI(uriString: $0) },
          record: .data(.object([:])),
          starterPack: nil,
          isRead: i > 35,
          indexedAt: ATProtocolDate(date: indexedAt),
          labels: nil
        )
      )
    }

    return result
  }

  private static func firstSubview<T: UIView>(of type: T.Type, in view: UIView) -> T? {
    if let match = view as? T { return match }
    for sub in view.subviews {
      if let found = firstSubview(of: type, in: sub) { return found }
    }
    return nil
  }

  // MARK: - (a) Threads Benchmarks & Correctness

  @Test("ThreadRowBuilder 200-reply tree + linear build, diff, and metrics")
  func benchmarkThreadRowBuilder200Replies() {
    let fixture = Self.makeThreadFixture(replyCount: 200)

    // Warmup + correctness checks
    let mergedWarmup = ThreadRowBuilder.inserting(fixture.pending, into: fixture.items)
    let treeWarmup = ThreadRowBuilder.build(
      items: mergedWarmup,
      otherItems: fixture.otherItems,
      mode: .tree,
      maxIndentLevels: ThreadReplyGeometry.compactMaxIndentLevels
    )
    let linearWarmup = ThreadRowBuilder.build(
      items: mergedWarmup,
      otherItems: fixture.otherItems,
      mode: .linear,
      maxIndentLevels: ThreadReplyGeometry.compactMaxIndentLevels
    )
    #expect(treeWarmup.count > 100)
    #expect(linearWarmup.count > 50)
    #expect(treeWarmup.contains { $0.kind == .anchor })
    #expect(linearWarmup.contains { $0.kind == .anchor })
    #expect(treeWarmup.contains { if case .readMore = $0.kind { true } else { false } })
    #expect(linearWarmup.contains { if case .readMore = $0.kind { true } else { false } })

    let clock = ContinuousClock()
    var samples: [Double] = []
    let iterations = 40
    samples.reserveCapacity(iterations)

    var prevTree = treeWarmup
    var checksum: CGFloat = 0

    for _ in 0..<iterations {
      let elapsed = clock.measure {
        let merged = ThreadRowBuilder.inserting(fixture.pending, into: fixture.items)
        let treeRows = ThreadRowBuilder.build(
          items: merged,
          otherItems: fixture.otherItems,
          mode: .tree,
          maxIndentLevels: ThreadReplyGeometry.compactMaxIndentLevels
        )
        let linearRows = ThreadRowBuilder.build(
          items: merged,
          otherItems: fixture.otherItems,
          mode: .linear,
          maxIndentLevels: ThreadReplyGeometry.compactMaxIndentLevels
        )

        // Simulate diffable snapshot hashing + equality + connector geometry metrics
        var rowSet = Set<ThreadRow>()
        rowSet.reserveCapacity(treeRows.count)
        for row in treeRows {
          rowSet.insert(row)
          let m = ThreadRowMetrics(row: row)
          checksum += m.contentLeading + m.outgoingLineX + m.markerCenterY
        }
        if treeRows == prevTree {
          checksum += CGFloat(linearRows.count)
        }
        prevTree = treeRows
      }
      samples.append(Self.microseconds(elapsed))
    }

    #expect(checksum > 0)
    Self.reportMetric(
      "ThreadRowBuilder_200Replies_TreeAndLinearAndDiff",
      samples: samples,
      extra: "treeRows=\(treeWarmup.count) linearRows=\(linearWarmup.count)"
    )
  }

  @Test("SelectableTextView rich-text updateUIView and TextKit 2 sizing pass")
  func benchmarkSelectableTextViewSizing() async throws {
    let client = await ATProtoClient(baseURL: URL(string: "http://127.0.0.1:1")!)
    let appState = AppState(userDID: "did:plc:benchviewer", client: client)
    let sceneContext = SceneNavigationContext(appState: appState, sceneID: UUID())

    let attributedPosts: [AttributedString] = (0..<25).map { idx in
      var attr = AttributedString(
        "Thread anchor post #\(idx): Exploring 120Hz ProMotion scrolling in Catbird with @alice.bsky.social and https://catbird.blue/perf/\(idx) — crisp typography, zero layout hitches, and smooth TextKit 2 measurement! 🚀✨"
      )
      if let range = attr.range(of: "https://catbird.blue/perf/\(idx)") {
        attr[range].link = URL(string: "https://catbird.blue/perf/\(idx)")
      }
      return attr
    }

    func content(_ text: AttributedString) -> some View {
      SelectableTextView(
        attributedString: text, textSize: 23, textStyle: .title3,
        lineSpacing: 1.2, letterSpacing: 0.2
      )
      .applyAppStateEnvironment(appState)
      .environment(sceneContext)
    }
    let controller = UIHostingController(rootView: content(attributedPosts[0]))
    let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 600))
    window.rootViewController = controller
    window.isHidden = false
    controller.view.frame = window.bounds
    controller.view.layoutIfNeeded()

    let clock = ContinuousClock()
    var samples: [Double] = []
    let iterations = 20

    let textView = try #require(Self.firstSubview(of: SelectableSelfSizingTextView.self, in: controller.view))
    let fittingSize = CGSize(width: 366, height: CGFloat.greatestFiniteMagnitude)
    for _ in 0..<iterations {
      var rendered = 0
      let elapsed = clock.measure {
        for post in attributedPosts {
          for _ in 0..<2 {
            controller.rootView = content(post)
            controller.view.setNeedsLayout()
            controller.view.layoutIfNeeded()
            if textView.text == String(post.characters), textView.sizeThatFits(fittingSize).height > 1 {
              rendered += 1
            }
          }
        }
      }
      #expect(rendered == attributedPosts.count * 2)
      samples.append(Self.microseconds(elapsed))
    }

    window.isHidden = true
    Self.reportMetric("SelectableTextView_25Posts_x2ReevalAndSize", samples: samples)
  }

  // MARK: - (b) Notifications Benchmarks & Correctness

  @Test("Notifications 300-item grouping, preference projection, and card diffing")
  func benchmarkNotificationsGroupingAndFiltering300() async {
    let raw300 = Self.makeRawNotifications(count: 300)
    let viewModel = NotificationsViewModel(client: nil)
    var prefs = NotificationPreferences()
    prefs.like = .init(include: "follows", list: true, push: true)

    let warmupGroups = await viewModel.groupNotifications(raw300, pageNumber: 0)
    let warmupVisible = NotificationListVisibilityPolicy.visibleGroups(warmupGroups, preferences: prefs)
    #expect(!warmupGroups.isEmpty)
    #expect(!warmupVisible.isEmpty)
    #expect(warmupVisible.count <= warmupGroups.count)

    // Verify deterministic newest-first order within page 0
    for idx in 1..<warmupVisible.count {
      #expect(warmupVisible[idx - 1].latestNotification.indexedAt.date >= warmupVisible[idx].latestNotification.indexedAt.date)
    }

      let path = Binding.constant(CatbirdNavigationPath())
    let clock = ContinuousClock()
    var samples: [Double] = []
    let iterations = 25

    for _ in 0..<iterations {
      let start = clock.now
      let grouped = await viewModel.groupNotifications(raw300, pageNumber: 0)
      let visible = NotificationListVisibilityPolicy.visibleGroups(grouped, preferences: prefs)
      var equalCount = 0
      for group in visible {
        let lhs = NotificationCard(group: group, onTap: { _ in }, path: path)
        let rhs = NotificationCard(group: group, onTap: { _ in }, path: path)
        if lhs == rhs { equalCount += 1 }
      }
      let elapsed = start.duration(to: clock.now)
      #expect(equalCount == visible.count)
      samples.append(Self.microseconds(elapsed))
    }

    Self.reportMetric(
      "Notifications_300Raw_GroupFilterAndCardDiff",
      samples: samples,
      extra: "groups=\(warmupGroups.count) visible=\(warmupVisible.count)"
    )
  }

  // MARK: - (c) Profile Benchmarks & Scroll Threshold Update Count

  @Test("Profile 240-frame 120Hz scroll threshold state update count and tab switching")
  func benchmarkProfileScrollThresholdsAndTabSwitch() async throws {
    let client = await ATProtoClient(baseURL: URL(string: "http://127.0.0.1:1")!)
    let viewerDID = "did:plc:profilebenchviewer"
    let targetDID = try DID(didString: "did:plc:profilebenchauthor")
    let appState = AppState(userDID: viewerDID, client: client)
    let sceneContext = SceneNavigationContext(appState: appState, sceneID: UUID())

    let profile = AppBskyActorDefs.ProfileViewDetailed(
      did: targetDID,
      handle: try Handle(handleString: "perfprofile.bsky.social"),
      displayName: "Perf Profile Author",
      description: "Building 120Hz iOS apps at https://catbird.blue with @josh.uno and @bsky.app — check out catbird.blue/docs.",
      pronouns: "they/them",
      website: try URI(uriString: "https://catbird.blue"),
      followersCount: 14_200,
      followsCount: 512,
      postsCount: 2_048,
      indexedAt: ATProtocolDate(date: Date()),
      createdAt: ATProtocolDate(date: Date(timeIntervalSince1970: 1_700_000_000)),
      viewer: AppBskyActorDefs.ViewerState()
    )

    let boxedPosts: [EquatableBox<AppBskyFeedDefs.FeedViewPost>] = (0..<60).map { i in
      let post = PublicPostTestFixtures.makePostView(
        uri: try! ATProtocolURI(uriString: "at://\(targetDID.didString())/app.bsky.feed.post/prof-\(i)"),
        authorDID: targetDID,
        text: "Profile post #\(i) for 120Hz scroll threshold benchmark."
      )
      return EquatableBox(AppBskyFeedDefs.FeedViewPost(post: post))
    }

      let controller = ProfileViewController(
        did: targetDID.didString(),
        isProfileTabRoot: false,
        appState: appState,
        appStateManager: AppStateManager.isolatedForTesting(),
        sceneContext: sceneContext,
        shellEnvironment: CatbirdShellEnvironment(),
        pathBinding: .constant(CatbirdNavigationPath())
      )
      let viewModel = controller.viewModel
      let seed = ProfileViewModel.TestingPostSeed(profile: profile, posts: boxedPosts.map(\.value))
      viewModel.seedPostsForTesting(seed)
      controller.bridgeState.hasAttemptedLoadPosts = true
      controller.bridgeState.hasAttemptedLoadReplies = true
      controller.bridgeState.hasAttemptedLoadMedia = true

      let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
      window.rootViewController = controller
      window.isHidden = false
      controller.view.frame = window.bounds
      controller.syncPostListFromViewModel()
      controller.view.layoutIfNeeded()
      try await Task.sleep(for: .milliseconds(30))
      controller.view.layoutIfNeeded()

      let collectionView = try #require(controller.postListController.collectionView)
      collectionView.contentSize = CGSize(width: 390, height: 5_000)

      // Reset state after initial layout
      collectionView.setContentOffset(.zero, animated: false)
      #expect(!controller.isHeaderScrolledPast)

      let clock = ContinuousClock()
      var scrollSamples: [Double] = []
      var observedCallbackCount = 0
      var thresholdChanges: [Bool] = []
      controller.onNavigationChromeChange = { profile in
        thresholdChanges.append(profile.isHeaderScrolledPast)
      }

      for _ in 0..<15 {
        collectionView.setContentOffset(.zero, animated: false)
        thresholdChanges.removeAll(keepingCapacity: true)

        let elapsed = clock.measure {
          // 240 frames at 120Hz = 2 seconds of scrolling down from y=0 to y=1200 (crosses 200pt once)
          for frame in 1...240 {
            let offset = CGFloat(frame) * 5.0
            collectionView.setContentOffset(CGPoint(x: 0, y: offset), animated: false)
          }
          // And scroll back to y=0 (crosses 200pt once back to false)
          collectionView.setContentOffset(.zero, animated: false)
        }
        observedCallbackCount = thresholdChanges.count
        #expect(thresholdChanges == [true, false])
        #expect(!controller.isHeaderScrolledPast)
        scrollSamples.append(Self.microseconds(elapsed))

        // Also exercise tab switching + unique post deduplication + section VM reuse
        viewModel.selectedProfileTab = .replies
        viewModel.selectedProfileTab = .media
        viewModel.selectedProfileTab = .posts
        let deduped = ProfileViewModel.appendingUnique(boxedPosts, to: Array(boxedPosts.prefix(30)))
        #expect(deduped.count == 60)
        let reused = ProfileSectionHostView.reusableViewModel(viewModel, for: targetDID.didString(), viewer: viewerDID)
        #expect(reused === viewModel)
      }

      window.isHidden = true

      Self.reportMetric(
        "Profile_240Frames120HzScroll_AndTabSwitch",
        samples: scrollSamples,
        extra: "scrolledPastCallbacksPerSweep=\(observedCallbackCount)"
      )
  }

  // MARK: - (d) Search Typeahead & Result Model Transformation

  @Test("Search 120Hz typeahead keystroke burst, suggestion matching, and query utilities")
  func benchmarkSearchTypeaheadAndUtilities() async {
    let client = await ATProtoClient(baseURL: URL(string: "http://127.0.0.1:1")!)
    let appState = AppState(userDID: "did:plc:searchbenchviewer", client: client)
    let viewModel = RefinedSearchViewModel(appState: appState)

    viewModel.recentSearchEntries = (0..<20).map { i in
      RecentSearchEntry(
        query: [
          "swift concurrency", "swiftui 120hz", "catbird mls", "atproto lexicons",
          "bluesky starter packs", "proMotion scrolling", "nuke image pipeline",
          "openmls encryption", "petrel swift sdk", "tokyo photography",
        ][i % 10] + (i >= 10 ? " \(i)" : "")
      )
    }

    viewModel.trendingTopics = (0..<10).map { i in
      AppBskyUnspeccedDefs.TrendView(
        topic: ["swift", "swiftui", "bluesky", "catbird", "atproto", "design", "rust", "ios26", "music", "science"][i],
        displayName: "Topic \(i)",
        link: "/profile/bsky.app/feed/topic-\(i)",
        startedAt: ATProtocolDate(date: Date()),
        postCount: 1_500 * (i + 1),
        status: i == 0 ? "hot" : nil,
        category: "tech",
        actors: []
      )
    }

    let keystrokes = [
      "s", "sw", "swi", "swif", "swift", "swift ", "swift c", "swift co", "swift con",
      "swift co", "swift c", "swift ", "swift", "swiftu", "swiftui", "swiftui ", "swiftui 1",
      "swiftui 12", "swiftui 120", "c", "ca", "cat", "catb", "catbird",
    ]
    let samplePostsText: [String] = (0..<50).map { i in
      "Checking out #swift #ios26 #catbird\(i % 5) with @alice.bsky.social and @bob\(i).dev on https://catbird.blue"
    }

    let clock = ContinuousClock()
    var samples: [Double] = []
    let iterations = 40

    for _ in 0..<iterations {
      viewModel.resetSearch()
      let elapsed = clock.measure {
        var totalMatches = 0
        for query in keystrokes {
          viewModel.updateSearch(query: query, client: client)
          let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
          let matchingRecent = viewModel.matchingRecentSearches(for: trimmed, limit: 3)
          totalMatches += matchingRecent.count + viewModel.typeaheadSuggestions.count
        }
        for text in samplePostsText {
          totalMatches += SearchUtilities.extractHashtags(from: text).count
          totalMatches += SearchUtilities.extractMentions(from: text).count
        }
        #expect(totalMatches > 0)
      }
      samples.append(Self.microseconds(elapsed))
    }

    viewModel.resetSearch()
    Self.reportMetric("Search_24KeystrokeBurst_SuggestionsAndRegex", samples: samples)
  }
}
#endif
