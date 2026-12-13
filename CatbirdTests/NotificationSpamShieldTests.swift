import CatbirdShared
import Foundation
import Testing
import UserNotifications
@testable import Catbird

@Suite("Zero-latency push cloak & label shield (NSE + foreground)")
struct NotificationSpamShieldTests {
  private static let viewerDID = "did:plc:viewer123"
  private static let spammerDID = "did:plc:carlos128p"
  private static let friendDID = "did:plc:friend456"

  private func deliverThroughNSE(_ userInfo: [AnyHashable: Any]) async -> UNNotificationContent {
    let suite = "NotificationSpamShieldTests-\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    defaults.set(Self.viewerDID, forKey: "pushActiveAccountDID")
    defaults.set([Self.viewerDID], forKey: "knownAccountDIDs")

    let content = UNMutableNotificationContent()
    content.title = "carlos128p mentioned you"
    content.body = "URGENT GA|ZA please donate"
    content.sound = .default
    content.badge = 3
    content.interruptionLevel = .active
    content.userInfo = userInfo

    let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
    let service = NotificationService(appGroupDefaults: defaults)
    let output: UNNotificationContent = await withCheckedContinuation { continuation in
      service.didReceive(request) { continuation.resume(returning: $0) }
    }
    withExtendedLifetime(service) {}
    return output
  }

  @Test("NSE folds V1 self-URI reply cloak social push into passive silent stack")
  func nseFoldsSelfURIReplyCloak() async {
    let selfURI = "at://\(Self.spammerDID)/app.bsky.feed.post/3self"
    let userInfo: [AnyHashable: Any] = [
      "reason": "mention",
      "actorDid": Self.spammerDID,
      "eventPath": "app.bsky.feed.post/3self",
      "subjectUri": selfURI,
      "threadRootUri": selfURI,
      "recipientDid": Self.viewerDID
    ]

    let output = await deliverThroughNSE(userInfo)
    #expect(output.title == "Catbird")
    #expect(output.body == "Filtered activity")
    #expect(output.sound == nil)
    #expect(output.badge == nil)
    #expect(output.interruptionLevel == .passive)
    #expect(output.relevanceScore == 0)
    #expect(output.attachments.isEmpty)
    #expect(output.threadIdentifier == NotificationSpamShield.foldedThreadIdentifier)
    #expect(output.userInfo[NotificationSpamShield.suppressedForSpamCloakKey] as? Bool == true)
    #expect(output.userInfo[NotificationSpamShield.spamCloakReasonKey] as? String == "self_uri_reply_cloak")
  }

  @Test("NSE folds V2 own-repo cold-mention cloak social push")
  func nseFoldsOwnRepoColdMentionCloak() async {
    let userInfo: [AnyHashable: Any] = [
      "reason": "mention",
      "actorDid": Self.spammerDID,
      "eventPath": "app.bsky.feed.post/3step2",
      "subjectUri": "at://\(Self.spammerDID)/app.bsky.feed.post/3step2",
      "replyParentUri": "at://\(Self.spammerDID)/app.bsky.feed.post/3step1",
      "threadRootUri": "at://\(Self.spammerDID)/app.bsky.feed.post/3step0",
      "recipientDid": Self.viewerDID
    ]

    let output = await deliverThroughNSE(userInfo)
    #expect(output.interruptionLevel == .passive)
    #expect(output.sound == nil)
    #expect(output.userInfo[NotificationSpamShield.suppressedForSpamCloakKey] as? Bool == true)
    #expect(output.userInfo[NotificationSpamShield.spamCloakReasonKey] as? String == "own_repo_cold_mention_cloak")
  }

  @Test("NSE folds social push carrying Catbird spam labels", arguments: ["cloaked-reply", "mention-spam", "solicitation-funnel", "compromised-account", "spam"])
  func nseFoldsSpamLabeledPush(label: String) async {
    let userInfo: [AnyHashable: Any] = [
      "reason": "mention",
      "actorDid": Self.spammerDID,
      "eventPath": "app.bsky.feed.post/3lbl",
      "labels": [label],
      "recipientDid": Self.viewerDID
    ]

    let output = await deliverThroughNSE(userInfo)
    #expect(output.interruptionLevel == .passive)
    #expect(output.sound == nil)
    #expect(output.userInfo[NotificationSpamShield.suppressedForSpamCloakKey] as? Bool == true)
    #expect(output.userInfo[NotificationSpamShield.spamCloakReasonKey] as? String == "spam_label")
  }

