import CatbirdShared
import Foundation
import Petrel
import Testing

@testable import Catbird

@Suite("Unified filtered drawer and Activity Filters")
@MainActor
struct NotificationUnifiedFilteredDrawerTests {
  private static let viewerDID = "did:plc:viewer1234567890"
  private static let intelDID = AutomatedFunnelLabelPolicy.primaryLabelerDID
  private static let referenceNow = Date(timeIntervalSince1970: 1_800_000_000)

  @Test("partitionGroups routes automated accounts into filteredAutomated without dropping them")
  func partitionGroupsCollectsAutomatedAccounts() throws {
    let botDID = "did:plc:weatherbot"
    let humanDID = "did:plc:human1"
    let botLabel = try makeLabel(val: "bot", uri: botDID, src: botDID)
    let botNotification = try makeNotification(
      reason: "like",
      token: "bot-like",
      authorDID: botDID,
      labels: [botLabel],
      timestamp: 200
    )
    let humanNotification = try makeNotification(
      reason: "like",
      token: "human-like",
      authorDID: humanDID,
      timestamp: 100
    )
    let source = [makeGroup(id: "likes-group", notifications: [botNotification, humanNotification])]

    var preferences = NotificationPreferences()
    preferences.filterAutomatedAccounts = .notFollowing

    let partitioned = NotificationListVisibilityPolicy.partitionGroups(
      source,
      preferences: preferences,
      accountDID: Self.viewerDID,
      now: Self.referenceNow
    )
    #expect(partitioned.visible.count == 1)
    #expect(partitioned.visible[0].id == "likes-group")
    #expect(partitioned.visible[0].notifications.map(\.uri) == [humanNotification.uri])
    #expect(partitioned.filteredAutomated.count == 1)
    #expect(partitioned.filteredAutomated[0].id == "likes-group_filteredAutomated")
    #expect(partitioned.filteredAutomated[0].notifications.map(\.uri) == [botNotification.uri])
    #expect(partitioned.filteredSpam.isEmpty)
    #expect(!NotificationListVisibilityPolicy.allows(botNotification, preferences: preferences, now: Self.referenceNow))

    preferences.filterAutomatedAccounts = .off
    let restored = NotificationListVisibilityPolicy.partitionGroups(
      source,
      preferences: preferences,
      accountDID: Self.viewerDID,
      now: Self.referenceNow
    )
    #expect(restored.visible.count == 1)
    #expect(restored.visible[0].notifications.map(\.uri) == [botNotification.uri, humanNotification.uri])
    #expect(restored.filteredAutomated.isEmpty)
  }

  @Test("Category-off drops stay excluded from filteredAutomated and filteredSpam")
  func categoryOffDropsRemainExcludedFromDrawer() throws {
    let botDID = "did:plc:mutedbot"
    let botLabel = try makeLabel(val: "bot", uri: botDID, src: botDID)
    let botLike = try makeNotification(reason: "like", token: "muted-bot", authorDID: botDID, labels: [botLabel])
    var preferences = NotificationPreferences()
    preferences.filterAutomatedAccounts = .all
    preferences.like = .init(include: "all", list: false, push: false)

    let partitioned = NotificationListVisibilityPolicy.partitionGroups(
      [makeGroup(id: "muted-like", notifications: [botLike])],
      preferences: preferences,
      accountDID: Self.viewerDID,
      now: Self.referenceNow
    )
    #expect(partitioned.visible.isEmpty)
    #expect(partitioned.filteredAutomated.isEmpty)
    #expect(partitioned.filteredSpam.isEmpty)
  }

