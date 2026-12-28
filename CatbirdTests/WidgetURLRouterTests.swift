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

  @Test("Untrusted web URLs on feed?url= fall back to the Home timeline")
  func feedWebURLsFallBackToHomeTimeline() throws {
    let (defaults, suiteName) = try makeIsolatedDefaults()
    defer { defaults.removePersistentDomain(forName: suiteName) }

    let evil = try resolve(
      "blue.catbird://feed?url=https://evil.example",
      defaults: defaults
    )
    #expect(evil.command == .showTab(0, resetPath: true))
    #expect(!evil.opensComposer)

    let intentPivot = try resolve(
      "blue.catbird://feed?url=https://bsky.app/intent/compose?text=hi",
      defaults: defaults
    )
    #expect(intentPivot.command == .showTab(0, resetPath: true))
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
    #expect(postRes.command == .showTab(0, resetPath: true))

    let timelineRes = try resolve(
      "blue.catbird://feed/timeline",
      defaults: defaults
    )
    #expect(timelineRes.command == .showTab(0, resetPath: true))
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
