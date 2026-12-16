import Foundation
import Petrel
import Testing

@testable import Catbird

@MainActor
@Suite("Notification timelines and grouped AppView pages")
struct GroupedNotificationTests {
  typealias API = AppBskyNotificationGetGroupedNotifications
  private let viewer = "did:web:viewer.test"
  private let timestamp = ATProtocolDate(date: Date(timeIntervalSince1970: 1_700_000_000))

  private actor Requests {
    var paths: [String] = []
    func add(_ path: String) { paths.append(path) }
  }

  private func group(_ id: String, _ kind: API.GroupKindUnion, count: Int = 1) -> API.Group {
    API.Group(id: id, isRead: false, indexedAt: timestamp, count: count, kind: kind)
  }

  private func page(id: String, cursor: String? = nil) throws -> API.Output {
    let actor = try RenderingFixtures.profile(did: "did:web:actor.test")
    let follow = group(
      id, .appBskyNotificationGetGroupedNotificationsFollowGroup(.init(items: [.init(actor: actor.did)])))
    return .init(cursor: cursor, groups: [follow], relatedViews: [.appBskyActorDefsProfileViewBasic(actor)])
  }

  @Test func keepsServerGroupsWithoutSelfDuplicatesOrContacts() throws {
    let actor = try RenderingFixtures.profile(did: "did:web:actor.test")
    let viewerProfile = try RenderingFixtures.profile(did: viewer)
    let follow = group(
      "event",
      .appBskyNotificationGetGroupedNotificationsFollowGroup(
        .init(items: [
          .init(actor: actor.did), .init(actor: actor.did), .init(actor: viewerProfile.did)
        ])), count: 3)
    let contact = group(
      "contact", .appBskyNotificationGetGroupedNotificationsContactMatchNotification(.init(actor: actor.did)))
    let page = GroupedNotificationPage(
      .init(
        groups: [follow, follow, contact],
        relatedViews: [
          .appBskyActorDefsProfileViewBasic(viewerProfile), .appBskyActorDefsProfileViewBasic(actor)
        ]), viewer: viewer)
    let rows = page.resolve(page: 0, labels: [:], seenAt: timestamp.date)
    #expect(rows.map(\.id) == ["grouped:event"])
    #expect(rows.first?.notifications.map(\.author.did) == [actor.did])
    #expect(rows.first?.hasUnreadNotifications == false)
  }

  @Test func multiplePostsKeepOrderWithoutMissingOrBlockedSubjects() throws {
    let actor = try RenderingFixtures.profile(did: "did:web:actor.test")
    let post = PublicPostTestFixtures.makePostView(
      uri: try ATProtocolURI(uriString: "at://did:web:viewer.test/app.bsky.feed.post/abc"),
      authorDID: try DID(didString: viewer))
    let deleted = try ATProtocolURI(uriString: "at://did:web:viewer.test/app.bsky.feed.post/def")
    let extra = try ATProtocolURI(uriString: "at://did:web:viewer.test/app.bsky.feed.post/ghi")
    let likes = group(
      "likes",
      .appBskyNotificationGetGroupedNotificationsMultiPostLikeGroup(
        .init(actor: actor.did, items: [.init(post: post.uri), .init(post: deleted), .init(post: extra)])), count: 3)
    let page = GroupedNotificationPage(
      .init(
        groups: [likes],
        relatedViews: [
          .appBskyActorDefsProfileViewBasic(actor), .appBskyFeedDefsPostView(post),
          .appBskyFeedDefsNotFoundPost(.init(uri: deleted, notFound: true))
        ]), viewer: viewer)
    let rows = page.resolve(page: 3, labels: [:])
    #expect(rows.first?.relatedPostURIs == [post.uri, extra])
    #expect(rows.first?.subjectPost?.uri == post.uri)
    #expect(rows.first?.notifications.count == 1)
    #expect(rows.first?.hasUnreadNotifications == true)
    #expect(GroupedNotificationPage(.init(groups: [likes]), viewer: viewer).resolve(page: 0, labels: [:]).isEmpty)
  }