  @Test("foldedReasonTitles emits Automated Account and deduplicates alongside spam labels")
  func foldedReasonTitlesEmitsAutomatedAccountAndDeduplicatesSpam() throws {
    let botDID = "did:plc:spambot1"
    let botLabel = try makeLabel(val: "bot", uri: botDID, src: botDID)
    let followSpamLabel = try makeLabel(val: "follow-spam", uri: botDID, src: Self.intelDID)
    let notification = try makeNotification(
      reason: "follow",
      token: "bot-follow",
      authorDID: botDID,
      labels: [botLabel, followSpamLabel]
    )
    let group = makeGroup(id: "bot-follow-group", type: .follow, notifications: [notification])
    let policy = AutomatedFunnelTestFixtures.policy()

    var preferences = NotificationPreferences()
    preferences.filterAutomatedAccounts = .notFollowing
    preferences.filterSuspectedSpam = true

    let partitioned = NotificationListVisibilityPolicy.partitionGroups(
      [group],
      preferences: preferences,
      accountDID: Self.viewerDID,
      now: Self.referenceNow
    )
    #expect(partitioned.filteredAutomated.count == 1)
    #expect(partitioned.filteredSpam.isEmpty)

    let reasons = NotificationModeration.foldedReasonTitles(
      for: group,
      policy: policy,
      preferences: preferences,
      accountDID: Self.viewerDID,
      now: Self.referenceNow
    )
    #expect(reasons == [NotificationModeration.automatedAccountReasonTitle, "Follow Spam"])
  }

  @Test("mergeFoldedGroups deduplicates IDs and sorts deterministically by page and timestamp")
  func mergeFoldedGroupsDeduplicatesAndSorts() throws {
    let page0New = makeGroup(
      id: "p0-new",
      notifications: [try makeNotification(reason: "reply", token: "p0-new", timestamp: 300)],
      pageNumber: 0
    )
    let page0TieFirst = makeGroup(
      id: "p0-tie-a",
      notifications: [try makeNotification(reason: "reply", token: "p0-tie-a", timestamp: 200)],
      pageNumber: 0
    )
    let page0TieSecond = makeGroup(
      id: "p0-tie-b",
      notifications: [try makeNotification(reason: "reply", token: "p0-tie-b", timestamp: 200)],
      pageNumber: 0
    )
    let page1Newer = makeGroup(
      id: "p1-newer",
      notifications: [try makeNotification(reason: "reply", token: "p1-newer", timestamp: 900)],
      pageNumber: 1
    )

    let merged = NotificationsViewModel.mergeFoldedGroups(
      [page1Newer, page0TieFirst],
      [page0TieSecond, page0TieFirst],
      [page0New]
    )
    #expect(merged.map(\.id) == ["p0-new", "p0-tie-a", "p0-tie-b", "p1-newer"])
  }

  @Test("FoldedSpamNotificationsRow subtitle adapts to automated-only, spam-only, and mixed reasons")
  func foldedRowSubtitleAdaptsToReasons() {
    let automated = NotificationModeration.automatedAccountReasonTitle
    #expect(FoldedSpamNotificationsRow.subtitle(for: [automated]) == "Hidden automated accounts")
    #expect(
      FoldedSpamNotificationsRow.subtitle(for: ["Follow Spam"])
        == "Hidden suspected spam or cloaked mentions"
    )
    #expect(
      FoldedSpamNotificationsRow.subtitle(for: [automated, "Follow Spam"])
        == "Hidden automated accounts and suspected spam"
    )
  }

  @Test("NotificationActivityFilterSummary reports active state and ordinary empty copy")
  func activityFilterSummaryReportsActiveState() {
    var preferences = NotificationPreferences()
    #expect(!NotificationActivityFilterSummary.hasActiveFilters(preferences))

    let defaultAll = String(
      localized: NotificationActivityFilterSummary.emptyStateMessage(for: .all)
    )
    #expect(defaultAll == "Likes, replies, follows, and mentions will show up here.")

    let defaultMentions = String(
      localized: NotificationActivityFilterSummary.emptyStateMessage(for: .mentions)
    )
    #expect(defaultMentions == "Replies, mentions, and quotes will show up here.")

    preferences.filterAutomatedAccounts = .notFollowing
    #expect(NotificationActivityFilterSummary.hasActiveFilters(preferences))

    preferences.filterSuspectedSpam = true
    #expect(NotificationActivityFilterSummary.hasActiveFilters(preferences))

    preferences.filterAutomatedAccounts = .off
    #expect(NotificationActivityFilterSummary.hasActiveFilters(preferences))
  }
}

