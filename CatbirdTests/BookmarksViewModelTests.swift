import Foundation
import Petrel
import Testing
@testable import Catbird

@Suite("BookmarksViewModel")
@MainActor
struct BookmarksViewModelTests {

  // MARK: - Search Matching

  @Test("Matches post text, author handle, display name, quoted text, and image alt text case-insensitively")
  func searchMatchesAllFields() throws {
    let textPost = try makeBookmark(
      key: "text",
      text: "Great breakdown on keeping NavigationStack snappy",
      handle: "mayalin.bsky.social",
      displayName: "Maya Lin"
    )
    let imagePost = try makeBookmark(
      key: "image",
      text: "Weekend hike",
      handle: "hiker.bsky.social",
      displayName: "Trail Guide",
      embed: makeImageEmbed(alt: "Golden hour over Mount Rainier ridge")
    )
    let quotePost = try makeBookmark(
      key: "quote",
      text: "Worth reading",
      handle: "curator.bsky.social",
      displayName: "Curator",
      embed: try makeQuoteEmbed(text: "AsyncSequence cancellation semantics in Swift 6")
    )
    let linkPost = try makeBookmark(
      key: "link",
      text: "Saved for later",
      handle: "dev.bsky.social",
      displayName: "Jordan Reyes",
      embed: makeExternalEmbed(
        uri: "https://swiftwithmajid.com/navstack",
        title: "Mastering NavigationStack in SwiftUI",
        description: "Deep dive on transitions"
      )
    )

    let viewModel = BookmarksViewModel()
    viewModel.bookmarks = [textPost, imagePost, quotePost, linkPost]

    // Post body text
    viewModel.searchText = "SNAPPY"
    #expect(viewModel.filteredBookmarks.map(\.subject.uri) == [textPost.subject.uri])

    // Author handle (with and without leading @)
    viewModel.searchText = "mayalin"
    #expect(viewModel.filteredBookmarks.map(\.subject.uri) == [textPost.subject.uri])
    viewModel.searchText = "@mayalin.bsky"
    #expect(viewModel.filteredBookmarks.map(\.subject.uri) == [textPost.subject.uri])

    // Author display name
    viewModel.searchText = "jordan reyes"
    #expect(viewModel.filteredBookmarks.map(\.subject.uri) == [linkPost.subject.uri])

    // Image alt text
    viewModel.searchText = "rainier"
    #expect(viewModel.filteredBookmarks.map(\.subject.uri) == [imagePost.subject.uri])

    // Quoted post text
    viewModel.searchText = "asyncsequence"
    #expect(viewModel.filteredBookmarks.map(\.subject.uri) == [quotePost.subject.uri])

    // External link card title
    viewModel.searchText = "swiftui"
    #expect(viewModel.filteredBookmarks.map(\.subject.uri) == [linkPost.subject.uri])
  }

  // MARK: - Content Filters

  @Test("Filters by All, Media, Links, and Quotes and combines with search query")
  func filtersAndCombinesWithSearch() throws {
    let plainPost = try makeBookmark(key: "plain", text: "Just a SwiftUI thought")
    let mediaPost = try makeBookmark(
      key: "media",
      text: "SwiftUI diagram",
      embed: makeImageEmbed(alt: "Architecture diagram")
    )
    let linkPost = try makeBookmark(
      key: "link",
      text: "Helpful SwiftUI article",
      embed: makeExternalEmbed(
        uri: "https://fatbobman.com/list",
        title: "Optimizing SwiftUI List",
        description: "Performance guide"
      )
    )
    let quotePost = try makeBookmark(
      key: "quote",
      text: "Agreeing with this",
      embed: try makeQuoteEmbed(text: "SwiftUI state isolation matters")
    )
    let quoteWithMediaPost = try makeBookmark(
      key: "rwm",
      text: "Look at this photo",
      embed: try makeRecordWithMediaEmbed(alt: "Screenshot", quoteText: "Original thread")
    )

    let viewModel = BookmarksViewModel()
    viewModel.bookmarks = [plainPost, mediaPost, linkPost, quotePost, quoteWithMediaPost]

    viewModel.selectedFilter = .all
    #expect(viewModel.filteredBookmarks.count == 5)

    viewModel.selectedFilter = .media
    #expect(viewModel.filteredBookmarks.map(\.subject.uri) == [mediaPost.subject.uri, quoteWithMediaPost.subject.uri])

    viewModel.selectedFilter = .links
    #expect(viewModel.filteredBookmarks.map(\.subject.uri) == [linkPost.subject.uri])

    viewModel.selectedFilter = .quotes
    #expect(viewModel.filteredBookmarks.map(\.subject.uri) == [quotePost.subject.uri, quoteWithMediaPost.subject.uri])

    // Combine filter + search
    viewModel.selectedFilter = .quotes
    viewModel.searchText = "swiftui"
    #expect(viewModel.filteredBookmarks.map(\.subject.uri) == [quotePost.subject.uri])

    // Non-matching query produces empty search results
    viewModel.searchText = "nonexistent-keyword"
    #expect(viewModel.filteredBookmarks.isEmpty)
    #expect(viewModel.hasNoSearchResults)
  }

