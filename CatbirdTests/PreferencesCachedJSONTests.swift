import Foundation
import Petrel
import SwiftData
import Testing
@testable import Catbird

@Suite("Preferences @CachedJSON decode caching and persistence", .serialized)
@MainActor
struct PreferencesCachedJSONTests {

  @Test("All 14 JSON columns decode once on repeated reads and update immediately on write")
  func all14ColumnsCacheDecodesAndUpdateOnWrite() throws {
    let config = ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none)
    let container = try ModelContainer(for: Preferences.self, configurations: config)
    let did = "did:plc:cached-json-\(UUID().uuidString)"
    let labelerDID = try DID(didString: "did:plc:labelerexample12345678")
    let suffix = UUID().uuidString

    // Seed all 14 JSON-backed columns in SwiftData.
    let seeded = Preferences(accountDID: did)
    seeded.pinnedFeeds = ["following", "at://\(did)/app.bsky.feed.generator/pinned-\(suffix)"]
    seeded.savedFeeds = ["at://\(did)/app.bsky.feed.generator/saved-\(suffix)"]
    seeded.contentLabelPrefs = [
      ContentLabelPreference(labelerDid: labelerDID, label: "lbl-\(suffix)", visibility: "warn")
    ]
    seeded.threadViewPref = ThreadViewPreference(sort: "oldest-\(suffix)", prioritizeFollowedUsers: true)
    seeded.feedViewPref = FeedViewPreference(
      hideReplies: false,
      hideRepliesByUnfollowed: true,
      hideRepliesByLikeCount: 7,
      hideReposts: false,
      hideQuotePosts: true
    )
    seeded.mutedWords = [
      MutedWord(id: "mw-\(suffix)", value: "spoiler-\(suffix)", targets: ["content"], actorTarget: "all", expiresAt: nil)
    ]
    seeded.hiddenPosts = ["at://\(did)/app.bsky.feed.post/hidden-\(suffix)"]
    seeded.labelers = [LabelerPreference(did: labelerDID)]
    seeded.nuxStates = [NuxState(id: "nux-\(suffix)", completed: true, data: "v1", expiresAt: nil)]
    seeded.interests = ["swift-\(suffix)", "art-\(suffix)"]
    seeded.queuedNudges = ["nudge-\(suffix)"]
    seeded.postInteractionSettingsPref = AppBskyActorDefs.PostInteractionSettingsPref(
      threadgateAllowRules: [],
      postgateEmbeddingRules: []
    )
    seeded.verificationPrefs = AppBskyActorDefs.VerificationPrefs(hideBadges: true)
    seeded.contentLanguages = ["en", "ja"]

    let writeContext = ModelContext(container)
    writeContext.insert(seeded)
    try writeContext.save()

    // Clear all 14 caches so a freshly fetched SwiftData row must decode once per column.
    Preferences.__pinnedFeedsCache.clear()
    Preferences.__savedFeedsCache.clear()
    Preferences.__contentLabelPrefsCache.clear()
    Preferences.__threadViewPrefCache.clear()
    Preferences.__feedViewPrefCache.clear()
    Preferences.__mutedWordsCache.clear()
    Preferences.__hiddenPostsCache.clear()
    Preferences.__labelersCache.clear()
    Preferences.__nuxStatesCache.clear()
    Preferences.__interestsCache.clear()
    Preferences.__queuedNudgesCache.clear()
    Preferences.__postInteractionSettingsPrefCache.clear()
    Preferences.__verificationPrefsCache.clear()
    Preferences.__contentLanguagesCache.clear()