extension NotificationUnifiedFilteredDrawerTests {
  @Test("Hard moderation drops (!hide and adult-off) exclude automated bots from the Filtered drawer")
  func hardModerationDropsExcludeHiddenAndAdultBotsFromDrawer() throws {
    let bskyModerationDID = ModerationPrefs.blueskyModerationDID
    let hiddenBotNotif = try makeNotification(
      reason: "like",
      token: "hidden-bot",
      authorDID: "did:plc:hiddenbot1",
      labels: [
        try makeLabel(val: "bot", uri: "did:plc:hiddenbot1", src: "did:plc:hiddenbot1"),
        try makeLabel(val: "!hide", uri: "did:plc:hiddenbot1", src: bskyModerationDID)
      ],
      following: true,
      timestamp: 400
    )
    let cleanBotNotif = try makeNotification(
      reason: "like",
      token: "clean-bot",
      authorDID: "did:plc:cleanbot1",
      labels: [try makeLabel(val: "bot", uri: "did:plc:cleanbot1", src: "did:plc:cleanbot1")],
      timestamp: 300
    )
    let adultBotNotif = try makeNotification(
      reason: "like",
      token: "adult-bot",
      authorDID: "did:plc:adultbot1",
      labels: [
        try makeLabel(val: "bot", uri: "did:plc:adultbot1", src: "did:plc:adultbot1"),
        try makeLabel(val: "porn", uri: "did:plc:adultbot1", src: bskyModerationDID)
      ],
      timestamp: 200
    )

    var preferences = NotificationPreferences()
    preferences.filterAutomatedAccounts = .all

    let projected = NotificationsViewModel.projectNotificationGroups(
      [makeGroup(id: "bots-group", notifications: [hiddenBotNotif, cleanBotNotif, adultBotNotif])],
      preferences: preferences,
      policy: makeAdultOffPolicy(),
      accountDID: Self.viewerDID,
      now: Self.referenceNow
    )

    #expect(projected.visible.isEmpty)
    #expect(projected.foldedSpam.count == 1)
    #expect(projected.foldedSpam[0].notifications.map(\.uri) == [cleanBotNotif.uri])
  }

  @Test("!hide drops suspected-spam notifications even when follow-spam also matches")
  func hardModerationDropsExcludeHiddenSpamFromDrawer() throws {
    let hiddenSpamDID = "did:plc:hiddenspambot1"
    let hiddenSpamNotif = try makeNotification(
      reason: "follow",
      token: "hidden-spam",
      authorDID: hiddenSpamDID,
      labels: [
        try makeLabel(val: "follow-spam", uri: hiddenSpamDID, src: Self.intelDID),
        try makeLabel(val: "!hide", uri: hiddenSpamDID, src: ModerationPrefs.blueskyModerationDID)
      ],
      timestamp: 100
    )
    let group = makeGroup(id: "spam-group", type: .follow, notifications: [hiddenSpamNotif])
    var preferences = NotificationPreferences()
    preferences.filterSuspectedSpam = true

    let projected = NotificationsViewModel.projectNotificationGroups(
      [group],
      preferences: preferences,
      policy: makeAdultOffPolicy(),
      accountDID: Self.viewerDID,
      now: Self.referenceNow
    )
    #expect(projected.visible.isEmpty)
    #expect(projected.foldedSpam.isEmpty)

    let directModeration = NotificationModeration.partitionGroups(
      [group],
      policy: makeAdultOffPolicy(),
      now: Self.referenceNow
    )
    #expect(directModeration.visible.isEmpty)
    #expect(directModeration.foldedSpam.isEmpty)
  }