  @Test func groupedFeedUsesAllFiveFiltersAndDeduplicatesPageOverlap() async throws {
    let first = try page(id: "first", cursor: "next")
    let last = try page(id: "second")
    let second = API.Output(groups: first.groups + last.groups, relatedViews: last.relatedViews)
    let calls = Requests()
    let model = NotificationsViewModel(
      client: nil, moderationPolicy: RenderingFixtures.policy(adult: false),
      useClassicNotifications: false, accountDID: viewer,
      groupedPageLoader: { feed, cursor in
        await calls.add(feed + "/" + (cursor ?? "-"))
        return (200, cursor == nil && feed == "all" ? first : second)
      })
    await model.loadNotifications()
    #expect(model.groupedNotifications.map(\.id) == ["grouped:first", "grouped:second"])
    #expect(!model.hasMoreNotifications)
    for tab in NotificationsViewModel.NotificationFilter.allCases.dropFirst() {
      await model.setFilter(tab)
    }
    #expect(
      await calls.paths == [
        "all/-", "all/next", "people-i-follow/-", "conversations/-", "followers/-", "activity/-"
      ])
  }

  @Test func classicNeverCallsGroupedAndUnsupportedFallsBackOnFirstPage() async {
    for classic in [true, false] {
      let calls = Requests()
      let model = NotificationsViewModel(
        client: nil,
        pageLoader: { reasons, cursor in
          await calls.add((reasons ?? ["all"]).joined(separator: "+") + "/" + (cursor ?? "-"))
          return (200, .init(notifications: []))
        },
        useClassicNotifications: classic, accountDID: viewer,
        groupedPageLoader: { _, _ in
          await calls.add("grouped")
          throw ATProtoXRPCError(error: "UnknownMethod", statusCode: 404)
        })
      await model.loadNotifications()
      await model.setFilter(.mentions)
      let expected = (classic ? [] : ["grouped"]) + ["all/-", "mention+reply+quote/-"]
      #expect(await calls.paths == expected)
      #expect(model.error == nil)
    }
  }

  @Test func doesNotHideAnAuthFailureOrReplayCursorAgainstLegacy() async throws {
    for status in [401, 404] {
      let first = try page(id: "first", cursor: "grouped-cursor")
      let model = NotificationsViewModel(
        client: nil, moderationPolicy: RenderingFixtures.policy(adult: false),
        pageLoader: { _, _ in
          Issue.record("Unexpected legacy request")
          return (200, .init(notifications: []))
        },
        useClassicNotifications: false, accountDID: viewer,
        groupedPageLoader: { _, cursor in
          if status == 404 && cursor == nil { return (200, first) }
          throw ATProtoXRPCError(error: "RequestFailed", statusCode: status)
        })
      await model.loadNotifications()
      if status == 401 {
        #expect(model.error != nil)
      } else {
        #expect(model.paginationError != nil)
        #expect(model.groupedNotifications.count == 1)
      }
    }
  }

  @Test func filteredPagesStopAfterFiveEmptyResponses() async {
    let calls = Requests()
    let model = NotificationsViewModel(
      client: nil, useClassicNotifications: false, accountDID: viewer,
      groupedPageLoader: { _, cursor in
        let next = (cursor ?? "") + "x"
        await calls.add(next)
        return (200, .init(cursor: next, groups: []))
      })
    await model.loadNotifications()
    #expect(await calls.paths.count == 5)
    #expect(!model.hasMoreNotifications)
  }

  @Test func serverGroupsStillFoldCatbirdSpam() async throws {
    let output = try page(id: "follow")
    let did = "did:web:actor.test"
    let label = try RenderingFixtures.accountLabel(
      "follow-spam", did: did, src: AutomatedFunnelTestFixtures.intelLabelerDID)
    let model = NotificationsViewModel(
      client: nil, moderationPolicy: AutomatedFunnelTestFixtures.policy(),
      spamLabelFetcher: { _ in [did: [label]] }, useClassicNotifications: false, accountDID: viewer,
      groupedPageLoader: { _, _ in (200, output) })
    await model.loadNotifications()
    #expect(model.groupedNotifications.isEmpty)
    #expect(model.foldedSpamCount == 1)
  }

}
