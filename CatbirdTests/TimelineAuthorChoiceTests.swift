import Foundation
import Petrel
import Testing

@testable import Catbird

// MARK: - Hide From Timeline / Slow Down

@Suite("Hide from timeline and slow down")
struct TimelineAuthorChoiceTests {
  private static let viewerDID = "did:plc:viewer000000000000000001"
  private static let aliceDID = "did:plc:alice0000000000000000002"
  private static let bobDID = "did:plc:bob000000000000000000004"
  private static let day = Date(timeIntervalSince1970: 1_750_000_000)

  @Test("A hidden account's posts, reposts and replies to it leave the timeline")
  func hiddenAuthorIsFiltered() throws {
    let alicePost = try feedItem(did: Self.aliceDID, rkey: "a1")
    let bobRepostOfAlice = try feedItem(did: Self.aliceDID, rkey: "a2", repostedBy: Self.bobDID)
    let aliceRepostOfBob = try feedItem(did: Self.bobDID, rkey: "b1", repostedBy: Self.aliceDID)
    let bobPost = try feedItem(did: Self.bobDID, rkey: "b2")

    var settings = makeSettings()
    let service = ContentFilterService()
    #expect(service.shouldShowFeedViewPost(alicePost, settings: settings))

    settings.timelineHiddenAuthors = [Self.aliceDID]
    #expect(!service.shouldShowFeedViewPost(alicePost, settings: settings))
    #expect(!service.shouldShowFeedViewPost(bobRepostOfAlice, settings: settings))
    #expect(!service.shouldShowFeedViewPost(aliceRepostOfBob, settings: settings))
    #expect(service.shouldShowFeedViewPost(bobPost, settings: settings))
  }

  @Test("Your own posts are never hidden or slowed down")
  func ownPostsAlwaysShow() async throws {
    let ownPost = try feedItem(did: Self.viewerDID, rkey: "me1")
    var settings = makeSettings()
    settings.timelineHiddenAuthors = [Self.viewerDID]
    #expect(ContentFilterService().shouldShowFeedViewPost(ownPost, settings: settings))

    let ledger = TimelinePacingLedger(storageKey: nil, defaults: nil)
    ledger.setLimits([Self.viewerDID: 0])
    let slices = await FeedTuner().tune([ownPost], filterSettings: makeSettings())
    #expect(ledger.pace(slices, viewerDID: Self.viewerDID).count == 1)
  }

  @Test("Slow down shows the first posts of the day, keeps showing them, and hides the rest")
  func slowDownCapsPerDay() async throws {
    let ledger = TimelinePacingLedger(storageKey: nil, defaults: nil, calendar: utcCalendar())
    ledger.setLimits([Self.aliceDID: 2])

    let first = try feedItem(did: Self.aliceDID, rkey: "p1", indexedAt: Self.day.addingTimeInterval(120))
    let second = try feedItem(did: Self.aliceDID, rkey: "p2", indexedAt: Self.day.addingTimeInterval(60))
    let third = try feedItem(did: Self.aliceDID, rkey: "p3", indexedAt: Self.day)
    let bob = try feedItem(did: Self.bobDID, rkey: "b1", indexedAt: Self.day)
    let slices = await FeedTuner().tune([first, second, third, bob], filterSettings: makeSettings())

    let shown = ledger.pace(slices, viewerDID: Self.viewerDID).map(\.id)
    let expected = [first, second, bob].map { $0.post.uri.uriString() }
    #expect(shown == expected)
    // A refresh re-filters the same posts: the ones already shown stay, the rest stay hidden.
    #expect(ledger.pace(slices, viewerDID: Self.viewerDID).map(\.id) == expected)

    let nextDay = try feedItem(did: Self.aliceDID, rkey: "p4", indexedAt: Self.day.addingTimeInterval(86_400))
    let nextSlices = await FeedTuner().tune([nextDay], filterSettings: makeSettings())
    #expect(ledger.pace(nextSlices, viewerDID: Self.viewerDID).count == 1)
  }

  @Test("Posts hidden by another filter don't use up the daily limit")
  func filteredPostsDoNotCount() async throws {
    let ledger = TimelinePacingLedger(storageKey: nil, defaults: nil, calendar: utcCalendar())
    ledger.setLimits([Self.aliceDID: 1])
    let settings = makeSettings(hiddenPosts: ["at://\(Self.aliceDID)/app.bsky.feed.post/hidden"])

    let hidden = try feedItem(did: Self.aliceDID, rkey: "hidden", indexedAt: Self.day.addingTimeInterval(30))
    let visible = try feedItem(did: Self.aliceDID, rkey: "visible", indexedAt: Self.day)
    // The tuner drops the hidden post first; pacing then admits the next one.
    let slices = await FeedTuner().tune([hidden, visible], filterSettings: settings)
    let shown = ledger.pace(slices, viewerDID: Self.viewerDID).map(\.id)
    #expect(shown == [visible.post.uri.uriString()])
  }