  @Test("Subject posts filtered by !hide stay dropped even for automated authors")
  func hardModeratedSubjectPostDropsAutomatedReplyFromDrawer() throws {
    let botDID = "did:plc:hiddenreplybot"
    let botReply = try makeNotification(
      reason: "reply",
      token: "hidden-reply",
      authorDID: botDID,
      labels: [try makeLabel(val: "bot", uri: botDID, src: botDID)]
    )
    let hiddenPostURI = try AutomatedFunnelTestFixtures.uri("hidden-reply", did: botDID).uriString()
    let hiddenSubjectPost = try AutomatedFunnelTestFixtures.makePost(
      .init(
        rkey: "hidden-reply",
        authorDID: botDID,
        postLabels: [try makeLabel(val: "!hide", uri: hiddenPostURI, src: ModerationPrefs.blueskyModerationDID)]
      )
    )
    let group = GroupedNotification(
      id: "hidden-reply-group",
      type: .reply,
      notifications: [botReply],
      subjectPost: hiddenSubjectPost,
      parentPost: nil,
      pageNumber: 0
    )

    var preferences = NotificationPreferences()
    preferences.filterAutomatedAccounts = .notFollowing

    let projected = NotificationsViewModel.projectNotificationGroups(
      [group],
      preferences: preferences,
      policy: AutomatedFunnelTestFixtures.policy(),
      accountDID: Self.viewerDID,
      now: Self.referenceNow
    )
    #expect(projected.visible.isEmpty)
    #expect(projected.foldedSpam.isEmpty)
  }

  private func makeAdultOffPolicy() -> ModerationPolicy {
    ModerationPolicy(
      accountDID: Self.viewerDID,
      serverAdultContentEnabled: false,
      contentLabelPrefs: [],
      labelerDIDs: [],
      labelerDefinitions: [:],
      isConfirmed: true
    )
  }

  private func makeLabel(
    val: String,
    uri: String,
    src: String
  ) throws -> ComAtprotoLabelDefs.Label {
    ComAtprotoLabelDefs.Label(
      ver: 1,
      src: try DID(didString: src),
      uri: URI(uriString: uri),
      val: val,
      cts: ATProtocolDate(date: Self.referenceNow),
      exp: ATProtocolDate(date: Self.referenceNow.addingTimeInterval(3_600))
    )
  }

  private func makeNotification(
    reason: String,
    token: String,
    authorDID: String = "did:plc:author1",
    labels: [ComAtprotoLabelDefs.Label]? = nil,
    following: Bool = false,
    timestamp: TimeInterval = 1_800_000_000
  ) throws -> AppBskyNotificationListNotifications.Notification {
    let followURI = try ATProtocolURI(uriString: "at://\(Self.viewerDID)/app.bsky.graph.follow/\(token)")
    let author = AppBskyActorDefs.ProfileView(
      did: try DID(didString: authorDID),
      handle: try Handle(handleString: "\(token).bsky.social"),
      displayName: "Author \(token)",
      viewer: following ? AppBskyActorDefs.ViewerState(following: followURI) : nil,
      labels: labels
    )
    return AppBskyNotificationListNotifications.Notification(
      uri: try ATProtocolURI(uriString: "at://\(authorDID)/app.bsky.feed.post/\(token)"),
      cid: CIDString(try CID.parse("bafyreihdwdcefgh4dqkjv67uzcmw7ojee6xedzdetojuzjevtenxquvyku")),
      author: author,
      reason: reason,
      record: .data(.object([:])),
      isRead: false,
      indexedAt: ATProtocolDate(date: Date(timeIntervalSince1970: timestamp))
    )
  }

  private func makeGroup(
    id: String,
    type: NotificationType = .like,
    notifications: [AppBskyNotificationListNotifications.Notification],
    pageNumber: Int = 0
  ) -> GroupedNotification {
    GroupedNotification(
      id: id,
      type: type,
      notifications: notifications,
      subjectPost: nil,
      parentPost: nil,
      pageNumber: pageNumber
    )
  }
}