  // MARK: - Pagination While Filtering

  @Test("Loading older bookmarks keeps active search query and expands matches")
  func loadOlderBookmarksPreservesSearchAndExpandsMatches() async throws {
    let page1Item = try makeBookmark(key: "p1", text: "Recent cooking note")
    let page2Item = try makeBookmark(key: "p2", text: "Older sourdough recipe")

    let viewModel = BookmarksViewModel()
    await viewModel.loadInitialBookmarks(
      for: "did:plc:accountA",
      currentAccountDID: { "did:plc:accountA" },
      fetch: { _, _ in ([page1Item], "cursor-2") }
    )

    viewModel.searchText = "sourdough"
    #expect(viewModel.hasNoSearchResults)
    #expect(viewModel.hasMoreContent)

    try await viewModel.loadMoreBookmarks(
      for: "did:plc:accountA",
      currentAccountDID: { "did:plc:accountA" },
      fetch: { _, cursor in
        #expect(cursor == "cursor-2")
        return ([page2Item], nil)
      }
    )

    #expect(viewModel.searchText == "sourdough")
    #expect(viewModel.bookmarks.count == 2)
    #expect(viewModel.filteredBookmarks.map(\.subject.uri) == [page2Item.subject.uri])
    #expect(!viewModel.hasNoSearchResults)
    #expect(!viewModel.hasMoreContent)
  }

  // MARK: - Account Isolation

  @Test("Switching accounts resets state immediately and discards stale-DID responses")
  func accountSwitchResetsAndDiscardsStaleResponses() async throws {
    let accountABookmark = try makeBookmark(key: "a1", text: "Account A private bookmark")
    let accountBBookmark = try makeBookmark(key: "b1", text: "Account B private bookmark")

    var activeDID = "did:plc:accountA"
    let viewModel = BookmarksViewModel()

    // Initial load for Account A
    await viewModel.loadInitialBookmarks(
      for: "did:plc:accountA",
      currentAccountDID: { activeDID },
      fetch: { _, _ in ([accountABookmark], "cursor-a") }
    )
    viewModel.searchText = "private"
    viewModel.selectedFilter = .links
    #expect(viewModel.bookmarks.count == 1)
    #expect(viewModel.cursor == "cursor-a")

    // Switch to Account B -> immediate reset
    activeDID = "did:plc:accountB"
    viewModel.reset(for: activeDID)
    #expect(viewModel.activeAccountDID == "did:plc:accountB")
    #expect(viewModel.bookmarks.isEmpty)
    #expect(viewModel.filteredBookmarks.isEmpty)
    #expect(viewModel.searchText.isEmpty)
    #expect(viewModel.selectedFilter == .all)
    #expect(viewModel.cursor == nil)
    #expect(!viewModel.hasLoaded)

    // Simulate an in-flight Account A fetch returning after Account B becomes active
    var staleDID = "did:plc:accountA"
    let staleViewModel = BookmarksViewModel()
    let inflightTask = Task {
      await staleViewModel.loadInitialBookmarks(
        for: "did:plc:accountA",
        currentAccountDID: { staleDID },
        fetch: { _, _ in
          // Even if the network layer ignores cancellation and returns Account A's data late,
          // the view model must discard it once Account B is active.
          try? await Task.sleep(for: .milliseconds(50))
          return ([accountABookmark], "stale-cursor")
        }
      )
    }
    await Task.yield()
    staleDID = "did:plc:accountB"
    staleViewModel.reset(for: staleDID)
    await inflightTask.value
    #expect(staleViewModel.activeAccountDID == "did:plc:accountB")
    #expect(staleViewModel.bookmarks.isEmpty)
    #expect(!staleViewModel.hasLoaded)

    // Load for Account B succeeds cleanly
    await viewModel.loadInitialBookmarks(
      for: "did:plc:accountB",
      currentAccountDID: { activeDID },
      fetch: { _, _ in ([accountBBookmark], nil) }
    )
    #expect(viewModel.bookmarks.map(\.subject.uri) == [accountBBookmark.subject.uri])
    #expect(viewModel.hasLoaded)
  }

  @Test("Unbookmark shadow removal updates filtered results")
  func removeUnbookmarkedItemUpdatesFilteredBookmarks() throws {
    let first = try makeBookmark(key: "first", text: "SwiftUI tips")
    let second = try makeBookmark(key: "second", text: "SwiftUI animations")

    let viewModel = BookmarksViewModel()
    viewModel.bookmarks = [first, second]
    viewModel.searchText = "swiftui"
    #expect(viewModel.filteredBookmarks.count == 2)

    let removed = viewModel.removeUnbookmarkedItem(uri: first.subject.uri.uriString())
    #expect(removed)
    #expect(viewModel.bookmarks.map(\.subject.uri) == [second.subject.uri])
    #expect(viewModel.filteredBookmarks.map(\.subject.uri) == [second.subject.uri])
  }

  // MARK: - Fixtures

