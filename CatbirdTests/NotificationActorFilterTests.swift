import Foundation
import Petrel
import Testing

@testable import Catbird

extension NotificationListVisibilityPolicyTests {
  @Test("Automated account modes respect follow, self, and non-social exemptions")
  func automatedAccountModesAndExemptions() throws {
    let bot = try actorLabel(value: "bot", source: "did:plc:author1")
    let following = try ATProtocolURI(uriString: "at://did:plc:viewer/app.bsky.graph.follow/author1")
    var preferences = NotificationPreferences()

    preferences.filterAutomatedAccounts = .notFollowing
    #expect(
      !NotificationListVisibilityPolicy.allows(
        try makeNotification(reason: "mention", labels: [bot]), preferences: preferences
      ))
    #expect(
      NotificationListVisibilityPolicy.allows(
        try makeNotification(reason: "mention", viewer: .init(following: following), labels: [bot]),
        preferences: preferences
      ))

    preferences.filterAutomatedAccounts = .all
    #expect(
      !NotificationListVisibilityPolicy.allows(
        try makeNotification(reason: "mention", viewer: .init(following: following), labels: [bot]),
        preferences: preferences
      ))
    #expect(
      NotificationListVisibilityPolicy.allows(
        try makeNotification(reason: "verified", labels: [bot]), preferences: preferences
      ))
    #expect(
      NotificationListVisibilityPolicy.allows(
        try makeNotification(reason: "mention", labels: [bot]),
        preferences: preferences,
        accountDID: "did:plc:author1"
      ))

    preferences.filterAutomatedAccounts = .off
    #expect(
      NotificationListVisibilityPolicy.allows(
        try makeNotification(reason: "mention", labels: [bot]), preferences: preferences
      ))
  }

  @Test("Declared bot labels require exact self-label trust, target, activity, and matching negation")
  func declaredBotLabelValidation() throws {
    var preferences = NotificationPreferences()
    preferences.filterAutomatedAccounts = .all
    let future = Date(timeIntervalSinceNow: 3_600)
    let past = Date(timeIntervalSinceNow: -3_600)

    let fixtures: [([ComAtprotoLabelDefs.Label], Bool)] = [
      ([try actorLabel(value: "Bot", source: "did:plc:author1")], true),
      ([try actorLabel(value: "bot", source: "did:plc:other1")], true),
      ([try actorLabel(value: "bot", source: "did:plc:author1", target: "did:plc:other1")], true),
      ([try actorLabel(value: "bot", source: "did:plc:author1", expiresAt: past)], true),
      ([try actorLabel(value: "bot", source: "did:plc:author1", expiresAt: future)], false),
      (
        [
          try actorLabel(value: "bot", source: "did:plc:author1"),
          try actorLabel(value: "bot", source: "did:plc:author1", negated: true)
        ], true
      ),
      (
        [
          try actorLabel(
            value: "bot",
            source: "did:plc:author1",
            target: "at://did:plc:author1/app.bsky.actor.profile/self"
          )
        ], false
      )
    ]

    for (labels, visible) in fixtures {
      #expect(
        NotificationListVisibilityPolicy.allows(
          try makeNotification(reason: "reply", labels: labels),
          preferences: preferences
        ) == visible)
    }
  }

  @Test("Suspected spam is independent, trusted, unfollowed-only, and never inferred from bot")
  func suspectedSpamIndependenceAndTrust() throws {
    let following = try ATProtocolURI(uriString: "at://did:plc:viewer/app.bsky.graph.follow/author1")
    let funnel = try actorLabel(
      value: "automated-funnel",
      source: "did:web:intel.catbird.blue"
    )
    let spam = try actorLabel(
      value: "mention-spam",
      source: "did:web:labeler.catbird.blue"
    )
    let untrusted = try actorLabel(
      value: "mention-spam",
      source: "did:web:untrusted.test"
    )
    let bot = try actorLabel(value: "bot", source: "did:plc:author1")
    let expiredSpam = try actorLabel(
      value: "mention-spam",
      source: "did:web:labeler.catbird.blue",
      expiresAt: Date(timeIntervalSinceNow: -60)
    )
    let negatedSpam = try actorLabel(
      value: "mention-spam",
      source: "did:web:labeler.catbird.blue",
      negated: true
    )
    var preferences = NotificationPreferences()
    preferences.filterSuspectedSpam = true

    for label in [funnel, spam] {
      #expect(
        !NotificationListVisibilityPolicy.allows(
          try makeNotification(reason: "mention", labels: [label]), preferences: preferences
        ))
      #expect(
        NotificationListVisibilityPolicy.allows(
          try makeNotification(reason: "mention", viewer: .init(following: following), labels: [label]),
          preferences: preferences
        ))
    }
    for labels in [[untrusted], [bot], [expiredSpam], [spam, negatedSpam]] {
      #expect(
        NotificationListVisibilityPolicy.allows(
          try makeNotification(reason: "mention", labels: labels), preferences: preferences))
    }

    preferences.filterSuspectedSpam = false
    preferences.filterAutomatedAccounts = .off
    #expect(
      NotificationListVisibilityPolicy.allows(
        try makeNotification(reason: "mention", labels: [funnel]), preferences: preferences
      ))
  }

  @Test("Mixed automated groups project reversibly without changing source members")
  func mixedAutomatedGroupProjectionIsReversible() throws {
    let bot = try makeNotification(
      reason: "like",
      token: "bot",
      timestamp: 200,
      labels: [try actorLabel(value: "bot", source: "did:plc:author1")]
    )
    let human = try makeNotification(
      reason: "like",
      token: "human",
      authorDID: "did:plc:human1",
      timestamp: 100
    )
    let source = [makeGroup(id: "mixed-actors", notifications: [bot, human])]
    var preferences = NotificationPreferences()
    preferences.filterAutomatedAccounts = .all

    let projected = try #require(
      NotificationListVisibilityPolicy.visibleGroups(source, preferences: preferences).first
    )
    #expect(projected.notifications.map(\.uri) == [human.uri])
    #expect(source[0].notifications.map(\.uri) == [bot.uri, human.uri])

    preferences.filterAutomatedAccounts = .off
    let restored = try #require(
      NotificationListVisibilityPolicy.visibleGroups(source, preferences: preferences).first
    )
    #expect(restored.notifications.map(\.uri) == [bot.uri, human.uri])
  }

  private func actorLabel(
    value: String,
    source: String,
    target: String = "did:plc:author1",
    negated: Bool? = nil,
    expiresAt: Date? = nil
  ) throws -> ComAtprotoLabelDefs.Label {
    ComAtprotoLabelDefs.Label(
      src: try DID(didString: source),
      uri: URI(uriString: target),
      val: value,
      neg: negated,
      cts: ATProtocolDate(date: Date(timeIntervalSinceNow: -60)),
      exp: expiresAt.map(ATProtocolDate.init(date:))
    )
  }
}

extension NotificationUnreadReconciliationTests {
  @Test("Notification label hydration preserves moderation, redaction and the AppView limit")
  func notificationLabelers() throws {
    let intel = AutomatedFunnelTestFixtures.intelLabelerDID
    let base = NotificationPreferencesService.notificationLabelers(nil)
    #expect(base.contains(.init(did: ModerationPrefs.blueskyModerationDID, redact: true)))
    #expect(base.contains(.init(did: intel)))
    let subscribed = [AcceptedLabeler(did: try DID(didString: intel), redact: true)]
    #expect(NotificationPreferencesService.notificationLabelers(subscribed) == [.init(did: intel, redact: true)])
    let full = try (0..<20).map { AcceptedLabeler(did: try DID(didString: "did:web:trusted\($0).example")) }
    #expect(NotificationPreferencesService.notificationLabelers(full).map(\.did) == full.map { $0.did.didString() })
  }
}
