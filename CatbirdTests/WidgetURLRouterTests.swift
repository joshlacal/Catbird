import CatbirdShared
import Foundation
import Petrel
import Testing

@testable import Catbird

@Suite("WidgetURLRouter")
struct WidgetURLRouterTests {
  private func makeIsolatedDefaults() throws -> (UserDefaults, String) {
    let suiteName = "blue.catbird.tests.widget-url-router.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suiteName))
    defaults.removePersistentDomain(forName: suiteName)
    return (defaults, suiteName)
  }

  private func resolve(
    _ rawURL: String,
    activeAccountDID: String = "did:plc:active",
    defaults: UserDefaults,
    now: Date = Date(timeIntervalSince1970: 1_760_000_000)
  ) throws -> WidgetRouteResolution {
    let url = try #require(URL(string: rawURL))
    let components = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false))
    let host = try #require(components.host)
    return WidgetURLRouter.resolve(
      components: components,
      host: host,
      activeAccountDID: activeAccountDID,
      defaults: defaults,
      now: now
    )
  }

  @Test("Raw account query parameter without a valid App Group token does not switch accounts")
  func rawAccountParamIgnoredWithoutToken() throws {
    let (defaults, suiteName) = try makeIsolatedDefaults()
    defer { defaults.removePersistentDomain(forName: suiteName) }

    let resolution = try resolve(
      "blue.catbird://compose?account=did:plc:attacker",
      activeAccountDID: "did:plc:active",
      defaults: defaults
    )

    #expect(resolution.targetDID == "did:plc:active")
    #expect(resolution.command == .showTab(0, resetPath: false))
    #expect(!resolution.opensComposer)
    #expect(resolution.isRefusedCompose)
  }

  @Test("Valid ComposeWidget handoff token switches to the target DID and opens the composer")
  func validComposeTokenSwitchesAccount() throws {
    let (defaults, suiteName) = try makeIsolatedDefaults()
    defer { defaults.removePersistentDomain(forName: suiteName) }

    let now = Date(timeIntervalSince1970: 1_760_000_000)
    let token = try #require(
      WidgetHandoffStore.registerToken(
        forAccountDID: "did:plc:secondary",
        host: "compose",
        slotKey: "compose:did:plc:secondary",
        defaults: defaults,
        now: now
      )
    )

    let resolution = try resolve(
      "blue.catbird://compose?token=\(token)",
      activeAccountDID: "did:plc:active",
      defaults: defaults,
      now: now.addingTimeInterval(60)
    )

    #expect(resolution.targetDID == "did:plc:secondary")
    #expect(resolution.command == .showTab(0, resetPath: false))
    #expect(resolution.opensComposer)
  }

  @Test("Token registered for another host, expired, or purged on logout does not switch accounts")
  func invalidOrPurgedTokenDoesNotSwitchAccount() throws {
    let (defaults, suiteName) = try makeIsolatedDefaults()
    defer { defaults.removePersistentDomain(forName: suiteName) }

    let now = Date(timeIntervalSince1970: 1_760_000_000)
    let token = try #require(
      WidgetHandoffStore.registerToken(
        forAccountDID: "did:plc:secondary",
        host: "compose",
        slotKey: "compose:did:plc:secondary",
        defaults: defaults,
        now: now
      )
    )

    // Wrong host
    let wrongHost = try resolve(
      "blue.catbird://feed/timeline?token=\(token)",
      activeAccountDID: "did:plc:active",
      defaults: defaults,
      now: now
    )
    #expect(wrongHost.targetDID == "did:plc:active")

    // Expired token
    let expired = try resolve(
      "blue.catbird://compose?token=\(token)",
      activeAccountDID: "did:plc:active",
      defaults: defaults,
      now: now.addingTimeInterval(WidgetHandoffStore.tokenTTL + 1)
    )
    #expect(expired.targetDID == "did:plc:active")

    // Re-register and purge on logout
    let freshToken = try #require(
      WidgetHandoffStore.registerToken(
        forAccountDID: "did:plc:secondary",
        host: "compose",
        slotKey: "compose:did:plc:secondary",
        defaults: defaults,
        now: now
      )
    )
    WidgetHandoffStore.purgeTokens(forAccountDID: "did:plc:secondary", defaults: defaults)
    let afterLogout = try resolve(
      "blue.catbird://compose?token=\(freshToken)",
      activeAccountDID: "did:plc:active",
      defaults: defaults,
      now: now
    )
    #expect(afterLogout.targetDID == "did:plc:active")
  }

  @Test("Untrusted web URLs on feed?url= fall back to the Home tab without resetting navigation")
  func feedWebURLsFallBackToHomeTimeline() throws {
    let (defaults, suiteName) = try makeIsolatedDefaults()
    defer { defaults.removePersistentDomain(forName: suiteName) }

    let evil = try resolve(
      "blue.catbird://feed?url=https://evil.example",
      defaults: defaults
    )
    #expect(evil.command == .showTab(0, resetPath: false))
    #expect(!evil.opensComposer)

    let intentPivot = try resolve(
      "blue.catbird://feed?url=https://bsky.app/intent/compose?text=hi",
      defaults: defaults
    )
    #expect(intentPivot.command == .showTab(0, resetPath: false))
    #expect(!intentPivot.opensComposer)
  }

  @Test("feed?url= accepts only feed generator and list AT-URIs and preserves feed/<type> links")
  func feedATURIFilteringAndTimelineRoute() throws {
    let (defaults, suiteName) = try makeIsolatedDefaults()
    defer { defaults.removePersistentDomain(forName: suiteName) }

    let generatorRaw = "at://did:plc:abc/app.bsky.feed.generator/whats-hot"
    let generatorURI = try ATProtocolURI(uriString: generatorRaw)
    let generatorRes = try resolve(
      "blue.catbird://feed?url=\(generatorRaw)",
      defaults: defaults
    )
    #expect(generatorRes.command == .navigate(.feed(generatorURI), tabIndex: 0))

    let listRaw = "at://did:plc:abc/app.bsky.graph.list/curated"
    let listURI = try ATProtocolURI(uriString: listRaw)
    let listRes = try resolve(
      "blue.catbird://feed?url=\(listRaw)",
      defaults: defaults
    )
    #expect(listRes.command == .navigate(.listFeed(listURI), tabIndex: 0))

    let postRaw = "at://did:plc:abc/app.bsky.feed.post/123"
    let postRes = try resolve(
      "blue.catbird://feed?url=\(postRaw)",
      defaults: defaults
    )
    #expect(postRes.command == .showTab(0, resetPath: false))

    let timelineRes = try resolve(
      "blue.catbird://feed/timeline",
      defaults: defaults
    )
    #expect(timelineRes.command == .showTab(0, resetPath: false))

    let legacyPinnedRes = try resolve(
      "blue.catbird://feed/pinnedFeed",
      defaults: defaults
    )
    #expect(legacyPinnedRes.command == .showTab(0, resetPath: false))
  }

  @Test("An expired or unknown token never opens the composer as the active account")
  func unresolvedTokenRefusesCompose() throws {
    let (defaults, suiteName) = try makeIsolatedDefaults()
    defer { defaults.removePersistentDomain(forName: suiteName) }

    let now = Date(timeIntervalSince1970: 1_760_000_000)
    let token = try #require(
      WidgetHandoffStore.registerToken(
        forAccountDID: "did:plc:secondary", host: "compose", slotKey: "compose:active",
        defaults: defaults, now: now))

    for url in ["blue.catbird://compose?token=\(token)", "blue.catbird://compose?token=unavailable"] {
      let resolution = try resolve(
        url, defaults: defaults, now: now.addingTimeInterval(WidgetHandoffStore.tokenTTL + 1))
      #expect(!resolution.opensComposer)
      #expect(resolution.isRefusedCompose)
    }
    #expect(try resolve("blue.catbird://compose", defaults: defaults).opensComposer)
  }

  @Test("Two widgets for one account keep working after either one refreshes")
  func twoWidgetsForOneAccount() throws {
    let (defaults, suiteName) = try makeIsolatedDefaults()
    defer { defaults.removePersistentDomain(forName: suiteName) }

    let now = Date(timeIntervalSince1970: 1_760_000_000)
    let accounts = [
      WidgetAccount(did: "did:plc:secondary", handle: "b.example", displayName: "B", avatarURL: nil)
    ]
    let urls = (0..<2).compactMap { index in
      ComposeWidgetHandoff.resolve(
        configuredAccountID: "did:plc:secondary", accounts: accounts,
        activeAccountDID: "did:plc:active", isAppLockEnabled: false,
        defaults: defaults, now: now.addingTimeInterval(TimeInterval(index))
      ).url
    }
    #expect(urls.count == 2)
    for url in urls {
      let resolution = try resolve(url.absoluteString, defaults: defaults, now: now.addingTimeInterval(5))
      #expect(resolution.targetDID == "did:plc:secondary")
      #expect(resolution.opensComposer)
    }
  }

  @Test("Under App Lock a widget configured for an account still composes as that account")
  func lockedWidgetKeepsItsAccount() throws {
    let (defaults, suiteName) = try makeIsolatedDefaults()
    defer { defaults.removePersistentDomain(forName: suiteName) }

    let now = Date(timeIntervalSince1970: 1_760_000_000)
    let handoff = ComposeWidgetHandoff.resolve(
      configuredAccountID: "did:plc:secondary", accounts: [], activeAccountDID: nil,
      isAppLockEnabled: true, defaults: defaults, now: now)
    #expect(handoff.displayName == nil && handoff.handle == nil)
    #expect(handoff.isSignedIn)

    let url = try #require(handoff.url)
    let resolution = try resolve(url.absoluteString, defaults: defaults, now: now)
    #expect(resolution.targetDID == "did:plc:secondary")
  }
}

