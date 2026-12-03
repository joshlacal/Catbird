//
//  ChatDraftHandoffStorageTests.swift
//  CatbirdTests
//
//  Where a Siri / Shortcuts draft for an encrypted chat waits until its
//  conversation claims it: only in the Keychain, never in defaults, scoped to
//  one account and one conversation, and gone after a day, a sign-out or an
//  account removal.
//

import CatbirdMLSCore
import Foundation
import Security
import Testing

@testable import Catbird

@Suite("Chat draft handoff storage") @MainActor
struct ChatDraftHandoffStorageTests {
  private static let conversationA = "550e8400-e29b-41d4-a716-446655440000"
  private static let conversationB = "6ba7b810-9dad-41d1-80b4-00c04fd430c8"
  private static let alice = "did:plc:alice0000000000000000000"
  private static let bob = "did:plc:bob00000000000000000000"

  /// A fake Keychain, a throwaway defaults suite standing in for the App
  /// Group, a clock the test moves, and the signed-in account.
  @MainActor
  private final class Harness {
    let keychain = InMemoryCircleKeychain()
    let suiteName = "chat-draft-handoff-tests-\(UUID().uuidString)"
    let defaults: UserDefaults
    var clock = Date(timeIntervalSince1970: 1_800_000_000)
    var signedIn: String? = ChatDraftHandoffStorageTests.alice

    init() {
      defaults = UserDefaults(suiteName: suiteName)!
    }

    deinit {
      UserDefaults().removePersistentDomain(forName: suiteName)
    }

    var vault: ChatDraftVault {
      ChatDraftVault(keychain: keychain, legacyDefaults: [defaults], now: { self.clock })
    }

    /// A new handoff over the same storage: what the next app launch sees.
    func launch() -> ChatDraftHandoff {
      ChatDraftHandoff(vault: vault, currentAccountDID: { self.signedIn })
    }

    func storedData(for accountDID: String) -> Data? {
      try? keychain.read(
        service: ChatDraftVault.keychainService,
        account: ChatDraftVault.keychainAccount(for: accountDID))
    }

    /// What builds before the Keychain move wrote for `accountDID`.
    func seedLegacyPlaintext(
      _ text: String, accountDID: String, in target: UserDefaults? = nil
    ) throws {
      let json = try JSONSerialization.data(
        withJSONObject: ["conversationID": ChatDraftHandoffStorageTests.conversationA, "text": text])
      (target ?? defaults).set(json, forKey: ChatDraftVault.legacyDefaultsKey(for: accountDID))
    }
  }

  private static func draft(_ text: String, conversation: String?) -> PendingChatDraft {
    PendingChatDraft(conversationID: conversation, text: text)
  }

  /// True when any value stored in `domain` holds `text`, as a string or as
  /// UTF-8 bytes, at any depth.
  private static func contains(_ text: String, in value: Any) -> Bool {
    switch value {
    case let string as String:
      return string.contains(text)
    case let data as Data:
      return data.range(of: Data(text.utf8)) != nil
    case let array as [Any]:
      return array.contains { contains(text, in: $0) }
    case let dictionary as [String: Any]:
      return dictionary.contains { contains(text, in: $0.key) || contains(text, in: $0.value) }
    default:
      return false
    }
  }

  // MARK: - Round trip

  @Test func storedDraftPrefillsItsConversationExactlyOnce() throws {
    let harness = Harness()
    let handoff = harness.launch()
    try handoff.storeDurably(Self.draft("See you at six", conversation: Self.conversationA), accountDID: Self.alice)

    #expect(try handoff.consumeDurably(for: Self.conversationA, accountDID: Self.alice) == "See you at six")
    #expect(try handoff.consumeDurably(for: Self.conversationA, accountDID: Self.alice) == nil)
    #expect(harness.storedData(for: Self.alice) == nil)
  }

