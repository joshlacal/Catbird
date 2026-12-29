import CatbirdShared
import Foundation
import Testing

@Suite("WidgetDeepLink and FeedWidgetHandoff")
struct WidgetDeepLinkTests {
  private func makeIsolatedDefaults() throws -> (UserDefaults, String) {
    let suiteName = "blue.catbird.tests.widget-deep-link.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suiteName))
    defaults.removePersistentDomain(forName: suiteName)
    return (defaults, suiteName)
  }

  @Test("Canonical scheme, hosts, and query parameters match contract")
  func canonicalContractConstants() {
    #expect(WidgetDeepLink.scheme == "blue.catbird")
    #expect(WidgetDeepLink.Host.allNames == ["compose", "feed", "profile", "post", "search"])
    #expect(WidgetDeepLink.QueryParam.url == "url")
    #expect(WidgetDeepLink.QueryParam.uri == "uri")
    #expect(WidgetDeepLink.QueryParam.token == "token")
  }

  @Test("WidgetDeepLink builds canonical URLs for all route cases")
  func routeURLConstruction() throws {
    #expect(WidgetDeepLink.search.url?.absoluteString == "blue.catbird://search")
    #expect(WidgetDeepLink.compose().url?.absoluteString == "blue.catbird://compose")
    #expect(WidgetDeepLink.compose(token: "tok123").url?.absoluteString == "blue.catbird://compose?token=tok123")
    #expect(WidgetDeepLink.feed().url?.absoluteString == "blue.catbird://feed")

    let feedURI = "at://did:plc:abc/app.bsky.feed.generator/whats-hot"
    let feedURL = try #require(WidgetDeepLink.feed(feedURI: feedURI, token: "tok123").url)
    let feedComponents = try #require(URLComponents(url: feedURL, resolvingAgainstBaseURL: false))
    #expect(feedComponents.scheme == "blue.catbird")
    #expect(feedComponents.host == "feed")
    #expect(
      feedComponents.queryItems == [
        URLQueryItem(name: "url", value: feedURI),
        URLQueryItem(name: "token", value: "tok123")
      ]
    )

    let profileURL = try #require(WidgetDeepLink.profile(actor: "alice.bsky.social").url)
    #expect(profileURL.absoluteString == "blue.catbird://profile/alice.bsky.social")