  @Test("ATProto label negation matches (src, uri, val) so another issuer cannot cancel an active spam label")
  func labelNegationScopedByIssuerAndURI() async {
    let postURI = "at://\(Self.spammerDID)/app.bsky.feed.post/3lbl"
    let crossIssuerNegated: [AnyHashable: Any] = [
      "reason": "mention",
      "actorDid": Self.spammerDID,
      "eventPath": "app.bsky.feed.post/3lbl",
      "labels": [
        ["src": "did:plc:catbirdlabeler", "uri": postURI, "val": "spam"],
        ["src": "did:plc:otherlabeler", "uri": postURI, "val": "spam", "neg": true]
      ],
      "recipientDid": Self.viewerDID
    ]
    let crossOutput = await deliverThroughNSE(crossIssuerNegated)
    #expect(crossOutput.userInfo[NotificationSpamShield.suppressedForSpamCloakKey] as? Bool == true)
    #expect(crossOutput.userInfo[NotificationSpamShield.spamCloakReasonKey] as? String == "spam_label")

    let sameIssuerNegated: [AnyHashable: Any] = [
      "reason": "mention",
      "actorDid": Self.friendDID,
      "eventPath": "app.bsky.feed.post/3oklbl",
      "labels": [
        ["src": "did:plc:catbirdlabeler", "uri": postURI, "val": "spam"],
        ["src": "did:plc:catbirdlabeler", "uri": postURI, "val": "spam", "neg": true]
      ],
      "recipientDid": Self.viewerDID
    ]
    let sameOutput = await deliverThroughNSE(sameIssuerNegated)
    #expect(sameOutput.userInfo[NotificationSpamShield.suppressedForSpamCloakKey] == nil)
  }

  @Test("NSE preserves legitimate direct reply, followed OP self-thread mention, and subscribed activity")
  func nsePreservesLegitimatePushes() async {
    let directReply: [AnyHashable: Any] = [
      "reason": "reply",
      "actorDid": Self.friendDID,
      "eventPath": "app.bsky.feed.post/3reply",
      "subjectUri": "at://\(Self.friendDID)/app.bsky.feed.post/3reply",
      "replyParentUri": "at://\(Self.viewerDID)/app.bsky.feed.post/3mine",
      "threadRootUri": "at://\(Self.viewerDID)/app.bsky.feed.post/3mine",
      "recipientDid": Self.viewerDID
    ]
    let replyOutput = await deliverThroughNSE(directReply)
    #expect(replyOutput.userInfo[NotificationSpamShield.suppressedForSpamCloakKey] == nil)
    #expect(replyOutput.sound != nil)

    let followedOPThread: [AnyHashable: Any] = [
      "reason": "mention",
      "actorDid": Self.friendDID,
      "eventPath": "app.bsky.feed.post/3part2",
      "replyParentUri": "at://\(Self.friendDID)/app.bsky.feed.post/3part1",
      "threadRootUri": "at://\(Self.friendDID)/app.bsky.feed.post/3part1",
      "actorFollowed": true,
      "recipientDid": Self.viewerDID
    ]
    let opOutput = await deliverThroughNSE(followedOPThread)
    #expect(opOutput.userInfo[NotificationSpamShield.suppressedForSpamCloakKey] == nil)
    #expect(opOutput.sound != nil)

    let subscribedOP: [AnyHashable: Any] = [
      "reason": "activity_reply",
      "actorDid": Self.friendDID,
      "eventPath": "app.bsky.feed.post/3sub2",
      "threadRootUri": "at://\(Self.friendDID)/app.bsky.feed.post/3sub1",
      "recipientDid": Self.viewerDID
    ]
    let subOutput = await deliverThroughNSE(subscribedOP)
    #expect(subOutput.userInfo[NotificationSpamShield.suppressedForSpamCloakKey] == nil)
  }

  @Test("Foreground presentation suppresses cloaked and spam-labeled social pushes but shows legitimate replies")
  func foregroundPresentationSuppression() {
    let presence = SignedOutPushSuppression.Presence.signedIn(accountDID: Self.viewerDID)

    let selfCloakOptions = NotificationManager.foregroundPresentationOptions(
      userInfo: [
        "reason": "mention",
        "actorDid": Self.spammerDID,
        "eventPath": "app.bsky.feed.post/3self",
        "threadRootUri": "at://\(Self.spammerDID)/app.bsky.feed.post/3self",
        "recipientDid": Self.viewerDID
      ],
      recipientDID: Self.viewerDID,
      presence: presence,
      sessionEndedAccountDIDs: [],
      openConversationID: nil
    )
    #expect(selfCloakOptions.isEmpty)

    let nseFoldedOptions = NotificationManager.foregroundPresentationOptions(
      userInfo: [
        NotificationSpamShield.suppressedForSpamCloakKey: true,
        NotificationSpamShield.spamCloakReasonKey: "own_repo_cold_mention_cloak"
      ],
      recipientDID: Self.viewerDID,
      presence: presence,
      sessionEndedAccountDIDs: [],
      openConversationID: nil
    )
    #expect(nseFoldedOptions.isEmpty)

    let legitReplyOptions = NotificationManager.foregroundPresentationOptions(
      userInfo: [
        "reason": "reply",
        "actorDid": Self.friendDID,
        "eventPath": "app.bsky.feed.post/3ok",
        "replyParentUri": "at://\(Self.viewerDID)/app.bsky.feed.post/3mine",
        "threadRootUri": "at://\(Self.viewerDID)/app.bsky.feed.post/3mine",
        "recipientDid": Self.viewerDID
      ],
      recipientDID: Self.viewerDID,
      presence: presence,
      sessionEndedAccountDIDs: [],
      openConversationID: nil
    )
    #expect(legitReplyOptions == UNNotificationPresentationOptions([.banner, .sound]))
  }
}
