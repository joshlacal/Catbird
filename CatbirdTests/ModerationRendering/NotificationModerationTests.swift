import Foundation
import Petrel
import Testing

@testable import Catbird

// What the notifications list derives from the engine, mirroring
// `shouldFilterNotif` upstream: authors the policy filters are dropped (unless
// followed, except for `!hide`), subject posts the policy filters drop their
// reply, mention and quote groups, and author avatars follow `ui(.avatar)`.

@Suite("Moderation rendering: notifications")
struct NotificationModerationTests {
  private typealias F = RenderingFixtures
  private typealias Notification = AppBskyNotificationListNotifications.Notification

  private static let viewer = "did:web:self.test"

  private func author(
    _ did: String = "did:web:liker.test", labels: [ComAtprotoLabelDefs.Label]? = nil, following: Bool = false
  ) throws -> AppBskyActorDefs.ProfileView {
    let name = String(did.split(separator: ":").last ?? "author").replacingOccurrences(of: ".test", with: "")
    let follow = try ATProtocolURI(uriString: "at://\(Self.viewer)/app.bsky.graph.follow/1")
    return AppBskyActorDefs.ProfileView(
      did: try DID(didString: did), handle: try Handle(handleString: "\(name).test"), displayName: name.capitalized,
      viewer: following ? AppBskyActorDefs.ViewerState(following: follow) : nil,
      labels: labels)
  }

  private func notification(
    from author: AppBskyActorDefs.ProfileView,
    reason: String = "like",
    slug: String = "one",
    record: ATProtocolUnknown = .data(.object([:])),
    labels: [ComAtprotoLabelDefs.Label]? = nil
  ) throws -> Notification {
    let collection = (reason == "mention" || reason == "reply" || reason == "quote" || reason == "subscribed-post")
      ? "app.bsky.feed.post"
      : "app.bsky.feed.like"
    let uri = "at://\(author.did.didString())/\(collection)/\(slug)"
    return Notification(
      uri: try ATProtocolURI(uriString: uri), cid: CIDString(CID.fromDAGCBOR(Data(uri.utf8))), author: author, reason: reason,
      record: record, isRead: false, indexedAt: ATProtocolDate(date: Date(timeIntervalSince1970: 1_700_000_000)),
      labels: labels)
  }

  private func postRecord(text: String = "hello", parentURI: String?, rootURI: String? = nil) throws -> ATProtocolUnknown {
    let reply: AppBskyFeedPost.ReplyRef? = try parentURI.map { parent in
      let parentRef = ComAtprotoRepoStrongRef(
        uri: try ATProtocolURI(uriString: parent),
        cid: CIDString(CID.fromDAGCBOR(Data("\(parent)-cid".utf8)))
      )
      let root = rootURI ?? parent
      let rootRef = ComAtprotoRepoStrongRef(
        uri: try ATProtocolURI(uriString: root),
        cid: CIDString(CID.fromDAGCBOR(Data("\(root)-cid".utf8)))
      )
      return AppBskyFeedPost.ReplyRef(root: rootRef, parent: parentRef)
    }
    return .record(
      AppBskyFeedPost(
        text: text,
        entities: nil,
        facets: nil,
        reply: reply,
        embed: nil,
        langs: nil,
        labels: nil,
        tags: nil,
        createdAt: ATProtocolDate(date: Date(timeIntervalSince1970: 1_700_000_000))
      )
    )
  }

  private func group(
    _ notifications: [Notification], type: NotificationType = .like, subjectPost: AppBskyFeedDefs.PostView? = nil
  ) -> GroupedNotification {
    GroupedNotification(id: "group", type: type, notifications: notifications, subjectPost: subjectPost, parentPost: nil, pageNumber: 0)
  }

  // MARK: - Author labels

  @Test("An author labelled !hide is dropped, even when the viewer follows them")
  func hiddenAuthorIsDropped() throws {
    let labels = [try F.accountLabel("!hide", did: "did:web:liker.test")]
    #expect(NotificationModeration.isListFiltered(try notification(from: try author(labels: labels)), policy: F.policy()))
    #expect(NotificationModeration.isListFiltered(try notification(from: try author(labels: labels, following: true)), policy: F.policy()))
  }

