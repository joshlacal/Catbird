import CatbirdShared
import Foundation
import Testing
@testable import Catbird

@Suite("Share Composer Support & Account Switching", .serialized)
@MainActor
struct ShareComposerSupportTests {
  private let accountA = "did:plc:share-composer-a"
  private let accountB = "did:plc:share-composer-b"

  @Test func loadsMultiAccountSelectionWithActiveAccountDefault() throws {
    let suiteName = "test.share.accounts.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }

    let accounts = [
      WidgetAccount(did: accountA, handle: "alice.bsky.social", displayName: "Alice", avatarURL: nil),
      WidgetAccount(did: accountB, handle: "bob.bsky.social", displayName: "Bob", avatarURL: nil)
    ]
    let encoded = try #require(SharedIPCSerialization.encode(accounts, context: "ShareComposerSupportTests"))
    defaults.set(encoded, forKey: AppGroupConstants.UserDefaultsKeys.widgetAccounts)
    defaults.set(accountB, forKey: AppGroupConstants.UserDefaultsKeys.activeAccountDID)

    let selection = ShareComposerHelpers.loadAvailableAccounts(from: defaults)
    #expect(selection.accounts.count == 2)
    #expect(selection.defaultAccountDID == accountB)
  }

  @Test func fallsBackToActiveAccountDIDWhenWidgetAccountsMissing() throws {
    let suiteName = "test.share.fallback.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }

    defaults.set(accountA, forKey: AppGroupConstants.UserDefaultsKeys.activeAccountDID)

    let selection = ShareComposerHelpers.loadAvailableAccounts(from: defaults)
    #expect(selection.accounts.count == 1)
    #expect(selection.accounts.first?.did == accountA)
    #expect(selection.defaultAccountDID == accountA)
  }

  @Test func warningBannerMessagesCoverExcessPhotosAndMixedMedia() {
    #expect(
      ShareComposerHelpers.warningBannerMessage(
        droppedExcessImageCount: 0,
        hasMixedMediaConflict: false,
        selectedChoice: .photos
      ) == nil
    )

    let excessOne = ShareComposerHelpers.warningBannerMessage(
      droppedExcessImageCount: 1,
      hasMixedMediaConflict: false,
      selectedChoice: .photos
    )
    #expect(excessOne == "1 extra photo was not included (limit: 4 photos)")

    let excessTwo = ShareComposerHelpers.warningBannerMessage(
      droppedExcessImageCount: 2,
      hasMixedMediaConflict: false,
      selectedChoice: .photos
    )
    #expect(excessTwo == "2 extra photos were not included (limit: 4 photos)")