extension WidgetURLRouterTests {
  @Test("Search host routes to the Search tab without resetting Home or switching accounts")
  func searchHostRoutesToSearchTab() throws {
    let (defaults, suiteName) = try makeIsolatedDefaults()
    defer { defaults.removePersistentDomain(forName: suiteName) }

    #expect(WidgetDeepLink.Host.allNames.contains("search"))
    #expect(WidgetURLRouter.supportedHosts == WidgetDeepLink.Host.allNames)
    #expect(WidgetURLRouter.supportedHosts.contains("search"))

    let searchURL = try #require(TrendingWidgetSnapshot.searchURL)
    #expect(searchURL.absoluteString == "blue.catbird://search")

    let resolution = try resolve(
      searchURL.absoluteString,
      activeAccountDID: "did:plc:active",
      defaults: defaults
    )
    #expect(resolution.targetDID == "did:plc:active")
    #expect(resolution.command == .showTab(1, resetPath: false))
    #expect(!resolution.opensComposer)

    let now = Date(timeIntervalSince1970: 1_760_000_000)
    let token = try #require(
      WidgetHandoffStore.registerToken(
        forAccountDID: "did:plc:secondary",
        host: "search",
        slotKey: "search:did:plc:secondary",
        defaults: defaults,
        now: now
      )
    )
    let withToken = try resolve(
      "blue.catbird://search?token=\(token)&account=did:plc:attacker",
      activeAccountDID: "did:plc:active",
      defaults: defaults,
      now: now
    )
    #expect(withToken.targetDID == "did:plc:active")
    #expect(withToken.command == .showTab(1, resetPath: false))
  }

  @Test("FeedWidgetHandoff routes pinned feeds, curated lists, and secondary accounts")
  func feedWidgetHandoffRoutesPinnedListAndSecondaryAccount() throws {
    let (defaults, suiteName) = try makeIsolatedDefaults()
    defer { defaults.removePersistentDomain(forName: suiteName) }

    let now = Date(timeIntervalSince1970: 1_760_000_000)
    let secondaryDID = "did:plc:secondary"
    let accounts = [
      WidgetAccount(did: "did:plc:active", handle: "a.example", displayName: "A", avatarURL: nil),
      WidgetAccount(did: secondaryDID, handle: "b.example", displayName: "B", avatarURL: nil)
    ]

    let generatorRaw = "at://did:plc:abc/app.bsky.feed.generator/science"
    let generatorURI = try ATProtocolURI(uriString: generatorRaw)
    let pinnedHandoff = FeedWidgetHandoff.resolve(
      configuration: .init(feedKind: .pinnedFeed, selectedFeedURI: generatorRaw, configuredAccountID: secondaryDID),
      accounts: accounts,
      activeAccountDID: "did:plc:active",
      isAppLockEnabled: false,
      defaults: defaults,
      now: now
    )
    let pinnedURL = try #require(pinnedHandoff.url)
    let pinnedRes = try resolve(
      pinnedURL.absoluteString,
      activeAccountDID: "did:plc:active",
      defaults: defaults,
      now: now.addingTimeInterval(30)
    )
    #expect(pinnedRes.targetDID == secondaryDID)
    #expect(pinnedRes.command == .navigate(.feed(generatorURI), tabIndex: 0))

    let listRaw = "at://did:plc:abc/app.bsky.graph.list/curated"
    let listURI = try ATProtocolURI(uriString: listRaw)
    let listHandoff = FeedWidgetHandoff.resolve(
      configuration: .init(feedKind: .savedFeed, selectedFeedURI: listRaw),
      accounts: accounts,
      activeAccountDID: "did:plc:active",
      isAppLockEnabled: false,
      defaults: defaults,
      now: now
    )
    let listURL = try #require(listHandoff.url)
    let listRes = try resolve(
      listURL.absoluteString,
      activeAccountDID: "did:plc:active",
      defaults: defaults,
      now: now
    )
    #expect(listRes.targetDID == "did:plc:active")
    #expect(listRes.command == .navigate(.listFeed(listURI), tabIndex: 0))
  }

  @Test("Feed handoff tokens are host-bound and raw account parameters are ignored on feed routes")
  func feedWidgetHandoffEnforcesHostAndAccountSecurity() throws {
    let (defaults, suiteName) = try makeIsolatedDefaults()
    defer { defaults.removePersistentDomain(forName: suiteName) }

    let now = Date(timeIntervalSince1970: 1_760_000_000)
    let secondaryDID = "did:plc:secondary"
    let accounts = [
      WidgetAccount(did: "did:plc:active", handle: "a.example", displayName: "A", avatarURL: nil),
      WidgetAccount(did: secondaryDID, handle: "b.example", displayName: "B", avatarURL: nil)
    ]
    let generatorRaw = "at://did:plc:abc/app.bsky.feed.generator/science"
    let generatorURI = try ATProtocolURI(uriString: generatorRaw)

    let handoff = FeedWidgetHandoff.resolve(
      configuration: .init(feedKind: .pinnedFeed, selectedFeedURI: generatorRaw, configuredAccountID: secondaryDID),
      accounts: accounts,
      activeAccountDID: "did:plc:active",
      isAppLockEnabled: false,
      defaults: defaults,
      now: now
    )
    let handoffURL = try #require(handoff.url)
    let feedToken = try #require(
      URLComponents(url: handoffURL, resolvingAgainstBaseURL: false)?
        .queryItems?.first(where: { $0.name == "token" })?.value
    )
    let crossHostCompose = try resolve(
      "blue.catbird://compose?token=\(feedToken)",
      activeAccountDID: "did:plc:active",
      defaults: defaults,
      now: now
    )
    #expect(crossHostCompose.targetDID == "did:plc:active")
    #expect(!crossHostCompose.opensComposer)
    #expect(crossHostCompose.isRefusedCompose)

    let rawAccountFeed = try resolve(
      "blue.catbird://feed?account=did:plc:attacker&url=\(generatorRaw)",
      activeAccountDID: "did:plc:active",
      defaults: defaults,
      now: now
    )
    #expect(rawAccountFeed.targetDID == "did:plc:active")
    #expect(rawAccountFeed.command == .navigate(.feed(generatorURI), tabIndex: 0))
  }
}