  @Test("An author with an adult account label is dropped under adult-off or a hide setting, unless followed")
  func adultAuthorFollowsSettingAndFollowing() throws {
    let labels = [try F.accountLabel("porn", did: "did:web:liker.test")]
    let stranger = try notification(from: try author(labels: labels))
    #expect(NotificationModeration.isListFiltered(stranger, policy: F.policy(adult: false)))
    #expect(NotificationModeration.isListFiltered(stranger, policy: F.policy(labels: ["porn": "hide"])))
    #expect(!NotificationModeration.isListFiltered(stranger, policy: F.policy(labels: ["porn": "warn"])))
    let followed = try notification(from: try author(labels: labels, following: true))
    #expect(!NotificationModeration.isListFiltered(followed, policy: F.policy(adult: false)))
  }

  @Test("Labels on the notification record itself count as content labels")
  func notificationLabelsCount() throws {
    let liker = try author()
    let labels = [try F.label("!hide", uri: "at://did:web:liker.test/app.bsky.feed.like/one")]
    #expect(NotificationModeration.isListFiltered(try notification(from: liker, labels: labels), policy: F.policy()))
    #expect(!NotificationModeration.isListFiltered(try notification(from: liker), policy: F.policy()))
  }

  @Test("A label from an unsubscribed labeler does not drop a notification")
  func untrustedLabelIgnored() throws {
    let labels = [try F.accountLabel("!hide", did: "did:web:liker.test", src: "did:web:stranger.test")]
    #expect(!NotificationModeration.isListFiltered(try notification(from: try author(labels: labels)), policy: F.policy()))
  }

  // MARK: - Groups

  @Test("A group keeps only the notifications whose authors pass, and is dropped when none do")
  func groupIsPruned() throws {
    let hidden = try author("did:web:hidden.test", labels: [try F.accountLabel("!hide", did: "did:web:hidden.test")])
    let plain = try author()
    let mixed = group([try notification(from: hidden, slug: "a"), try notification(from: plain, slug: "b")])
    let visible = try #require(NotificationModeration.visibleGroup(mixed, policy: F.policy()))
    #expect(visible.id == mixed.id)
    #expect(visible.notifications.map { $0.author.did.didString() } == ["did:web:liker.test"])
    #expect(NotificationModeration.visibleGroup(group([try notification(from: hidden)]), policy: F.policy()) == nil)
    let untouched = group([try notification(from: plain)])
    #expect(NotificationModeration.visibleGroup(untouched, policy: F.policy())?.notifications.count == 1)
  }

  @Test("A reply, mention or quote whose subject post is list-filtered is dropped; a like of it is not")
  func filteredSubjectDropsReplyGroups() throws {
    let adultPost = try F.post(labels: [try F.label("porn")], embed: F.imageEmbed)
    let adultOff = F.policy(adult: false)
    let replier = try author()
    for type in [NotificationType.reply, .mention, .quote] {
      let replies = group([try notification(from: replier, reason: type.rawValue)], type: type, subjectPost: adultPost)
      #expect(NotificationModeration.visibleGroup(replies, policy: adultOff) == nil, "\(type) is dropped")
      #expect(NotificationModeration.visibleGroup(replies, policy: F.policy(labels: ["porn": "warn"])) != nil)
    }
    let likes = group([try notification(from: replier)], type: .like, subjectPost: adultPost)
    #expect(NotificationModeration.visibleGroup(likes, policy: adultOff) != nil, "the card renders the subject under the row rules")
  }

  // MARK: - Avatars and quotes

  @Test("An author's avatar is concealed by a !warn or warned adult account label and not otherwise")
  func avatarFollowsAccountLabels() throws {
    let warned = try author(labels: [try F.accountLabel("!warn", did: "did:web:liker.test")])
    #expect(NotificationModeration.concealsAvatar(of: warned, policy: F.policy()))
    let adult = try author(labels: [try F.accountLabel("porn", did: "did:web:liker.test")])
    #expect(NotificationModeration.concealsAvatar(of: adult, policy: F.policy(labels: ["porn": "warn"])))
    #expect(!NotificationModeration.concealsAvatar(of: adult, policy: F.policy(labels: ["porn": "ignore"])))
    #expect(!NotificationModeration.concealsAvatar(of: try author(), policy: F.policy()))
  }

