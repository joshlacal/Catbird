import Foundation
import Petrel
import Testing

@testable import Catbird

@MainActor
@Suite("Notification actor inspection counts and routing")
struct NotificationActorInspectionTests {
  private let timestamp = ATProtocolDate(date: Date(timeIntervalSince1970: 1_700_000_000))

  private func makeNotification(
    index: Int,
    reason: String,
    reasonSubject: ATProtocolURI? = nil,
    record: ATProtocolUnknown = .data(.object([:]))
  ) throws -> AppBskyNotificationListNotifications.Notification {
    let did = try DID(didString: "did:web:actor\(index).test")
    let handle = try Handle(handleString: "actor\(index).test")
    let author = AppBskyActorDefs.ProfileView(
      did: did,
      handle: handle,
      displayName: "Actor \(index)"
    )
    let uri = try ATProtocolURI(uriString: "at://did:web:actor\(index).test/app.bsky.actor.profile/self")
    let cid = CIDString(CID.fromBlob(Data("notif-\(index)".utf8)))
    return AppBskyNotificationListNotifications.Notification(
      uri: uri,
      cid: cid,
      author: author,
      reason: reason,
      reasonSubject: reasonSubject,
      record: record,
      starterPack: nil,
      isRead: false,
      indexedAt: timestamp,
      labels: nil
    )
  }

  private func makeGroup(
    type: NotificationType,
    reason: String,
    sampleCount: Int,
    reportedCount: Int? = nil,
    subjectPostURI: ATProtocolURI? = nil,
    reasonSubject: ATProtocolURI? = nil,
    record: ATProtocolUnknown = .data(.object([:]))
  ) throws -> GroupedNotification {
    let notifications = try (1...sampleCount).map { idx in
      try makeNotification(index: idx, reason: reason, reasonSubject: reasonSubject, record: record)
    }
    let subjectPost = try subjectPostURI.map { uri in
      PublicPostTestFixtures.makePostView(
        uri: uri,
        authorDID: try DID(didString: "did:web:viewer.test")
      )
    }
    return GroupedNotification(
      id: "grouped:test-\(type.rawValue)",
      type: type,
      notifications: notifications,
      subjectPost: subjectPost,
      parentPost: nil,
      pageNumber: 0,
      reportedCount: reportedCount
    )
  }

  @Test func overflowCountAndVoiceOverLabelMatchDisplayCount() {
    // 20-person follow group with 2 sampled actors -> +18, "Show all 20 people"
    #expect(NotificationActorInspection.overflowCount(renderedCount: min(3, 2), totalCount: 20) == 18)
    #expect(NotificationActorInspection.overflowAccessibilityLabel(totalCount: 20) == "Show all 20 people")

    // 42-person like group with 10 sampled actors -> +39, "Show all 42 people"
    #expect(NotificationActorInspection.overflowCount(renderedCount: min(3, 10), totalCount: 42) == 39)
    #expect(NotificationActorInspection.overflowAccessibilityLabel(totalCount: 42) == "Show all 42 people")

    // 14-person repost group with 3 sampled actors -> +11, "Show all 14 people"
    #expect(NotificationActorInspection.overflowCount(renderedCount: min(3, 3), totalCount: 14) == 11)

    // Complete 3-person group -> no overflow pill
    #expect(NotificationActorInspection.overflowCount(renderedCount: min(3, 3), totalCount: 3) == 0)

    // Complete 5-person group -> +2
    #expect(NotificationActorInspection.overflowCount(renderedCount: min(3, 5), totalCount: 5) == 2)
  }

