import Foundation
import OSLog
import Petrel
import Testing
#if canImport(FoundationModels)
import FoundationModels
@testable import Catbird

struct BlueskyPersonalReadToolsTests {
  private static var supported: Bool {
    if #available(iOS 26.0, macOS 26.0, *) { return true }
    return false
  }

  private let viewerDID = "did:plc:viewer12345"

  @Test func listAndStarterPackIdentifiersValidateCanonicalAndWebForms() throws {
    let listAT = try AskCatbirdIdentifiers.list("at://did:plc:alice/app.bsky.graph.list/swiftdevs")
    #expect(listAT.uriString() == "at://did:plc:alice/app.bsky.graph.list/swiftdevs")

    let listWeb = try AskCatbirdIdentifiers.list("https://bsky.app/profile/alice.bsky.social/lists/swiftdevs")
    #expect(listWeb.uriString() == "at://alice.bsky.social/app.bsky.graph.list/swiftdevs")

    let packAT = try AskCatbirdIdentifiers.starterPack("at://did:plc:alice/app.bsky.graph.starterpack/pack1")
    #expect(packAT.uriString() == "at://did:plc:alice/app.bsky.graph.starterpack/pack1")

    let packWeb = try AskCatbirdIdentifiers.starterPack("https://bsky.app/starter-pack/alice.bsky.social/pack1")
    #expect(packWeb.uriString() == "at://alice.bsky.social/app.bsky.graph.starterpack/pack1")

    let invalidLists = [
      "at://did:plc:alice/app.bsky.feed.post/123",
      "at://did:plc:alice/app.bsky.graph.starterpack/pack1",
      "https://evil.example/profile/alice.bsky.social/lists/1",
      "https://user:pass@bsky.app/profile/alice.bsky.social/lists/1",
      "https://bsky.app/profile/alice.bsky.social/feed/swift",
      "not-a-uri"
    ]
    for bad in invalidLists {
      #expect(throws: Error.self) { _ = try AskCatbirdIdentifiers.list(bad) }
    }

    let invalidPacks = [
      "at://did:plc:alice/app.bsky.graph.list/1",
      "https://bsky.app/profile/alice.bsky.social/starter-pack/pack1",
      "https://evil.example/starter-pack/alice.bsky.social/pack1",
      "https://bsky.app:8443/starter-pack/alice.bsky.social/pack1",
      ""
    ]
    for bad in invalidPacks {
      #expect(throws: Error.self) { _ = try AskCatbirdIdentifiers.starterPack(bad) }
    }
  }