  @Test("The viewer's own post quoting a !hide-labelled record keeps its preview; the quote is gated with no Show")
  func ownPostQuotingHiddenRecord() throws {
    let quoted = try F.quoted(labels: [try F.label("!hide", uri: F.quotedURI)])
    let own = try F.post(
      uri: "at://\(Self.viewer)/app.bsky.feed.post/mine", author: try F.profile(did: Self.viewer), quote: quoted)
    let parent = PostModerationPresentation.make(post: own, policy: F.policy())
    #expect(!parent.hidesRow)
    #expect(!parent.concealsBody)
    let record = try #require(PostModerationPresentation.quotedRecord(in: own))
    let quote = PostModerationPresentation.make(quoted: record, policy: F.policy())
    #expect(quote.concealsBody)
    #expect(quote.body.noOverride)
  }

  // MARK: - Zero-latency spam label & structural cloak shield

  @Test(
    "Catbird and Bluesky spam labels fold notifications out of the main inbox into foldedSpam",
    arguments: ["cloaked-reply", "mention-spam", "solicitation-funnel", "compromised-account", "spam"]
  )
  func catbirdSpamLabelsFoldNotifications(labelVal: String) throws {
    let spammer = try author("did:web:spammer.test")
    let postURI = "at://did:web:spammer.test/app.bsky.feed.post/burst1"
    let label = try F.label(labelVal, uri: postURI, src: "did:web:labeler.catbird.blue")
    let notif = try notification(from: spammer, reason: "mention", slug: "burst1", labels: [label])

    #expect(NotificationModeration.isListFiltered(notif, policy: F.policy()))
    let partitioned = NotificationModeration.partitionGroups([group([notif], type: .mention)], policy: F.policy())
    #expect(partitioned.visible.isEmpty)
    #expect(partitioned.foldedSpam.count == 1)
  }