  @Test func storedDraftSurvivesTheAppBeingClosed() throws {
    let harness = Harness()
    try harness.launch().storeDurably(
      Self.draft("Running late", conversation: Self.conversationA), accountDID: Self.alice)

    let relaunched = harness.launch()
    #expect(try relaunched.consumeDurably(for: Self.conversationA, accountDID: Self.alice) == "Running late")
    #expect(try harness.launch().consumeDurably(for: Self.conversationA, accountDID: Self.alice) == nil)
  }

  @Test func storingPostsTheDraftNotificationForTheSignedInAccountOnly() throws {
    let harness = Harness()
    let handoff = harness.launch()
    var posts = 0
    let observer = NotificationCenter.default.addObserver(
      forName: ChatDraftHandoff.didStoreDraft, object: handoff, queue: nil
    ) { _ in
      MainActor.assumeIsolated { posts += 1 }
    }
    defer { NotificationCenter.default.removeObserver(observer) }

    try handoff.storeDurably(Self.draft("For Alice", conversation: Self.conversationA), accountDID: Self.alice)
    #expect(posts == 1)
    try handoff.storeDurably(Self.draft("For Bob", conversation: Self.conversationA), accountDID: Self.bob)
    #expect(posts == 1)
  }

  @Test func wildcardDraftGoesToTheNextConversationOpened() throws {
    let harness = Harness()
    try harness.launch().storeDurably(Self.draft("Pick a chat", conversation: nil), accountDID: Self.alice)

    let relaunched = harness.launch()
    #expect(try relaunched.consumeDurably(for: Self.conversationB, accountDID: Self.alice) == "Pick a chat")
    #expect(try relaunched.consumeDurably(for: Self.conversationA, accountDID: Self.alice) == nil)
  }

  // MARK: - Scoping

  @Test func anotherAccountCannotClaimTheDraft() throws {
    let harness = Harness()
    try harness.launch().storeDurably(
      Self.draft("Only for Alice", conversation: Self.conversationA), accountDID: Self.alice)

    harness.signedIn = Self.bob
    let asBob = harness.launch()
    #expect(try asBob.consumeDurably(for: Self.conversationA, accountDID: Self.bob) == nil)
    // Alice's draft is not handed out while Bob is the signed-in account.
    #expect(try asBob.consumeDurably(for: Self.conversationA, accountDID: Self.alice) == nil)
    #expect(harness.storedData(for: Self.alice) != nil)

    harness.signedIn = Self.alice
    #expect(try harness.launch().consumeDurably(for: Self.conversationA, accountDID: Self.alice) == "Only for Alice")
  }

  @Test func anotherConversationCannotClaimTheDraft() throws {
    let harness = Harness()
    let handoff = harness.launch()
    try handoff.storeDurably(Self.draft("For A", conversation: Self.conversationA), accountDID: Self.alice)

    #expect(try handoff.consumeDurably(for: Self.conversationB, accountDID: Self.alice) == nil)
    #expect(try handoff.consumeDurably(for: "not-a-conversation-id", accountDID: Self.alice) == nil)
    #expect(harness.storedData(for: Self.alice) != nil)
    #expect(try handoff.consumeDurably(for: Self.conversationA, accountDID: Self.alice) == "For A")
  }

  @Test func aNewDraftReplacesTheEarlierOne() throws {
    let harness = Harness()
    let handoff = harness.launch()
    try handoff.storeDurably(Self.draft("First", conversation: Self.conversationA), accountDID: Self.alice)
    try handoff.storeDurably(Self.draft("Second", conversation: Self.conversationB), accountDID: Self.alice)

    #expect(try handoff.consumeDurably(for: Self.conversationA, accountDID: Self.alice) == nil)
    #expect(try handoff.consumeDurably(for: Self.conversationB, accountDID: Self.alice) == "Second")
  }

  // MARK: - Expiry

  @Test func unclaimedDraftExpiresAfterItsLifetime() throws {
    let harness = Harness()
    let handoff = harness.launch()
    try handoff.storeDurably(Self.draft("Stale", conversation: Self.conversationA), accountDID: Self.alice)

    harness.clock += ChatDraftVault.lifetime - 1
    #expect(harness.vault.accountsWithDeadDrafts().isEmpty)
    #expect(try harness.vault.load(accountDID: Self.alice)?.text == "Stale")

    harness.clock += 1
    // Neither a relaunch nor the process that stored it hands out the draft.
    #expect(try harness.launch().consumeDurably(for: Self.conversationA, accountDID: Self.alice) == nil)
    #expect(harness.storedData(for: Self.alice) == nil)
    #expect(try handoff.consumeDurably(for: Self.conversationA, accountDID: Self.alice) == nil)
  }