  @Test func truncatedLikeGroupsRouteToPostLikes() throws {
    let postURI = try ATProtocolURI(uriString: "at://did:web:viewer.test/app.bsky.feed.post/post1")
    let likeGroup = try makeGroup(
      type: .like,
      reason: "like",
      sampleCount: 10,
      reportedCount: 42,
      subjectPostURI: postURI,
      reasonSubject: postURI
    )
    #expect(NotificationActorInspection.route(for: likeGroup) == .postLikes(postURI.uriString()))

    let repostRecordURI = try ATProtocolURI(uriString: "at://did:web:viewer.test/app.bsky.feed.repost/rep1")
    let likeViaRepostGroup = try makeGroup(
      type: .likeViaRepost,
      reason: "like-via-repost",
      sampleCount: 3,
      reportedCount: 15,
      subjectPostURI: postURI,
      reasonSubject: repostRecordURI
    )
    #expect(NotificationActorInspection.route(for: likeViaRepostGroup) == .postLikes(postURI.uriString()))

    let feedURI = try ATProtocolURI(uriString: "at://did:web:viewer.test/app.bsky.feed.generator/my-feed")
    let feedLikeGroup = try makeGroup(
      type: .feedgenLike,
      reason: "like",
      sampleCount: 3,
      reportedCount: 12,
      reasonSubject: feedURI
    )
    #expect(NotificationActorInspection.route(for: feedLikeGroup) == .postLikes(feedURI.uriString()))
  }

  @Test func truncatedRepostGroupsRouteToPostReposts() throws {
    let postURI = try ATProtocolURI(uriString: "at://did:web:viewer.test/app.bsky.feed.post/post2")
    let repostGroup = try makeGroup(
      type: .repost,
      reason: "repost",
      sampleCount: 3,
      reportedCount: 14,
      subjectPostURI: postURI,
      reasonSubject: postURI
    )
    #expect(NotificationActorInspection.route(for: repostGroup) == .postReposts(postURI.uriString()))

    let repostRecordURI = try ATProtocolURI(uriString: "at://did:web:viewer.test/app.bsky.feed.repost/rep2")
    let repostViaRepostGroup = try makeGroup(
      type: .repostViaRepost,
      reason: "repost-via-repost",
      sampleCount: 3,
      reportedCount: 9,
      subjectPostURI: postURI,
      reasonSubject: repostRecordURI
    )
    #expect(NotificationActorInspection.route(for: repostViaRepostGroup) == .postReposts(postURI.uriString()))
  }

  @Test func completeSmallGroupsStayInActorsSheetWithoutExtraNetworkCalls() throws {
    let postURI = try ATProtocolURI(uriString: "at://did:web:viewer.test/app.bsky.feed.post/post3")
    let completeLikes = try makeGroup(
      type: .like,
      reason: "like",
      sampleCount: 5,
      reportedCount: nil,
      subjectPostURI: postURI,
      reasonSubject: postURI
    )
    #expect(NotificationActorInspection.route(for: completeLikes) == .sheet)
    #expect(
      NotificationActorInspection.truncationFooterText(
        for: completeLikes,
        actorCount: 5
      ) == nil
    )
  }

  @Test func repeatedActorsDoNotMakeACompleteGroupLookTruncated() throws {
    let actors = [1, 2, 3, 4, 1]
    let notifications = try actors.map { try makeNotification(index: $0, reason: "like") }
    func group(reportedCount: Int) -> GroupedNotification {
      GroupedNotification(
        id: "repeated-actor",
        type: .like,
        notifications: notifications,
        subjectPost: nil,
        parentPost: nil,
        pageNumber: 0,
        reportedCount: reportedCount
      )
    }

    #expect(NotificationActorInspection.truncationFooterText(for: group(reportedCount: 5), actorCount: 4) == nil)
    #expect(
      NotificationActorInspection.truncationFooterText(for: group(reportedCount: 8), actorCount: 4)
        == "Showing people from 5 of 8 notifications"
    )
  }

  @Test func truncatedStarterPackGroupFallsBackToSheetWithTruthfulFooter() throws {
    let packURI = try ATProtocolURI(uriString: "at://did:web:viewer.test/app.bsky.graph.starterpack/pack1")
    let starterPackGroup = try makeGroup(
      type: .starterpackJoined,
      reason: "starterpack-joined",
      sampleCount: 3,
      reportedCount: 15,
      reasonSubject: packURI
    )
    #expect(NotificationActorInspection.route(for: starterPackGroup) == .sheet)
    #expect(
      NotificationActorInspection.truncationFooterText(
        for: starterPackGroup,
        actorCount: 3
      ) == "Showing 3 of 15 people"
    )
  }
}