  @Test("The slow-down ledger survives relaunch")
  func ledgerPersists() throws {
    let suite = "TimelineAuthorChoiceTests.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }

    let item = try TimelineItemOwner(feedItem(did: Self.aliceDID, rkey: "p1", indexedAt: Self.day))
    let later = try TimelineItemOwner(feedItem(did: Self.aliceDID, rkey: "p2", indexedAt: Self.day))
    let first = TimelinePacingLedger(storageKey: "ledger", defaults: defaults, calendar: utcCalendar())
    first.setLimits([Self.aliceDID: 1])
    #expect(first.admits(item))

    let relaunched = TimelinePacingLedger(storageKey: "ledger", defaults: defaults, calendar: utcCalendar())
    relaunched.setLimits([Self.aliceDID: 1])
    #expect(relaunched.admits(item))
    #expect(!relaunched.admits(later))
  }

  @Test("Hiding and slowing down replace each other and are saved per account on this device")
  func settingsAreExclusiveAndPersisted() throws {
    let suite = "TimelineAuthorChoiceTests.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }

    let settings = FeedFilterSettings(accountDID: Self.viewerDID, defaults: defaults)
    settings.setTimelinePace(.three, for: Self.aliceDID)
    #expect(settings.timelinePace(for: Self.aliceDID) == .three)
    #expect(!settings.timelinePacingLedger.isEmpty)

    settings.setHiddenFromTimeline(true, for: Self.aliceDID)
    #expect(settings.isHiddenFromTimeline(Self.aliceDID))
    #expect(settings.timelinePace(for: Self.aliceDID) == nil)

    settings.setTimelinePace(.one, for: Self.bobDID)
    let reloaded = FeedFilterSettings(accountDID: Self.viewerDID, defaults: defaults)
    #expect(reloaded.isHiddenFromTimeline(Self.aliceDID))
    #expect(reloaded.timelinePace(for: Self.bobDID) == .one)

    let otherAccount = FeedFilterSettings(accountDID: "did:plc:someoneelse0000000000009", defaults: defaults)
    #expect(otherAccount.timelineHiddenAuthorDIDs.isEmpty)
    #expect(otherAccount.timelineSlowedAuthors.isEmpty)
  }

  @Test("Only Following, feeds and lists use these choices")
  func feedTypeGate() throws {
    let uri = try ATProtocolURI(uriString: "at://\(Self.aliceDID)/app.bsky.feed.generator/x")
    #expect(FetchType.timeline.appliesTimelineAuthorChoices)
    #expect(FetchType.feed(uri).appliesTimelineAuthorChoices)
    #expect(FetchType.list(uri).appliesTimelineAuthorChoices)
    #expect(!FetchType.author(Self.aliceDID).appliesTimelineAuthorChoices)
    #expect(!FetchType.likes(Self.aliceDID).appliesTimelineAuthorChoices)
  }

