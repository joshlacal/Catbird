import CatbirdShared
import Foundation
import Testing

@Suite("WidgetHandoffStore")
struct WidgetHandoffStoreTests {
  private func makeIsolatedDefaults() throws -> (UserDefaults, String) {
    let suiteName = "blue.catbird.tests.widget-handoff.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suiteName))
    defaults.removePersistentDomain(forName: suiteName)
    return (defaults, suiteName)
  }

  private func register(
    did: String,
    host: String = "compose",
    slotKey: String? = nil,
    defaults: UserDefaults,
    now: Date = Date(timeIntervalSince1970: 1_760_000_000)
  ) throws -> String {
    try #require(
      WidgetHandoffStore.registerToken(
        forAccountDID: did,
        host: host,
        slotKey: slotKey ?? "\(host):\(did)",
        defaults: defaults,
        now: now
      )
    )
  }

  @Test("Registered token resolves repeatedly until expiry")
  func registeredTokenResolvesRepeatedly() throws {
    let (defaults, suiteName) = try makeIsolatedDefaults()
    defer { defaults.removePersistentDomain(forName: suiteName) }

    let now = Date(timeIntervalSince1970: 1_760_000_000)
    let token = try register(did: "did:plc:alice123", defaults: defaults, now: now)

    #expect(!token.isEmpty)
    #expect(!token.contains("did:plc:alice123"))
    #expect(
      WidgetHandoffStore.resolveAccountDID(
        forToken: token, expectedHost: "compose", defaults: defaults, now: now.addingTimeInterval(60)
      ) == "did:plc:alice123"
    )
    #expect(
      WidgetHandoffStore.resolveAccountDID(
        forToken: token, expectedHost: "COMPOSE", defaults: defaults,
        now: now.addingTimeInterval(WidgetHandoffStore.tokenTTL - 1)
      ) == "did:plc:alice123"
    )
  }

  @Test("Token expires after 24-hour TTL")
  func tokenExpiresAfterTTL() throws {
    let (defaults, suiteName) = try makeIsolatedDefaults()
    defer { defaults.removePersistentDomain(forName: suiteName) }

    let now = Date(timeIntervalSince1970: 1_760_000_000)
    let token = try register(did: "did:plc:alice123", defaults: defaults, now: now)
    let atExpiry = now.addingTimeInterval(WidgetHandoffStore.tokenTTL)

    #expect(
      WidgetHandoffStore.resolveAccountDID(
        forToken: token, expectedHost: "compose", defaults: defaults, now: atExpiry
      ) == nil
    )
    #expect(defaults.data(forKey: WidgetHandoffStore.storageKey) == nil)
  }

  @Test("Token is bound to its registered host")
  func tokenHostBinding() throws {
    let (defaults, suiteName) = try makeIsolatedDefaults()
    defer { defaults.removePersistentDomain(forName: suiteName) }

    let now = Date(timeIntervalSince1970: 1_760_000_000)
    let token = try register(did: "did:plc:alice123", defaults: defaults, now: now)

    #expect(
      WidgetHandoffStore.resolveAccountDID(
        forToken: token, expectedHost: "feed", defaults: defaults, now: now
      ) == nil
    )
    #expect(
      WidgetHandoffStore.resolveAccountDID(
        forToken: token, expectedHost: "profile", defaults: defaults, now: now
      ) == nil
    )
    #expect(
      WidgetHandoffStore.resolveAccountDID(
        forToken: token, expectedHost: "compose", defaults: defaults, now: now
      ) == "did:plc:alice123"
    )
  }

  @Test("A slot keeps one token per account and extends it on refresh")
  func slotTokenReuseAndMultiAccountCoexistence() throws {
    let (defaults, suiteName) = try makeIsolatedDefaults()
    defer { defaults.removePersistentDomain(forName: suiteName) }

    let now = Date(timeIntervalSince1970: 1_760_000_000)
    let aliceToken1 = try register(did: "did:plc:alice", slotKey: "slot", defaults: defaults, now: now)
    let bobToken = try register(did: "did:plc:bob", slotKey: "slot", defaults: defaults, now: now)
    let aliceToken2 = try register(
      did: "did:plc:alice", slotKey: "slot", defaults: defaults, now: now.addingTimeInterval(10)
    )

    #expect(aliceToken1 == aliceToken2)
    #expect(aliceToken1 != bobToken)

    let coexistTime = now.addingTimeInterval(20)
    #expect(
      WidgetHandoffStore.resolveAccountDID(
        forToken: aliceToken1, expectedHost: "compose", defaults: defaults, now: coexistTime
      ) == "did:plc:alice"
    )
    #expect(
      WidgetHandoffStore.resolveAccountDID(
        forToken: bobToken, expectedHost: "compose", defaults: defaults, now: coexistTime
      ) == "did:plc:bob"
    )

    // Past the first registration's lifetime, inside the refreshed one.
    let afterOriginalExpiry = now.addingTimeInterval(WidgetHandoffStore.tokenTTL + 5)
    #expect(
      WidgetHandoffStore.resolveAccountDID(
        forToken: aliceToken1, expectedHost: "compose", defaults: defaults, now: afterOriginalExpiry
      ) == "did:plc:alice"
    )
    #expect(
      WidgetHandoffStore.resolveAccountDID(
        forToken: bobToken, expectedHost: "compose", defaults: defaults, now: afterOriginalExpiry
      ) == nil
    )
  }

  @Test("Logout purge removes only the signed-out account tokens")
  func purgeTokensForAccountDID() throws {
    let (defaults, suiteName) = try makeIsolatedDefaults()
    defer { defaults.removePersistentDomain(forName: suiteName) }

    let now = Date(timeIntervalSince1970: 1_760_000_000)
    let aliceToken = try register(did: "did:plc:alice", defaults: defaults, now: now)
    let bobToken = try register(did: "did:plc:bob", defaults: defaults, now: now)

    WidgetHandoffStore.purgeTokens(forAccountDID: "did:plc:alice", defaults: defaults)

    #expect(
      WidgetHandoffStore.resolveAccountDID(
        forToken: aliceToken, expectedHost: "compose", defaults: defaults, now: now
      ) == nil
    )
    #expect(
      WidgetHandoffStore.resolveAccountDID(
        forToken: bobToken, expectedHost: "compose", defaults: defaults, now: now
      ) == "did:plc:bob"
    )
  }

  @Test("Store bounds maximum entry count by evicting oldest entries")
  func maxEntriesEvictsOldest() throws {
    let (defaults, suiteName) = try makeIsolatedDefaults()
    defer { defaults.removePersistentDomain(forName: suiteName) }

    let baseDate = Date(timeIntervalSince1970: 1_760_000_000)
    let total = WidgetHandoffStore.maxEntries + 5
    var tokens: [String] = []
    for index in 0..<total {
      tokens.append(
        try register(
          did: "did:plc:acct\(index)",
          slotKey: "slot:\(index)",
          defaults: defaults,
          now: baseDate.addingTimeInterval(TimeInterval(index))
        )
      )
    }

    let checkTime = baseDate.addingTimeInterval(TimeInterval(total + 1))
    for index in 0..<5 {
      #expect(
        WidgetHandoffStore.resolveAccountDID(
          forToken: tokens[index], expectedHost: "compose", defaults: defaults, now: checkTime
        ) == nil
      )
    }
    for index in 5..<total {
      #expect(
        WidgetHandoffStore.resolveAccountDID(
          forToken: tokens[index], expectedHost: "compose", defaults: defaults, now: checkTime
        ) == "did:plc:acct\(index)"
      )
    }
  }

  @Test("Empty inputs and unknown tokens return nil")
  func rejectsEmptyAndUnknownInputs() throws {
    let (defaults, suiteName) = try makeIsolatedDefaults()
    defer { defaults.removePersistentDomain(forName: suiteName) }

    #expect(
      WidgetHandoffStore.registerToken(
        forAccountDID: "", host: "compose", slotKey: "slot", defaults: defaults
      ) == nil
    )
    #expect(
      WidgetHandoffStore.registerToken(
        forAccountDID: "did:plc:alice", host: "", slotKey: "slot", defaults: defaults
      ) == nil
    )
    #expect(
      WidgetHandoffStore.resolveAccountDID(
        forToken: "nonexistent", expectedHost: "compose", defaults: defaults
      ) == nil
    )
  }
}