  @Test func launchSweepDeletesExpiredAndUnreadableDraftsOnly() throws {
    let harness = Harness()
    try harness.vault.save(conversationID: Self.conversationA, text: "Old", accountDID: Self.alice)
    harness.clock += ChatDraftVault.lifetime + 60
    try harness.vault.save(conversationID: Self.conversationA, text: "Fresh", accountDID: Self.bob)
    let carol = "did:plc:carol0000000000000000000"
    try harness.keychain.write(
      service: ChatDraftVault.keychainService, account: carol,
      data: Data("not json".utf8), accessibility: ChatDraftVault.accessibility)

    let dead = harness.vault.accountsWithDeadDrafts()
    #expect(Set(dead) == [Self.alice, carol])
    harness.launch().discardDeadDrafts(accounts: dead)

    #expect(harness.storedData(for: Self.alice) == nil)
    #expect(harness.storedData(for: carol) == nil)
    #expect(try harness.vault.load(accountDID: Self.bob)?.text == "Fresh")
  }

  @Test func aDraftStampedFarInTheFutureIsNotKept() throws {
    let harness = Harness()
    try harness.vault.save(conversationID: nil, text: "Clock went back", accountDID: Self.alice)

    harness.clock -= ChatDraftVault.lifetime + 60
    #expect(try harness.vault.load(accountDID: Self.alice) == nil)
    #expect(harness.storedData(for: Self.alice) == nil)
  }

  // MARK: - Nothing readable on disk