  private func makeBookmark(
    key: String,
    text: String,
    handle: String = "author.test",
    displayName: String = "Author",
    embed: AppBskyFeedDefs.PostViewEmbedUnion? = nil
  ) throws -> AppBskyBookmarkDefs.BookmarkView {
    let did = try DID(didString: "did:plc:author\(key)")
    let author = AppBskyActorDefs.ProfileViewBasic(
      did: did,
      handle: try Handle(handleString: handle),
      displayName: displayName,
      pronouns: nil,
      avatar: nil,
      associated: nil,
      viewer: nil,
      labels: nil,
      createdAt: nil,
      verification: nil,
      status: nil,
      debug: nil
    )
    let uri = try ATProtocolURI(uriString: "at://did:plc:author\(key)/app.bsky.feed.post/\(key)")
    let cid = CIDString(CID.fromDAGCBOR(Data("cid-\(key)".utf8)))
    let record = AppBskyFeedPost(
      text: text,
      entities: nil,
      facets: nil,
      reply: nil,
      embed: nil,
      langs: nil,
      labels: nil,
      tags: nil,
      createdAt: ATProtocolDate(date: Date(timeIntervalSince1970: 0))
    )
    let postView = AppBskyFeedDefs.PostView(
      uri: uri,
      cid: cid,
      author: author,
      record: .record(record),
      embed: embed,
      bookmarkCount: nil,
      replyCount: 0,
      repostCount: 0,
      likeCount: 0,
      quoteCount: nil,
      indexedAt: ATProtocolDate(date: Date(timeIntervalSince1970: 0)),
      viewer: nil,
      labels: nil,
      threadgate: nil,
      debug: nil
    )
    return AppBskyBookmarkDefs.BookmarkView(
      subject: .init(uri: uri, cid: cid),
      item: .appBskyFeedDefsPostView(postView)
    )
  }

  private func makeImageEmbed(alt: String) -> AppBskyFeedDefs.PostViewEmbedUnion {
    .appBskyEmbedImagesView(
      AppBskyEmbedImages.View(
        images: [
          AppBskyEmbedImages.ViewImage(
            thumb: URI(uriString: "https://cdn.example.test/thumb.jpg"),
            fullsize: URI(uriString: "https://cdn.example.test/full.jpg"),
            alt: alt,
            aspectRatio: AppBskyEmbedDefs.AspectRatio(width: 4, height: 3)
          )
        ]
      )
    )
  }

  private func makeExternalEmbed(
    uri: String,
    title: String,
    description: String
  ) -> AppBskyFeedDefs.PostViewEmbedUnion {
    .appBskyEmbedExternalView(
      AppBskyEmbedExternal.View(
        external: AppBskyEmbedExternal.ViewExternal(
          uri: URI(uriString: uri),
          title: title,
          description: description,
          thumb: nil,
          labels: nil
        )
      )
    )
  }

  private func makeQuoteEmbed(text: String) throws -> AppBskyFeedDefs.PostViewEmbedUnion {
    let did = try DID(didString: "did:plc:quoted")
    let author = AppBskyActorDefs.ProfileViewBasic(
      did: did,
      handle: try Handle(handleString: "quoted.test"),
      displayName: "Quoted",
      pronouns: nil,
      avatar: nil,
      associated: nil,
      viewer: nil,
      labels: nil,
      createdAt: nil,
      verification: nil,
      status: nil,
      debug: nil
    )
    let record = AppBskyFeedPost(
      text: text,
      entities: nil,
      facets: nil,
      reply: nil,
      embed: nil,
      langs: nil,
      labels: nil,
      tags: nil,
      createdAt: ATProtocolDate(date: Date(timeIntervalSince1970: 0))
    )
    let viewRecord = AppBskyEmbedRecord.ViewRecord(
      uri: try ATProtocolURI(uriString: "at://did:plc:quoted/app.bsky.feed.post/q1"),
      cid: CIDString(CID.fromDAGCBOR(Data("quoted-cid".utf8))),
      author: author,
      value: .record(record),
      labels: nil,
      replyCount: 0,
      repostCount: 0,
      likeCount: 0,
      quoteCount: 0,
      embeds: nil,
      indexedAt: ATProtocolDate(date: Date(timeIntervalSince1970: 0))
    )
    return .appBskyEmbedRecordView(
      AppBskyEmbedRecord.View(record: .appBskyEmbedRecordViewRecord(viewRecord))
    )
  }

  private func makeRecordWithMediaEmbed(
    alt: String,
    quoteText: String
  ) throws -> AppBskyFeedDefs.PostViewEmbedUnion {
    guard case .appBskyEmbedImagesView(let imagesView) = makeImageEmbed(alt: alt),
          case .appBskyEmbedRecordView(let recordView) = try makeQuoteEmbed(text: quoteText)
    else {
      fatalError("Failed to construct recordWithMedia fixture")
    }
    return .appBskyEmbedRecordWithMediaView(
      AppBskyEmbedRecordWithMedia.View(
        record: recordView,
        media: .appBskyEmbedImagesView(imagesView)
      )
    )
  }
}