  @Test(.enabled(if: supported))
  func curatedListFenceExcludesModlistsAndReferenceLists() throws {
    guard #available(iOS 26.0, macOS 26.0, *) else { return }
    let curated = try makeListView(rkey: "curated", name: "iOS Builders", purpose: .appbskygraphdefscuratelist)
    let modlist = try makeListView(rkey: "mod", name: "Spam Accounts", purpose: .appbskygraphdefsmodlist)
    let reflist = try makeListView(rkey: "ref", name: "Starter Pack Ref", purpose: .appbskygraphdefsreferencelist)

    let filtered = AskCatbirdPersonalToolSupport.filterCuratedLists([curated, modlist, reflist])
    #expect(filtered.map(\.name) == ["iOS Builders"])

    let formatted = try AskCatbirdPersonalToolSupport.formatCuratedLists(
      [curated, modlist, reflist],
      accountDID: viewerDID,
      limit: 10
    )
    #expect(formatted.count == 1)
    #expect(formatted.text.contains("iOS Builders"))
    #expect(!formatted.text.contains("Spam Accounts"))
    #expect(!formatted.text.contains("Starter Pack Ref"))

    let modOutput = AppBskyGraphGetList.Output(cursor: nil, list: modlist, items: [])
    #expect(throws: BlueskyAgentError.self) {
      _ = try AskCatbirdPersonalToolSupport.formatListMembers(modOutput, limit: 10)
    }
    let refOutput = AppBskyGraphGetList.Output(cursor: nil, list: reflist, items: [])
    #expect(throws: BlueskyAgentError.self) {
      _ = try AskCatbirdPersonalToolSupport.formatListMembers(refOutput, limit: 10)
    }

    let visibleMember = try makeProfileView(did: "did:plc:good", handle: "good.bsky.social", muted: false, blocking: false)
    let mutedMember = try makeProfileView(did: "did:plc:muted", handle: "muted.bsky.social", muted: true, blocking: false)
    let curatedOutput = AppBskyGraphGetList.Output(
      cursor: nil,
      list: curated,
      items: [
        .init(uri: try ATProtocolURI(uriString: "at://\(viewerDID)/app.bsky.graph.listitem/1"), subject: visibleMember),
        .init(uri: try ATProtocolURI(uriString: "at://\(viewerDID)/app.bsky.graph.listitem/2"), subject: mutedMember)
      ]
    )
    let membersResult = try AskCatbirdPersonalToolSupport.formatListMembers(curatedOutput, limit: 10)
    #expect(membersResult.count == 1)
    #expect(membersResult.text.contains("good.bsky.social"))
    #expect(!membersResult.text.contains("muted.bsky.social"))
  }

  @Test(.enabled(if: supported))
  func bookmarksFilterCaseAndDiacriticInsensitivelyAndReportUnavailableCount() throws {
    guard #available(iOS 26.0, macOS 26.0, *) else { return }
    let cafePost = try makePostView(rkey: "cafe", authorHandle: "barista.bsky.social", text: "Best Café espresso in Swift")
    let otherPost = try makePostView(rkey: "other", authorHandle: "rust.bsky.social", text: "Ownership and lifetimes")
    let mutedPost = try makePostView(rkey: "muted", authorHandle: "noisy.bsky.social", text: "Muted Café post", muted: true)

    let ref = try ComAtprotoRepoStrongRef(
      uri: ATProtocolURI(uriString: "at://did:plc:x/app.bsky.feed.post/1"),
      cid: CIDString(cid())
    )
    let blockedItem = AppBskyBookmarkDefs.BookmarkView(
      subject: ref,
      createdAt: timestamp,
      item: .appBskyFeedDefsBlockedPost(.init(
        uri: try ATProtocolURI(uriString: "at://did:plc:b/app.bsky.feed.post/blocked"),
        blocked: true,
        author: .init(did: try DID(didString: "did:plc:b"))
      ))
    )
    let notFoundItem = AppBskyBookmarkDefs.BookmarkView(
      subject: ref,
      createdAt: timestamp,
      item: .appBskyFeedDefsNotFoundPost(.init(
        uri: try ATProtocolURI(uriString: "at://did:plc:n/app.bsky.feed.post/deleted"),
        notFound: true
      ))
    )
    let bookmarks: [AppBskyBookmarkDefs.BookmarkView] = [
      .init(subject: ref, createdAt: timestamp, item: .appBskyFeedDefsPostView(cafePost)),
      .init(subject: ref, createdAt: timestamp, item: .appBskyFeedDefsPostView(otherPost)),
      .init(subject: ref, createdAt: timestamp, item: .appBskyFeedDefsPostView(mutedPost)),
      blockedItem,
      notFoundItem
    ]

    let filtered = AskCatbirdPersonalToolSupport.filterBookmarks(bookmarks, query: "cafe", limit: 10)
    #expect(filtered.posts.count == 1)
    #expect(filtered.posts.first?.uri == cafePost.uri)
    #expect(filtered.unavailableCount == 3)
  }

  @Test(.enabled(if: supported))
  func timelineAndLikesDropMutedOrBlockedAuthorsAndPinLikesToViewerAccount() throws {
    guard #available(iOS 26.0, macOS 26.0, *) else { return }
    let original = AppBskyFeedDefs.FeedViewPost(
      post: try makePostView(rkey: "orig", authorHandle: "alice.bsky.social", text: "Swift 6 tips")
    )
    let reply = AppBskyFeedDefs.FeedViewPost(
      post: try makePostView(rkey: "rep", authorHandle: "bob.bsky.social", text: "Great point"),
      reply: .init(
        root: .appBskyFeedDefsPostView(original.post),
        parent: .appBskyFeedDefsPostView(original.post)
      )
    )
    let muted = AppBskyFeedDefs.FeedViewPost(
      post: try makePostView(rkey: "mut", authorHandle: "muted.bsky.social", text: "Should vanish", muted: true)
    )
    let blocked = AppBskyFeedDefs.FeedViewPost(
      post: try makePostView(rkey: "blk", authorHandle: "blocked.bsky.social", text: "Blocked", blockedBy: true)
    )

    let allVisible = AskCatbirdPersonalToolSupport.filterTimelineItems([original, reply, muted, blocked], filter: "all")
    #expect(allVisible.count == 2)

    let originalsOnly = AskCatbirdPersonalToolSupport.filterTimelineItems([original, reply, muted, blocked], filter: "original_only")
    #expect(originalsOnly.map(\.post.uri) == [original.post.uri])

    let repliesOnly = AskCatbirdPersonalToolSupport.filterTimelineItems([original, reply, muted, blocked], filter: "replies_only")
    #expect(repliesOnly.map(\.post.uri) == [reply.post.uri])

    let liked = AskCatbirdPersonalToolSupport.filterLikedPosts([original, muted, blocked], query: "swift", limit: 10)
    #expect(liked.count == 1)
    #expect(liked.first?.uri == original.post.uri)

    // Viewer pinning check for get_my_likes
    let pinnedActor = try MyLikesTool.viewerActor(for: viewerDID)
    #expect(pinnedActor.description == viewerDID)
    #expect(throws: BlueskyAgentError.self) {
      _ = try MyLikesTool.viewerActor(for: "")
    }
  }

  @Test(.enabled(if: supported))
  func notificationsMapCategoriesHonorUnreadOnlyAndExcludeMuted() throws {
    guard #available(iOS 26.0, macOS 26.0, *) else { return }
    #expect(AskCatbirdPersonalToolSupport.notificationReasons(for: "mentions_and_replies") == ["mention", "reply"])
    #expect(AskCatbirdPersonalToolSupport.notificationReasons(for: "quotes") == ["quote"])
    #expect(AskCatbirdPersonalToolSupport.notificationReasons(for: "follows") == ["follow"])
    #expect(AskCatbirdPersonalToolSupport.notificationReasons(for: "likes_and_reposts") == ["like", "repost", "like-via-repost", "repost-via-repost"])
    #expect(AskCatbirdPersonalToolSupport.notificationReasons(for: "all") == nil)

    let unreadMention = try makeNotification(rkey: "n1", handle: "alice.bsky.social", reason: "mention", isRead: false, text: "Hey @you check this")
    let readReply = try makeNotification(rkey: "n2", handle: "bob.bsky.social", reason: "reply", isRead: true, text: "Old reply")
    let mutedMention = try makeNotification(rkey: "n3", handle: "muted.bsky.social", reason: "mention", isRead: false, text: "Muted ping", muted: true)

    let unread = AskCatbirdPersonalToolSupport.formatNotifications(
      [unreadMention, readReply, mutedMention],
      unreadOnly: true,
      limit: 10,
      refs: nil
    )
    #expect(unread.count == 1)
    #expect(unread.text.contains("alice.bsky.social"))
    #expect(!unread.text.contains("bob.bsky.social"))
    #expect(!unread.text.contains("muted.bsky.social"))
    #expect(unread.text.contains("read cursors were not modified"))
  }

  @Test(.enabled(if: supported))
  func filtersSnapshotExposesOnlyAllowlistedFieldsAndNeverLeaksPII() async throws {
    guard #available(iOS 26.0, macOS 26.0, *) else { return }
    let prefs = Preferences(
      savedFeeds: ["at://did:plc:a/app.bsky.feed.generator/ios"],
      pinnedFeeds: ["at://did:plc:a/app.bsky.feed.generator/swift"],
      adultContentEnabled: true,
      mutedWords: [
        MutedWord(id: "mw1", value: "spoilers", targets: ["content", "tag"], actorTarget: "all", expiresAt: nil)
      ],
      hiddenPosts: ["at://did:plc:x/app.bsky.feed.post/1"],
      contentLanguages: ["en", "es"]
    )
    let rule = FeedFilterRule(
      accountDID: viewerDID,
      rawText: "hide reposts from @noisy",
      targetActorDID: "did:plc:noisy",
      actorRoles: [.repostActor],
      postKinds: [.repost],
      action: .hide
    )
    let snapshot = AskCatbirdAccountFiltersSnapshot.from(
      preferences: prefs,
      smartFilters: [rule],
      smartFiltersEnabled: false
    )
    let client = await ATProtoClient(baseURL: URL(string: "https://filters-test.invalid")!)
    let context = ToolContext(
      client: client,
      logger: Logger(subsystem: "blue.catbird.tests", category: "PersonalTools"),
      accountDID: viewerDID,
      filtersSnapshot: { snapshot }
    )
    let tool = MyFiltersAndFeedsTool(context: context)
    let output = try await tool.fetch(arguments: .init(section: "all"))
    #expect(output.contains("spoilers"))
    #expect(output.contains("app.bsky.feed.generator/swift"))
    #expect(output.contains("hiddenPostCount"))
    #expect(!output.contains("adultContentEnabled"))
    #expect(!output.contains("birthDate"))
    #expect(!output.contains("email"))
    #expect(!output.contains("nuxStates"))
  }

  @Test(.enabled(if: supported))
  func rateLimitedAndTimedOutReadsEmitUnavailableActivityAndBoundedJSON() async throws {
    guard #available(iOS 26.0, macOS 26.0, *) else { return }
    let client = await ATProtoClient(baseURL: URL(string: "https://timeout-test.invalid")!)
    actor ActivityRecorder {
      var items: [CopilotToolActivity] = []
      func append(_ item: CopilotToolActivity) { items.append(item) }
    }
    let recorder = ActivityRecorder()
    let context = ToolContext(
      client: client,
      logger: Logger(subsystem: "blue.catbird.tests", category: "PersonalTools"),
      accountDID: viewerDID,
      onActivity: { await recorder.append($0) }
    )

    let rateLimitedResult = try await context.read("get_following_timeline", startLabel: "Reading your timeline…") {
      throw AskCatbirdPersonalToolError.rateLimited
    }
    #expect(rateLimitedResult.contains("\"status\":\"unavailable\""))
    #expect(rateLimitedResult.contains("rate limit"))

    let timedOutResult = try await context.read("get_notifications", startLabel: "Checking your notifications…") {
      throw URLError(.timedOut)
    }
    #expect(timedOutResult.contains("\"status\":\"unavailable\""))

    let recorded = await recorder.items
    let unavailable = recorded.filter { $0.phase == .unavailable }
    #expect(unavailable.count == 2)
    #expect(unavailable.allSatisfy { $0.label == "Couldn't reach Bluesky right now" })
  }

  // MARK: - Fixtures

  private var timestamp: ATProtocolDate { ATProtocolDate(date: Date(timeIntervalSince1970: 1_700_000_000)) }

  private func cid() throws -> CID {
    try CID.parse("bafyreie5cvw4ly5exbmswkevvohgmc4uh5u5axhmxj3apcgu5wmlmj7x7i")
  }

  private func makeProfileView(
    did: String,
    handle: String,
    muted: Bool = false,
    blocking: Bool = false,
    blockedBy: Bool = false
  ) throws -> AppBskyActorDefs.ProfileView {
    let viewer = AppBskyActorDefs.ViewerState(
      muted: muted,
      blockedBy: blockedBy,
      blocking: blocking ? try ATProtocolURI(uriString: "at://\(viewerDID)/app.bsky.graph.block/1") : nil
    )
    return try AppBskyActorDefs.ProfileView(
      did: DID(didString: did),
      handle: Handle(handleString: handle),
      displayName: handle,
      viewer: viewer
    )
  }

  private func makePostView(
    rkey: String,
    authorHandle: String,
    text: String,
    muted: Bool = false,
    blockedBy: Bool = false
  ) throws -> AppBskyFeedDefs.PostView {
    let viewer = AppBskyActorDefs.ViewerState(muted: muted, blockedBy: blockedBy)
    let author = try AppBskyActorDefs.ProfileViewBasic(
      did: DID(didString: "did:plc:\(rkey)"),
      handle: Handle(handleString: authorHandle),
      displayName: authorHandle,
      viewer: viewer
    )
    return try AppBskyFeedDefs.PostView(
      uri: ATProtocolURI(uriString: "at://did:plc:\(rkey)/app.bsky.feed.post/\(rkey)"),
      cid: CIDString(cid()),
      author: author,
      record: .knownType(AppBskyFeedPost(text: text, createdAt: timestamp)),
      indexedAt: timestamp
    )
  }

  private func makeListView(
    rkey: String,
    name: String,
    purpose: AppBskyGraphDefs.ListPurpose
  ) throws -> AppBskyGraphDefs.ListView {
    let creator = try makeProfileView(did: viewerDID, handle: "viewer.bsky.social")
    return try AppBskyGraphDefs.ListView(
      uri: ATProtocolURI(uriString: "at://\(viewerDID)/app.bsky.graph.list/\(rkey)"),
      cid: CIDString(cid()),
      creator: creator,
      name: name,
      purpose: purpose,
      description: "Test list",
      listItemCount: 5,
      indexedAt: timestamp
    )
  }

  private func makeNotification(
    rkey: String,
    handle: String,
    reason: String,
    isRead: Bool,
    text: String,
    muted: Bool = false
  ) throws -> AppBskyNotificationListNotifications.Notification {
    let author = try makeProfileView(did: "did:plc:\(rkey)", handle: handle, muted: muted)
    return try AppBskyNotificationListNotifications.Notification(
      uri: ATProtocolURI(uriString: "at://did:plc:\(rkey)/app.bsky.feed.post/\(rkey)"),
      cid: CIDString(cid()),
      author: author,
      reason: reason,
      record: .knownType(AppBskyFeedPost(text: text, createdAt: timestamp)),
      isRead: isRead,
      indexedAt: timestamp
    )
  }
}
#endif