  @Test("Untrusted labelers, negated spam labels, and expired spam labels do not fold notifications")
  func spamLabelTrustNegationAndExpiry() throws {
    let user = try author("did:web:regular.test")
    let postURI = "at://did:web:regular.test/app.bsky.feed.post/p1"

    let untrusted = try F.label("mention-spam", uri: postURI, src: "did:web:untrusted.test")
    #expect(!NotificationModeration.isListFiltered(try notification(from: user, reason: "mention", slug: "p1", labels: [untrusted]), policy: F.policy()))

    let positive = try F.label("compromised-account", uri: postURI, src: "did:web:labeler.catbird.blue")
    let negation = ComAtprotoLabelDefs.Label(
      src: try DID(didString: "did:web:labeler.catbird.blue"),
      uri: URI(uriString: postURI),
      val: "compromised-account",
      neg: true,
      cts: ATProtocolDate(date: Date())
    )
    #expect(!NotificationModeration.isListFiltered(
      try notification(from: user, reason: "mention", slug: "p1", labels: [positive, negation]),
      policy: F.policy()
    ))

    let expired = ComAtprotoLabelDefs.Label(
      src: try DID(didString: "did:web:labeler.catbird.blue"),
      uri: URI(uriString: postURI),
      val: "compromised-account",
      cts: ATProtocolDate(date: Date(timeIntervalSinceNow: -7200)),
      exp: ATProtocolDate(date: Date(timeIntervalSinceNow: -60))
    )
    #expect(!NotificationModeration.isListFiltered(
      try notification(from: user, reason: "mention", slug: "p1", labels: [expired]),
      policy: F.policy()
    ))
  }

  @Test("V1 self-URI reply cloak folds immediately before label propagation, even if followed")
  func selfURIReplyCloakFolds() throws {
    let compromisedFriend = try author("did:web:ato.test", following: true)
    let selfURI = "at://did:web:ato.test/app.bsky.feed.post/cloak1"
    let notif = try notification(
      from: compromisedFriend,
      reason: "mention",
      slug: "cloak1",
      record: try postRecord(text: "Help GA|ZA", parentURI: selfURI, rootURI: selfURI)
    )

    #expect(NotificationModeration.spamSignal(for: notif, policy: F.policy()) == .selfURIReplyCloak)
    let partitioned = NotificationModeration.partitionGroups([group([notif], type: .mention)], policy: F.policy())
    #expect(partitioned.visible.isEmpty)
    #expect(partitioned.foldedSpam.count == 1)
  }

  @Test("V2 own-repo reply cold-mention cloak folds unfollowed stranger bursts")
  func ownRepoColdMentionCloakFolds() throws {
    let spammer = try author("did:web:chainbot.test", following: false)
    let notif = try notification(
      from: spammer,
      reason: "mention",
      slug: "step2",
      record: try postRecord(
        text: "Hello victim @self.test",
        parentURI: "at://did:web:chainbot.test/app.bsky.feed.post/step1",
        rootURI: "at://did:web:chainbot.test/app.bsky.feed.post/step0"
      )
    )

    #expect(NotificationModeration.spamSignal(for: notif, policy: F.policy()) == .ownRepoColdMentionCloak)
    #expect(NotificationModeration.isListFiltered(notif, policy: F.policy()))
  }

  @Test("Legitimate OP self-threads, direct replies, and viewer-rooted thread mentions are preserved")
  func legitimateThreadsAndRepliesPreserved() throws {
    let journalist = try author("did:web:journalist.test", following: true)
    let stranger = try author("did:web:stranger.test", following: false)

    // 1. Followed author mentioning viewer inside their own OP self-thread
    let followedSelfThreadMention = try notification(
      from: journalist,
      reason: "mention",
      slug: "part2",
      record: try postRecord(
        text: "Credit to @self.test",
        parentURI: "at://did:web:journalist.test/app.bsky.feed.post/part1",
        rootURI: "at://did:web:journalist.test/app.bsky.feed.post/part1"
      )
    )
    #expect(!NotificationModeration.isListFiltered(followedSelfThreadMention, policy: F.policy()))

    // 2. Subscribed-post OP self-thread continuation (even if following state absent)
    let subscribedOPThread = try notification(
      from: stranger,
      reason: "subscribed-post",
      slug: "part2",
      record: try postRecord(
        text: "Thread 2/5",
        parentURI: "at://did:web:stranger.test/app.bsky.feed.post/part1",
        rootURI: "at://did:web:stranger.test/app.bsky.feed.post/part1"
      )
    )
    #expect(!NotificationModeration.isListFiltered(subscribedOPThread, policy: F.policy()))

    // 3. Direct reply from an unfollowed user (e.g. opt-in bot or normal reply)
    let directReply = try notification(
      from: stranger,
      reason: "reply",
      slug: "reply1",
      record: try postRecord(
        text: "Good kitty!",
        parentURI: "at://\(Self.viewer)/app.bsky.feed.post/mypost",
        rootURI: "at://\(Self.viewer)/app.bsky.feed.post/mypost"
      )
    )
    #expect(!NotificationModeration.isListFiltered(directReply, policy: F.policy()))

    // 4. Unfollowed user replying to their own reply inside a thread rooted by the viewer
    let viewerRootedContinuation = try notification(
      from: stranger,
      reason: "mention",
      slug: "followup",
      record: try postRecord(
        text: "Also @self.test one more note",
        parentURI: "at://did:web:stranger.test/app.bsky.feed.post/reply1",
        rootURI: "at://\(Self.viewer)/app.bsky.feed.post/mypost"
      )
    )
    #expect(!NotificationModeration.isListFiltered(viewerRootedContinuation, policy: F.policy()))

    // 5. Ordinary top-level cold mention (no reply cloaking)
    let topLevelMention = try notification(
      from: stranger,
      reason: "mention",
      slug: "hello",
      record: try postRecord(text: "Hey @self.test check this out", parentURI: nil)
    )
    #expect(!NotificationModeration.isListFiltered(topLevelMention, policy: F.policy()))
  }
}