  @Test func storingWritesOnlyADeviceBoundKeychainItem() throws {
    let harness = Harness()
    let mixedCaseDID = "did:web:Example.COM"
    try harness.launch().storeDurably(
      Self.draft("Secret plan", conversation: Self.conversationA), accountDID: mixedCaseDID)

    #expect(try harness.keychain.accounts(service: ChatDraftVault.keychainService) == ["did:web:example.com"])
    #expect(
      harness.keychain.accessibility(service: ChatDraftVault.keychainService, account: "did:web:example.com")
        == kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly as String)
    #expect((harness.defaults.persistentDomain(forName: harness.suiteName) ?? [:]).isEmpty)
  }

  @Test func storingLeavesNoDraftTextInDefaults() throws {
    let harness = Harness()
    try harness.seedLegacyPlaintext("Old plaintext for Alice", accountDID: Self.alice)
    try harness.seedLegacyPlaintext("Old plaintext for Bob", accountDID: Self.bob)
    harness.defaults.set("kept", forKey: "blue.catbird.unrelated")

    try harness.launch().storeDurably(
      Self.draft("New secret text", conversation: Self.conversationA), accountDID: Self.alice)

    var domain = harness.defaults.persistentDomain(forName: harness.suiteName) ?? [:]
    #expect(domain[ChatDraftVault.legacyDefaultsKey(for: Self.alice)] == nil)
    #expect(!Self.contains("New secret text", in: domain))
    #expect(!Self.contains("Old plaintext for Alice", in: domain))

    // Launch housekeeping clears every other account's leftover too.
    harness.vault.purgeLegacyPlaintext()
    domain = harness.defaults.persistentDomain(forName: harness.suiteName) ?? [:]
    #expect(!Self.contains("Old plaintext", in: domain))
    #expect(domain.keys.sorted() == ["blue.catbird.unrelated"])
  }

  /// The same check against the real App Group and standard suites.
  @Test func storingLeavesNoDraftTextInTheRealAppGroupDefaults() throws {
    let did = "did:plc:draft-test-\(UUID().uuidString.lowercased())"
    let marker = "draft-marker-\(UUID().uuidString)"
    let harness = Harness()
    let suites = ChatDraftVault.systemLegacyDefaults
    let appGroup = try #require(UserDefaults(suiteName: MLSAppGroupStorage.appGroupIdentifier))
    for suite in suites {
      try harness.seedLegacyPlaintext("legacy \(marker)", accountDID: did, in: suite)
    }
    defer {
      for suite in suites { suite.removeObject(forKey: ChatDraftVault.legacyDefaultsKey(for: did)) }
    }
    #expect(Self.contains(marker, in: appGroup.dictionaryRepresentation()))

    harness.signedIn = did
    let handoff = ChatDraftHandoff(
      vault: ChatDraftVault(keychain: harness.keychain), currentAccountDID: { harness.signedIn })
    try handoff.storeDurably(Self.draft("new \(marker)", conversation: Self.conversationA), accountDID: did)

    for suite in suites {
      #expect(!Self.contains(marker, in: suite.dictionaryRepresentation()))
    }
    #expect(try handoff.consumeDurably(for: Self.conversationA, accountDID: did) == "new \(marker)")
  }

  // MARK: - Sign-out and account removal

  @Test func purgeErasesOneAccountAndLeavesTheOther() throws {
    let harness = Harness()
    let handoff = harness.launch()
    try handoff.storeDurably(Self.draft("Alice text", conversation: Self.conversationA), accountDID: Self.alice)
    try handoff.storeDurably(Self.draft("Bob text", conversation: Self.conversationA), accountDID: Self.bob)
    try harness.seedLegacyPlaintext("Alice legacy", accountDID: Self.alice)

    harness.vault.purge(accountDID: Self.alice)
    handoff.forgetDraft(accountDID: Self.alice)

    #expect(harness.storedData(for: Self.alice) == nil)
    #expect(harness.defaults.object(forKey: ChatDraftVault.legacyDefaultsKey(for: Self.alice)) == nil)
    // The copy held in memory is gone as well, not just the stored one.
    #expect(try handoff.consumeDurably(for: Self.conversationA, accountDID: Self.alice) == nil)
    #expect(handoff.consume(for: Self.conversationA) == nil)
    #expect(try harness.vault.load(accountDID: Self.bob)?.text == "Bob text")
  }

  /// End to end through the real Keychain: the wipe that sign-out, account
  /// removal and account deletion all run erases the stored draft.
  @Test func wipingAnAccountsLocalChatDataErasesItsStoredDraft() throws {
    let did = "did:plc:draft-test-\(UUID().uuidString.lowercased())"
    let vault = ChatDraftVault()
    let account = ChatDraftVault.keychainAccount(for: did)
    let system = SystemCircleKeychain()
    defer { try? system.delete(service: ChatDraftVault.keychainService, account: account) }

    try vault.save(conversationID: Self.conversationA, text: "Wipe me", accountDID: did)
    #expect(try vault.load(accountDID: did)?.text == "Wipe me")

    var query = SystemCircleKeychain.baseQuery(service: ChatDraftVault.keychainService, account: account)
    query[kSecReturnAttributes as String] = true
    query[kSecMatchLimit as String] = kSecMatchLimitOne
    var result: CFTypeRef?
    #expect(SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess)
    let attributes = try #require(result as? [String: Any])
    #expect(
      attributes[kSecAttrAccessible as String] as? String
        == kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly as String)
    #expect((attributes[kSecAttrSynchronizable as String] as? NSNumber)?.boolValue != true)
    // The widget, notification and share extensions only hold the shared group.
    let group = attributes[kSecAttrAccessGroup as String] as? String ?? ""
    #expect(!group.hasSuffix("blue.catbird.shared"))

    let root = FileManager.default.temporaryDirectory
      .appendingPathComponent("chat-draft-wipe-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let harness = Harness()
    AppState.wipeLocalMLSArtifacts(
      for: did, storageRoot: root, keystore: Wave0RecordingKeyStore(),
      sharedDefaults: harness.defaults, receiptPurgeDefaults: harness.defaults)

    #expect(try system.read(service: ChatDraftVault.keychainService, account: account) == nil)
  }
}