    let postURI = "at://did:plc:abc/app.bsky.feed.post/123"
    let postURL = try #require(WidgetDeepLink.post(uri: postURI).url)
    let postComponents = try #require(URLComponents(url: postURL, resolvingAgainstBaseURL: false))
    #expect(postComponents.host == "post")
    #expect(postComponents.queryItems == [URLQueryItem(name: "uri", value: postURI)])
  }

  @Test("isSupportedFeedURI accepts only feed generator and list AT-URIs")
  func supportedFeedURIValidation() {
    #expect(WidgetDeepLink.isSupportedFeedURI("at://did:plc:abc/app.bsky.feed.generator/whats-hot"))
    #expect(WidgetDeepLink.isSupportedFeedURI("at://did:plc:abc/app.bsky.graph.list/curated"))
    #expect(!WidgetDeepLink.isSupportedFeedURI("at://did:plc:abc/app.bsky.feed.post/123"))
    #expect(!WidgetDeepLink.isSupportedFeedURI("https://bsky.app/search"))
    #expect(!WidgetDeepLink.isSupportedFeedURI("at://did:plc:abc/app.bsky.feed.generator/"))
    #expect(!WidgetDeepLink.isSupportedFeedURI("at://did:plc:abc/app.bsky.feed.generator/whats-hot/extra"))
    #expect(!WidgetDeepLink.isSupportedFeedURI(" at://did:plc:abc/app.bsky.feed.generator/whats-hot "))
  }

  @Test("TrendingWidgetSnapshot.searchURL uses blue.catbird://search and topics stay on feed?url=")
  func trendingWidgetRoutes() throws {
    #expect(TrendingWidgetSnapshot.searchURL?.absoluteString == "blue.catbird://search")

    let topic = TrendingWidgetSnapshot.Topic(
      title: "Swift",
      summary: "Language news",
      feedURI: "at://did:plc:trend/app.bsky.feed.generator/swift"
    )
    let destination = try #require(topic.destination)
    let components = try #require(URLComponents(url: destination, resolvingAgainstBaseURL: false))
    #expect(components.scheme == "blue.catbird")
    #expect(components.host == "feed")
    #expect(components.queryItems == [URLQueryItem(name: "url", value: topic.feedURI)])
  }

  @Test("FeedWidgetHandoff attaches valid feed generator and list AT-URIs")
  func feedWidgetHandoffValidURIs() throws {
    let (defaults, suiteName) = try makeIsolatedDefaults()
    defer { defaults.removePersistentDomain(forName: suiteName) }

    let now = Date(timeIntervalSince1970: 1_760_000_000)
    let accounts = [
      WidgetAccount(did: "did:plc:active", handle: "a.example", displayName: "A", avatarURL: nil)
    ]

    let generatorURI = "at://did:plc:abc/app.bsky.feed.generator/whats-hot"
    let pinned = FeedWidgetHandoff.resolve(
      configuration: .init(feedKind: .pinnedFeed, selectedFeedURI: generatorURI),
      accounts: accounts,
      activeAccountDID: "did:plc:active",
      isAppLockEnabled: false,
      defaults: defaults,
      now: now
    )
    let pinnedURL = try #require(pinned.url)
    let pinnedComponents = try #require(URLComponents(url: pinnedURL, resolvingAgainstBaseURL: false))
    #expect(pinnedComponents.host == "feed")
    #expect(pinnedComponents.queryItems == [URLQueryItem(name: "url", value: generatorURI)])

    let listURI = "at://did:plc:abc/app.bsky.graph.list/curated"
    let savedList = FeedWidgetHandoff.resolve(
      configuration: .init(feedKind: .savedFeed, selectedFeedURI: listURI),
      accounts: accounts,
      activeAccountDID: "did:plc:active",
      isAppLockEnabled: false,
      defaults: defaults,
      now: now
    )
    let listURL = try #require(savedList.url)
    let listComponents = try #require(URLComponents(url: listURL, resolvingAgainstBaseURL: false))
    #expect(listComponents.queryItems == [URLQueryItem(name: "url", value: listURI)])
  }

  @Test("FeedWidgetHandoff strips feed URIs for timeline mode and unsupported URI schemes")
  func feedWidgetHandoffStripsTimelineAndInvalidURIs() throws {
    let (defaults, suiteName) = try makeIsolatedDefaults()
    defer { defaults.removePersistentDomain(forName: suiteName) }

    let now = Date(timeIntervalSince1970: 1_760_000_000)
    let accounts = [
      WidgetAccount(did: "did:plc:active", handle: "a.example", displayName: "A", avatarURL: nil)
    ]

    let timeline = FeedWidgetHandoff.resolve(
      configuration: .init(
        feedKind: .timeline,
        selectedFeedURI: "at://did:plc:abc/app.bsky.feed.generator/whats-hot"
      ),
      accounts: accounts,
      activeAccountDID: "did:plc:active",
      isAppLockEnabled: false,
      defaults: defaults,
      now: now
    )
    #expect(timeline.feedURI == nil)
    #expect(timeline.url?.absoluteString == "blue.catbird://feed")

    let invalid = FeedWidgetHandoff.resolve(
      configuration: .init(feedKind: .pinnedFeed, selectedFeedURI: "https://evil.example"),
      accounts: accounts,
      activeAccountDID: "did:plc:active",
      isAppLockEnabled: false,
      defaults: defaults,
      now: now
    )
    #expect(invalid.feedURI == nil)
    #expect(invalid.url?.absoluteString == "blue.catbird://feed")
  }

  @Test("FeedWidgetHandoff registers a feed-scoped token for a configured secondary account without exposing DID")
  func feedWidgetHandoffSecondaryAccountToken() throws {
    let (defaults, suiteName) = try makeIsolatedDefaults()
    defer { defaults.removePersistentDomain(forName: suiteName) }

    let now = Date(timeIntervalSince1970: 1_760_000_000)
    let secondaryDID = "did:plc:secondary"
    let accounts = [
      WidgetAccount(did: "did:plc:active", handle: "a.example", displayName: "A", avatarURL: nil),
      WidgetAccount(did: secondaryDID, handle: "b.example", displayName: "B", avatarURL: nil)
    ]
    let feedURI = "at://did:plc:abc/app.bsky.feed.generator/science"

    let first = FeedWidgetHandoff.resolve(
      configuration: .init(feedKind: .pinnedFeed, selectedFeedURI: feedURI, configuredAccountID: secondaryDID),
      accounts: accounts,
      activeAccountDID: "did:plc:active",
      isAppLockEnabled: false,
      defaults: defaults,
      now: now
    )
    let firstURL = try #require(first.url)
    #expect(!firstURL.absoluteString.contains(secondaryDID))

    let components = try #require(URLComponents(url: firstURL, resolvingAgainstBaseURL: false))
    let token = try #require(components.queryItems?.first(where: { $0.name == "token" })?.value)
    #expect(
      WidgetHandoffStore.resolveAccountDID(
        forToken: token, expectedHost: "feed", defaults: defaults, now: now
      ) == secondaryDID
    )
    #expect(
      WidgetHandoffStore.resolveAccountDID(
        forToken: token, expectedHost: "compose", defaults: defaults, now: now
      ) == nil
    )

    // A second widget or refresh for the same account reuses the slot token.
    let second = FeedWidgetHandoff.resolve(
      configuration: .init(feedKind: .timeline, configuredAccountID: secondaryDID),
      accounts: accounts,
      activeAccountDID: "did:plc:active",
      isAppLockEnabled: false,
      defaults: defaults,
      now: now.addingTimeInterval(60)
    )
    let secondURL = try #require(second.url)
    let secondToken = try #require(
      URLComponents(url: secondURL, resolvingAgainstBaseURL: false)?
        .queryItems?.first(where: { $0.name == "token" })?.value
    )
    #expect(secondToken == token)
  }

  @Test("FeedWidgetHandoff redacts URL and skips token registration under App Lock")
  func feedWidgetHandoffAppLockRedaction() throws {
    let (defaults, suiteName) = try makeIsolatedDefaults()
    defer { defaults.removePersistentDomain(forName: suiteName) }

    let now = Date(timeIntervalSince1970: 1_760_000_000)
    let accounts = [
      WidgetAccount(did: "did:plc:secondary", handle: "b.example", displayName: "B", avatarURL: nil)
    ]

    let locked = FeedWidgetHandoff.resolve(
      configuration: .init(
        feedKind: .pinnedFeed,
        selectedFeedURI: "at://did:plc:abc/app.bsky.feed.generator/private",
        configuredAccountID: "did:plc:secondary"
      ),
      accounts: accounts,
      activeAccountDID: "did:plc:secondary",
      isAppLockEnabled: true,
      defaults: defaults,
      now: now
    )

    #expect(locked.accountDID == nil)
    #expect(locked.feedURI == nil)
    #expect(locked.url == URL(string: "blue.catbird://"))
    #expect(defaults.data(forKey: WidgetHandoffStore.storageKey) == nil)
  }

  @Test("FeedWidgetHandoff omits token and feed when configured account is signed out")
  func feedWidgetHandoffSignedOutConfiguredAccount() throws {
    let (defaults, suiteName) = try makeIsolatedDefaults()
    defer { defaults.removePersistentDomain(forName: suiteName) }

    let handoff = FeedWidgetHandoff.resolve(
      configuration: .init(
        feedKind: .pinnedFeed,
        selectedFeedURI: "at://did:plc:abc/app.bsky.feed.generator/science",
        configuredAccountID: "did:plc:removed"
      ),
      accounts: [
        WidgetAccount(did: "did:plc:active", handle: "a.example", displayName: "A", avatarURL: nil)
      ],
      activeAccountDID: "did:plc:active",
      isAppLockEnabled: false,
      defaults: defaults
    )

    #expect(handoff.accountDID == nil)
    #expect(handoff.feedURI == nil)
    #expect(handoff.url?.absoluteString == "blue.catbird://feed")
    #expect(defaults.data(forKey: WidgetHandoffStore.storageKey) == nil)
  }
}