    let readContext = ModelContext(container)
    let reloaded = try #require(
      try readContext.fetch(FetchDescriptor<Preferences>(predicate: #Predicate { $0.accountDID == did })).first
    )

    let missesBefore = (
      pinned: Preferences.__pinnedFeedsCache.missCount,
      saved: Preferences.__savedFeedsCache.missCount,
      contentLabels: Preferences.__contentLabelPrefsCache.missCount,
      threadView: Preferences.__threadViewPrefCache.missCount,
      feedView: Preferences.__feedViewPrefCache.missCount,
      mutedWords: Preferences.__mutedWordsCache.missCount,
      hiddenPosts: Preferences.__hiddenPostsCache.missCount,
      labelers: Preferences.__labelersCache.missCount,
      nuxStates: Preferences.__nuxStatesCache.missCount,
      interests: Preferences.__interestsCache.missCount,
      queuedNudges: Preferences.__queuedNudgesCache.missCount,
      postInteraction: Preferences.__postInteractionSettingsPrefCache.missCount,
      verification: Preferences.__verificationPrefsCache.missCount,
      contentLanguages: Preferences.__contentLanguagesCache.missCount
    )

    // Read every single column 25 times. Each must decode at most once (1 miss, 24 cache hits).
    for _ in 0..<25 {
      #expect(reloaded.pinnedFeeds == ["following", "at://\(did)/app.bsky.feed.generator/pinned-\(suffix)"])
      #expect(reloaded.savedFeeds == ["at://\(did)/app.bsky.feed.generator/saved-\(suffix)"])
      #expect(reloaded.contentLabelPrefs.first?.label == "lbl-\(suffix)")
      #expect(reloaded.threadViewPref?.sort == "oldest-\(suffix)")
      #expect(reloaded.feedViewPref?.hideRepliesByLikeCount == 7)
      #expect(reloaded.mutedWords.first?.id == "mw-\(suffix)")
      #expect(reloaded.hiddenPosts == ["at://\(did)/app.bsky.feed.post/hidden-\(suffix)"])
      #expect(reloaded.labelers.first?.did == labelerDID)
      #expect(reloaded.nuxStates.first?.id == "nux-\(suffix)")
      #expect(reloaded.interests == ["swift-\(suffix)", "art-\(suffix)"])
      #expect(reloaded.queuedNudges == ["nudge-\(suffix)"])
      #expect(reloaded.postInteractionSettingsPref != nil)
      #expect(reloaded.verificationPrefs?.hideBadges == true)
      #expect(reloaded.contentLanguages == ["en", "ja"])
    }

    #expect(Preferences.__pinnedFeedsCache.missCount == missesBefore.pinned + 1)
    #expect(Preferences.__savedFeedsCache.missCount == missesBefore.saved + 1)
    #expect(Preferences.__contentLabelPrefsCache.missCount == missesBefore.contentLabels + 1)
    #expect(Preferences.__threadViewPrefCache.missCount == missesBefore.threadView + 1)
    #expect(Preferences.__feedViewPrefCache.missCount == missesBefore.feedView + 1)
    #expect(Preferences.__mutedWordsCache.missCount == missesBefore.mutedWords + 1)
    #expect(Preferences.__hiddenPostsCache.missCount == missesBefore.hiddenPosts + 1)
    #expect(Preferences.__labelersCache.missCount == missesBefore.labelers + 1)
    #expect(Preferences.__nuxStatesCache.missCount == missesBefore.nuxStates + 1)
    #expect(Preferences.__interestsCache.missCount == missesBefore.interests + 1)
    #expect(Preferences.__queuedNudgesCache.missCount == missesBefore.queuedNudges + 1)
    #expect(Preferences.__postInteractionSettingsPrefCache.missCount == missesBefore.postInteraction + 1)
    #expect(Preferences.__verificationPrefsCache.missCount == missesBefore.verification + 1)
    #expect(Preferences.__contentLanguagesCache.missCount == missesBefore.contentLanguages + 1)

    // Updating values reflects immediately on read and primes the cache (zero extra decode misses).
    reloaded.pinnedFeeds = ["following", "at://\(did)/app.bsky.feed.generator/updated-\(suffix)"]
    reloaded.hiddenPosts = []
    reloaded.interests = ["updated-\(suffix)"]
    reloaded.queuedNudges = ["nudge-2-\(suffix)"]
    reloaded.contentLanguages = ["fr"]
    reloaded.threadViewPref = ThreadViewPreference(sort: "newest", prioritizeFollowedUsers: false)
    reloaded.postInteractionSettingsPref = nil
    reloaded.verificationPrefs = AppBskyActorDefs.VerificationPrefs(hideBadges: false)

    #expect(reloaded.pinnedFeeds == ["following", "at://\(did)/app.bsky.feed.generator/updated-\(suffix)"])
    #expect(reloaded.hiddenPosts.isEmpty)
    #expect(reloaded.interests == ["updated-\(suffix)"])
    #expect(reloaded.queuedNudges == ["nudge-2-\(suffix)"])
    #expect(reloaded.contentLanguages == ["fr"])
    #expect(reloaded.threadViewPref == ThreadViewPreference(sort: "newest", prioritizeFollowedUsers: false))
    #expect(reloaded.postInteractionSettingsPref == nil)
    #expect(reloaded.verificationPrefs?.hideBadges == false)

    #expect(Preferences.__pinnedFeedsCache.missCount == missesBefore.pinned + 1)
    #expect(Preferences.__hiddenPostsCache.missCount == missesBefore.hiddenPosts + 1)
    #expect(Preferences.__interestsCache.missCount == missesBefore.interests + 1)
    #expect(Preferences.__queuedNudgesCache.missCount == missesBefore.queuedNudges + 1)
    #expect(Preferences.__contentLanguagesCache.missCount == missesBefore.contentLanguages + 1)
    #expect(Preferences.__threadViewPrefCache.missCount == missesBefore.threadView + 1)
    #expect(Preferences.__verificationPrefsCache.missCount == missesBefore.verification + 1)
  }

  @Test("Multiple Preferences instances stay isolated and defaults/nil clearing work cleanly")
  func multiInstanceIsolationAndDefaults() {
    let accountA = Preferences(
      accountDID: "did:plc:prefs-a",
      interests: ["music"],
      contentLanguages: ["en", "de"],
      verificationPrefs: AppBskyActorDefs.VerificationPrefs(hideBadges: true)
    )
    let accountB = Preferences(
      accountDID: "did:plc:prefs-b",
      interests: ["science", "books"],
      contentLanguages: ["es"]
    )

    #expect(accountA.interests == ["music"])
    #expect(accountB.interests == ["science", "books"])
    #expect(accountA.contentLanguages == ["en", "de"])
    #expect(accountB.contentLanguages == ["es"])
    #expect(accountA.verificationPrefs?.hideBadges == true)
    #expect(accountB.verificationPrefs == nil)
    #expect(accountB.threadViewPref == nil)
    #expect(accountB.feedViewPref == nil)
    #expect(accountB.postInteractionSettingsPref == nil)

    // Snapshot & equality preserve all cached JSON fields.
    let snap = accountA.detachedSnapshot()
    #expect(snap.isContentEqual(to: accountA))
    #expect(!snap.isContentEqual(to: accountB))

    // Clearing optional preference resets to nil.
    accountA.verificationPrefs = nil
    #expect(accountA.verificationPrefs == nil)
  }
}