  @Test("Hidden Reposts removes that account's reposts but keeps their own posts")
  func hiddenRepostsApply() throws {
    var settings = makeSettings()
    settings.hiddenRepostAuthors = [Self.aliceDID]
    let service = ContentFilterService()
    #expect(
      !service.shouldShowFeedViewPost(
        try feedItem(did: Self.bobDID, rkey: "b1", repostedBy: Self.aliceDID), settings: settings))
    #expect(service.shouldShowFeedViewPost(try feedItem(did: Self.aliceDID, rkey: "a1"), settings: settings))
  }

  @Test("Hide Reposts hides reposts but keeps pinned posts")
  func hideRepostsKeepsPinnedPosts() throws {
    let settings = makeSettings(hideReposts: true)
    let service = ContentFilterService()
    let repost = try feedItem(did: Self.bobDID, rkey: "r1", repostedBy: Self.aliceDID)
    let pinned = try feedItem(did: Self.bobDID, rkey: "p1", reason: .appBskyFeedDefsReasonPin(.init()))
    #expect(!service.shouldShowFeedViewPost(repost, settings: settings))
    #expect(service.shouldShowFeedViewPost(pinned, settings: settings))
  }

  // MARK: - Fixtures

  private func utcCalendar() -> Calendar {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "UTC") ?? .gmt
    return calendar
  }

  private func makeSettings(hiddenPosts: Set<String> = [], hideReposts: Bool = false) -> FeedTunerSettings {
    var settings = FeedTunerSettings(
      hideReplies: false, hideRepliesByUnfollowed: false, hideRepliesByLikeCount: nil,
      hideReposts: hideReposts, hideQuotePosts: false, hideNonPreferredLanguages: false,
      preferredLanguages: [], mutedUsers: [], blockedUsers: [],
      hideLinks: false, onlyTextPosts: false, onlyMediaPosts: false,
      hiddenPosts: hiddenPosts, currentUserDid: Self.viewerDID
    )
    settings.moderationPolicy = ModerationPolicy(
      accountDID: Self.viewerDID, serverAdultContentEnabled: true, contentLabelPrefs: [],
      labelerDIDs: [], labelerDefinitions: [:], isConfirmed: true
    )
    return settings
  }

  private func profile(_ did: String) throws -> AppBskyActorDefs.ProfileViewBasic {
    AppBskyActorDefs.ProfileViewBasic(
      did: try DID(didString: did), handle: try Handle(handleString: "\(did.suffix(6)).test"),
      displayName: String(did.suffix(6)), pronouns: nil, avatar: nil, associated: nil, viewer: nil,
      labels: [], createdAt: nil, verification: nil, status: nil, debug: nil
    )
  }

  private func feedItem(
    did: String,
    rkey: String,
    repostedBy: String? = nil,
    reason explicitReason: AppBskyFeedDefs.FeedViewPostReasonUnion? = nil,
    indexedAt: Date = Self.day
  ) throws -> AppBskyFeedDefs.FeedViewPost {
    let record = AppBskyFeedPost(
      text: "Post \(rkey)", entities: nil, facets: nil, reply: nil, embed: nil,
      langs: nil, labels: nil, tags: nil, createdAt: ATProtocolDate(date: indexedAt)
    )
    let post = AppBskyFeedDefs.PostView(
      uri: try ATProtocolURI(uriString: "at://\(did)/app.bsky.feed.post/\(rkey)"),
      cid: CIDString(CID.fromDAGCBOR(Data("cid-\(did)-\(rkey)".utf8))),
      author: try profile(did), record: .record(record), embed: nil,
      bookmarkCount: nil, replyCount: 0, repostCount: 0, likeCount: 0, quoteCount: nil,
      indexedAt: ATProtocolDate(date: indexedAt), viewer: nil, labels: [], threadgate: nil, debug: nil
    )
    let reason: AppBskyFeedDefs.FeedViewPostReasonUnion? = try explicitReason ?? repostedBy.map {
      .appBskyFeedDefsReasonRepost(.init(by: try profile($0), indexedAt: ATProtocolDate(date: indexedAt)))
    }
    return AppBskyFeedDefs.FeedViewPost(post: post, reply: nil, reason: reason, feedContext: nil, reqId: nil)
  }
}

// MARK: - Smart Filter Fixes

@Suite("Smart Filter rule matching")
struct SmartFilterHomeWideTests {
  @Test("Rules saved during setup with the old everyone target apply to all of Home")
  func legacyEveryoneTargetIsHomeWide() {
    let rule = FeedFilterRule(
      accountDID: "did:plc:me", rawText: "Onboarding Discourse: Cool Makers & Craft",
      targetActorDID: FeedFilterRule.legacyEveryoneTarget, actorRoles: [.contentAuthor],
      postKinds: [.reply], semanticGroups: [SemanticPredicateGroup(alternatives: [.behavior(.activeConflict)])],
      action: .collapse
    )
    let compiled = CompiledSmartFilterRules(rules: [rule])
    #expect(compiled.homeWideRules.count == 1)
    #expect(compiled.rulesByActor.isEmpty)
    #expect(rule.displayText == "Fold replies and quotes that turn into arguments")
  }

  @Test("Setup topic rules show a plain name")
  func onboardingQuietDisplayText() {
    let rule = FeedFilterRule(
      accountDID: "did:plc:me", rawText: "Onboarding Quiet: Sports [c42]", targetActorDID: "did:plc:me",
      actorRoles: [.contentAuthor], postKinds: [.original], action: .hide
    )
    #expect(rule.displayText == "Fewer posts about Sports")
  }

  @Test("A rule about replies and reposts still matches the person's own replies")
  func repliesAndRepostsKeepAuthorRole() throws {
    let both = try SmartFilterRuleCompiler.compileDeterministically(
      "Hide replies and reposts from this person", accountDID: "did:plc:me", targetActorDID: "did:plc:alice"
    )
    #expect(both.actorRoles == [.contentAuthor, .repostActor])
    let repostsOnly = try SmartFilterRuleCompiler.compileDeterministically(
      "Hide reposts from this person", accountDID: "did:plc:me", targetActorDID: "did:plc:alice"
    )
    #expect(repostsOnly.actorRoles == [.repostActor])
  }

  @Test("The arguments preset compiles")
  func argumentsPresetCompiles() throws {
    let rule = try SmartFilterRuleCompiler.compileDeterministically(
      "Collapse arguments", accountDID: "did:plc:me", targetActorDID: "did:plc:me"
    )
    #expect(rule.semanticGroups == [SemanticPredicateGroup(alternatives: [.behavior(.activeConflict)])])
    #expect(rule.effectiveAction == .collapse)
  }
}
