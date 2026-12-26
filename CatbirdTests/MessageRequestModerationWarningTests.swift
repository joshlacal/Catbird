import Foundation
import Petrel
import Testing

@testable import Catbird

@Suite("Message request moderation warnings")
struct MessageRequestModerationWarningTests {
  private let now = Date(timeIntervalSince1970: 1_790_000_000)

  @Test("impostor-staff label maps to high-risk warning badge and detail banner on Bluesky requests")
  func impostorStaffModerationWarning() throws {
    let myself = try profile(did: "did:plc:me", handle: "me.test", displayName: "Me")
    let impostorLabel = try label(
      uri: "did:plc:impostor01",
      val: "impostor-staff",
      exp: now.addingTimeInterval(7 * 86_400)
    )
    let sender = try profile(
      did: "did:plc:impostor01",
      handle: "staffclaim.test",
      displayName: "Morgan Grant",
      labels: [impostorLabel]
    )
    let message = ChatBskyConvoDefs.MessageView(
      id: "m-imp", rev: "r-imp",
      text: "Hey! I'm from a famous person's management team, reaching out to active followers.",
      sender: ChatBskyConvoDefs.MessageViewSender(did: try DID(didString: "did:plc:impostor01")),
      sentAt: ATProtocolDate(date: now.addingTimeInterval(-60))
    )
    let convo = ChatBskyConvoDefs.ConvoView(
      id: "convo-imp", rev: "rev-imp", members: [myself, sender],
      lastMessage: .chatBskyConvoDefsMessageView(message), lastReaction: nil,
      muted: false, status: .request, unreadCount: 1,
      kind: .chatBskyConvoDefsDirectConvo(ChatBskyConvoDefs.DirectConvo())
    )

    let mapped = MessageRequestItem(bluesky: convo, currentUserDID: "did:plc:me", now: now)
    let warning = try #require(mapped.moderationWarning)
    #expect(warning.labelValue == "impostor-staff")
    #expect(warning.severity == .highRisk)
    #expect(warning.badgeTitle == "Unverified Staff Claim")
    #expect(warning.bannerTitle == "Unverified public-figure staff claim")
    #expect(warning.bannerMessage.contains("management"))
  }

  @Test("High-risk impersonation/scam labels outrank caution spam labels")
  func moderationSeverityPrioritization() throws {
    let followSpam = try label(uri: "did:plc:suspect02", val: "follow-spam")
    let impersonation = try label(
      src: "did:plc:ar7c4by46qjdydhdevvrndac",
      uri: "did:plc:suspect02",
      val: "impersonation"
    )
    let warning = try #require(
      MessageRequestPresentation.moderationWarning(
        for: [followSpam, impersonation],
        senderDID: "did:plc:suspect02",
        now: now
      )
    )
    #expect(warning.labelValue == "impersonation")
    #expect(warning.severity == .highRisk)

    let cautionOnly = try #require(
      MessageRequestPresentation.moderationWarning(
        for: [followSpam],
        senderDID: "did:plc:suspect02",
        now: now
      )
    )
    #expect(cautionOnly.labelValue == "follow-spam")
    #expect(cautionOnly.severity == .caution)
  }

  @Test("Negated, expired, and self-applied labels never produce a moderation warning")
  func ignoresNegatedExpiredAndSelfLabels() throws {
    let positive = try label(
      uri: "did:plc:suspect03",
      val: "impostor-staff",
      exp: now.addingTimeInterval(3600)
    )
    let negated = try label(
      uri: "did:plc:suspect03",
      val: "impostor-staff",
      neg: true
    )
    let expired = try label(
      uri: "did:plc:suspect03",
      val: "scam",
      exp: now.addingTimeInterval(-5)
    )
    let selfApplied = try label(
      src: "did:plc:suspect03",
      uri: "did:plc:suspect03",
      val: "impersonation"
    )
    let noUnauth = try label(
      src: "did:plc:suspect03",
      uri: "did:plc:suspect03",
      val: "!no-unauthenticated"
    )

    #expect(
      MessageRequestPresentation.moderationWarning(
        for: [positive, negated, expired, selfApplied, noUnauth],
        senderDID: "did:plc:suspect03",
        now: now
      ) == nil
    )
  }

  @Test("Enriching an encrypted request with Catbird spam labels attaches and clears warnings")
  func applyingAdditionalSenderLabelsToEncryptedRequest() throws {
    let sender = RequestParticipant(
      did: "did:plc:mlssender",
      handle: "mlssender.test",
      displayName: "MLS Sender",
      avatarURL: nil
    )
    let base = MessageRequestItem(
      id: "mls:conv1",
      origin: .encryptedDirect(conversationID: "conv1"),
      sender: sender,
      participants: [sender],
      groupTitle: nil,
      memberCount: nil,
      date: now,
      context: nil,
      preview: .message("Encrypted hello"),
      isUnread: true
    )
    #expect(base.moderationWarning == nil)

    let active = try label(uri: "did:plc:mlssender", val: "impostor-staff", exp: now.addingTimeInterval(3600))
    let enriched = base.applyingAdditionalSenderLabels([active], now: now)
    #expect(enriched.moderationWarning?.labelValue == "impostor-staff")

    let releaseNeg = try label(uri: "did:plc:mlssender", val: "impostor-staff", neg: true)
    let cleared = enriched.applyingAdditionalSenderLabels([releaseNeg], now: now)
    #expect(cleared.moderationWarning == nil)
  }

  @Test("A label the person turned off gives no warning, and the source's own setting wins")
  func respectsLabelSettings() throws {
    let intel = "did:web:intel.catbird.blue"
    let labels = [try label(src: intel, uri: "did:plc:suspect04", val: "follow-spam")]
    let intelDID = try DID(didString: intel)
    func warning(general: LabelPreference?, own: LabelPreference?) -> String? {
      let prefs = ModerationPrefs(
        adultContentEnabled: false,
        labels: general.map { ["follow-spam": $0] } ?? [:],
        labelers: [ModerationPrefsLabeler(did: intelDID, labels: own.map { ["follow-spam": $0] } ?? [:])]
      )
      return MessageRequestPresentation.moderationWarning(
        for: labels, senderDID: "did:plc:suspect04", prefs: prefs, now: now
      )?.labelValue
    }
    #expect(warning(general: nil, own: nil) == "follow-spam")
    #expect(warning(general: .ignore, own: nil) == nil)
    #expect(warning(general: nil, own: .ignore) == nil)
    #expect(warning(general: .ignore, own: .warn) == "follow-spam")
  }

  // MARK: - Helpers

  private func profile(
    did: String, handle: String, displayName: String?,
    labels: [ComAtprotoLabelDefs.Label]? = nil
  ) throws -> ChatBskyActorDefs.ProfileViewBasic {
    try ChatBskyActorDefs.ProfileViewBasic(
      did: DID(didString: did), handle: Handle(handleString: handle), displayName: displayName,
      avatar: nil, associated: nil, viewer: nil, labels: labels, createdAt: nil,
      chatDisabled: nil, verification: nil, kind: nil)
  }

  private func label(
    src: String = "did:web:intel.catbird.blue",
    uri: String,
    val: String,
    neg: Bool? = nil,
    exp: Date? = nil
  ) throws -> ComAtprotoLabelDefs.Label {
    try ComAtprotoLabelDefs.Label(
      ver: 1,
      src: DID(didString: src),
      uri: URI(uriString: uri),
      cid: nil,
      val: val,
      neg: neg,
      cts: ATProtocolDate(date: now.addingTimeInterval(-300)),
      exp: exp.map(ATProtocolDate.init(date:)),
      sig: nil
    )
  }
}