    let mixed = ShareComposerHelpers.warningBannerMessage(
      droppedExcessImageCount: 0,
      hasMixedMediaConflict: true,
      selectedChoice: .video
    )
    #expect(mixed == "Bluesky posts support photos or 1 video, not both.")
  }

  @Test func graphemeCounterAndShareURLBuilderWorkCorrectly() throws {
    #expect(ShareComposerHelpers.remainingGraphemes(for: "Hello") == 295)
    #expect(ShareComposerHelpers.remainingGraphemes(for: "👨‍👩‍👧‍👦") == 299)
    #expect(ShareComposerHelpers.remainingGraphemes(for: String(repeating: "a", count: 305)) == -5)

    let handoffURL = try #require(ShareComposerHelpers.shareHandoffURL(accountDID: accountB))
    let components = try #require(URLComponents(url: handoffURL, resolvingAgainstBaseURL: false))
    #expect(components.scheme == "blue.catbird")
    #expect(components.host == "share")
    #expect(components.queryItems?.first(where: { $0.name == "account" })?.value == accountB)
  }

  @Test func deduplicatesWebURLsAndFiltersFileURLs() throws {
    let webA = try #require(URL(string: "https://catbird.blue/post"))
    let webB = try #require(URL(string: "https://bsky.app"))
    let fileURL = URL(fileURLWithPath: "/tmp/image.jpg")

    let kept = ShareComposerHelpers.deduplicatedURLs(
      [webA, fileURL, webA, webB],
      excludingText: "Check out \(webB.absoluteString)"
    )
    #expect(kept == [webA])
  }

  @Test func pendingShareAccountSwitchTargetResolvesOnlyKnownNonActiveAccount() throws {
    let suiteName = "test.share.account-switch.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }

    defaults.set([accountA, accountB], forKey: IncomingSharedDraftHandler.knownAccountDIDsKey)

    let payloadForB = SharedIncomingPayload(
      accountDID: accountB,
      text: "Draft for secondary account",
      urls: [],
      imageURLs: [],
      images: nil,
      videoURLs: []
    )
    defaults.set(try JSONEncoder().encode(payloadForB), forKey: IncomingSharedDraftHandler.payloadKey)

    // Active is A, payload owner is known account B -> switch to B.
    let target = IncomingSharedDraftHandler.pendingShareAccountSwitchTarget(
      requestedAccountDID: accountB,
      activeAccountDID: accountA,
      defaults: defaults
    )
    #expect(target == accountB)

    // Active is already B -> no switch needed.
    let sameAccount = IncomingSharedDraftHandler.pendingShareAccountSwitchTarget(
      requestedAccountDID: accountB,
      activeAccountDID: accountB,
      defaults: defaults
    )
    #expect(sameAccount == nil)

    // Owner B is signed out (not in knownAccountDIDs) -> never switch.
    defaults.set([accountA], forKey: IncomingSharedDraftHandler.knownAccountDIDsKey)
    let signedOut = IncomingSharedDraftHandler.pendingShareAccountSwitchTarget(
      requestedAccountDID: accountB,
      activeAccountDID: accountA,
      defaults: defaults
    )
    #expect(signedOut == nil)

    // Legacy unscoped payload -> never switch.
    let legacyPayload = SharedIncomingPayload(
      accountDID: nil,
      text: "Unscoped",
      urls: [],
      imageURLs: [],
      images: nil,
      videoURLs: []
    )
    defaults.set(try JSONEncoder().encode(legacyPayload), forKey: IncomingSharedDraftHandler.payloadKey)
    let legacyTarget = IncomingSharedDraftHandler.pendingShareAccountSwitchTarget(
      requestedAccountDID: accountB,
      activeAccountDID: accountA,
      defaults: defaults
    )
    #expect(legacyTarget == nil)
  }

  @Test func overLimitTextRemainsSubmittableWithNegativeCounterWarning() {
    let overLimitText = String(repeating: "a", count: ShareComposerLimits.maxGraphemes + 150)
    #expect(ShareComposerHelpers.remainingGraphemes(for: overLimitText) == -150)
    #expect(
      ShareComposerHelpers.canSubmitContent(
        text: overLimitText,
        urls: [],
        hasPhotos: false,
        hasVideo: false
      )
    )
    #expect(
      !ShareComposerHelpers.canSubmitContent(
        text: "   \n  ",
        urls: [],
        hasPhotos: false,
        hasVideo: false
      )
    )
  }

  @Test func pendingShareAccountSwitchTargetSupportsQueuedEntriesAcrossAccounts() throws {
    let suiteName = "test.share.queue-account-switch.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }

    defaults.set([accountA, accountB], forKey: IncomingSharedDraftHandler.knownAccountDIDsKey)

    let entryA = PendingSharedDraftEntry(
      payload: SharedIncomingPayload(accountDID: accountA, text: "Saved for A")
    )
    let entryB = PendingSharedDraftEntry(
      payload: SharedIncomingPayload(accountDID: accountB, text: "Saved for B")
    )
    #expect(PendingSharedDraftQueue.saveEntries([entryA, entryB], to: defaults))

    let switchToB = IncomingSharedDraftHandler.pendingShareAccountSwitchTarget(
      requestedAccountDID: accountB,
      activeAccountDID: accountA,
      defaults: defaults
    )
    #expect(switchToB == accountB)

    let stayOnA = IncomingSharedDraftHandler.pendingShareAccountSwitchTarget(
      requestedAccountDID: accountA,
      activeAccountDID: accountA,
      defaults: defaults
    )
    #expect(stayOnA == nil)
  }
}
