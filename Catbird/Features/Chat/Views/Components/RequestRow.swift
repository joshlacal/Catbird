import Petrel
import SwiftUI

// MARK: - Request Model

/// A person shown in a message request: the sender, or another member of the
/// chat. Built from Bluesky chat profiles or MLS enricher data so both request
/// providers render through one row.
struct RequestParticipant: Hashable, Sendable, Identifiable {
  let did: String
  let handle: String?
  let displayName: String?
  let avatarURL: URL?
  var badge: VerificationBadgeKind?
  /// Deleted Bluesky accounts keep a placeholder handle and have no profile.
  var isDeletedAccount = false
  /// Active ATProto moderation / anti-spam labels observed on this participant's profile.
  var labels: [ComAtprotoLabelDefs.Label] = []

  var id: String { did }

  /// The best human-readable name, or nil when only the DID is known.
  var name: String? {
    if let displayName = displayName?.trimmingCharacters(in: .whitespacesAndNewlines),
       !displayName.isEmpty {
      return displayName
    }
    if isDeletedAccount {
      return String(localized: "Deleted Account", comment: "Placeholder display name for a deleted Bluesky account")
    }
    return handleText
  }

  var handleText: String? {
    guard let handle, !handle.isEmpty, !isDeletedAccount else { return nil }
    return "@\(handle)"
  }

  /// The handle as a secondary line, omitted when it is already the name.
  var secondaryHandle: String? {
    guard let handleText, name != handleText else { return nil }
    return handleText
  }

  var canOpenProfile: Bool { !isDeletedAccount }
}

/// Which request system a request belongs to. Each becomes one list section.
enum MessageRequestSource: String, CaseIterable, Hashable, Sendable {
  case bluesky
  case encrypted

  var title: String {
    switch self {
    case .bluesky:
      String(localized: "Bluesky", comment: "Section header for Bluesky direct message requests")
    case .encrypted:
      String(localized: "Encrypted chats", comment: "Section header for end-to-end encrypted chat requests")
    }
  }
}

/// Where a request came from, which decides how its actions are performed.
enum MessageRequestOrigin: Hashable, Sendable {
  /// A `chat.bsky` conversation with status "request".
  case bluesky(convoID: String)
  /// A verified MLS direct request with a Rust-side consent projection.
  case encryptedDirect(conversationID: String)
  /// A pre-verification MLS request (direct or group) tracked only locally.
  case encryptedLegacy(conversationID: String)

  var source: MessageRequestSource {
    switch self {
    case .bluesky: .bluesky
    case .encryptedDirect, .encryptedLegacy: .encrypted
    }
  }
}

/// The request body shown under the sender: real message text, or a
/// description when the content itself is not shown.
enum MessageRequestPreview: Hashable, Sendable {
  case message(String)
  case description(String)

  var text: String {
    switch self {
    case .message(let text), .description(let text): text
    }
  }
}

/// Structured moderation or anti-spam warning surfaced on a message request
/// before the recipient accepts or replies.
struct MessageRequestModerationWarning: Hashable, Sendable {
  enum Severity: Int, Comparable, Hashable, Sendable {
    case caution = 1
    case highRisk = 2

    static func < (lhs: Self, rhs: Self) -> Bool {
      lhs.rawValue < rhs.rawValue
    }
  }

  let labelValue: String
  let severity: Severity
  let badgeTitle: String
  let bannerTitle: String
  let bannerMessage: String
  let additionalCount: Int

  var tone: CatbirdTone {
    switch severity {
    case .highRisk: .danger
    case .caution: .warning
    }
  }
}

/// One pending request, provider-neutral. Rows, the detail screen, and the
/// UI fixture all render from this value.
struct MessageRequestItem: Identifiable, Hashable, Sendable {
  let id: String
  let origin: MessageRequestOrigin
  /// The person who sent the request or invitation, when known.
  var sender: RequestParticipant?
  /// Everyone in the chat except the current user.
  var participants: [RequestParticipant]
  /// Set for group chats: the group's display title.
  let groupTitle: String?
  let memberCount: Int?
  let date: Date?
  let context: String?
  let preview: MessageRequestPreview
  let isUnread: Bool
  var moderationWarning: MessageRequestModerationWarning? = nil

  var source: MessageRequestSource { origin.source }
  var isGroup: Bool { groupTitle != nil }

  /// Title for the row: the sender's name, else the group, else a description.
  var title: String {
    if let name = sender?.name { return name }
    if let groupTitle { return groupTitle }
    return source == .encrypted
      ? String(localized: "Encrypted chat request", comment: "Fallback title for an anonymous encrypted chat request")
      : String(localized: "Chat request", comment: "Fallback title for an anonymous Bluesky chat request")
  }

  /// Block and report both target the sender's account.
  var canModerateSender: Bool {
    guard let sender else { return false }
    return sender.canOpenProfile
  }

  /// Merges freshly hydrated Catbird Intel / AppView labels onto the sender and recomputes `moderationWarning`.
  func applyingAdditionalSenderLabels(
    _ additional: [ComAtprotoLabelDefs.Label],
    now: Date = Date()
  ) -> MessageRequestItem {
    guard !additional.isEmpty, var updatedSender = sender else { return self }
    let combined = updatedSender.labels + additional
    updatedSender.labels = combined
    var copy = self
    copy.sender = updatedSender
    copy.participants = participants.map { $0.did == updatedSender.did ? updatedSender : $0 }
    copy.moderationWarning = MessageRequestPresentation.moderationWarning(
      for: combined,
      senderDID: updatedSender.did,
      now: now
    )
    return copy
  }
}

/// One provider's requests, shown as one list section.
struct MessageRequestSection: Identifiable, Hashable {
  let source: MessageRequestSource
  let items: [MessageRequestItem]

  var id: MessageRequestSource { source }
}

/// A decision the user can make on a request.
enum MessageRequestDecision: Hashable, Sendable {
  case accept
  case decline
  case block
}

// MARK: - Presentation Logic

/// Pure text and grouping rules for message requests, kept free of SwiftUI so
/// they are unit-testable.
enum MessageRequestPresentation {
  static let newAccountWindow: TimeInterval = 7 * 24 * 60 * 60
  static var encryptedDirectDescription: String {
    String(
      localized: "Wants to start an encrypted chat",
      comment: "Fallback preview description for an incoming encrypted chat request without opening text"
    )
  }

  /// The social-proof line under a sender's name, or nil when nothing is known.
  static func contextLine(
    followsYou: Bool,
    knownFollowerNames: [String],
    knownFollowerCount: Int,
    accountCreatedAt: Date?,
    now: Date
  ) -> String? {
    let names = knownFollowerNames
      .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
      .filter { !$0.isEmpty }
    if let first = names.first {
      let total = max(knownFollowerCount, names.count)
      let followedBy: String
      switch total {
      case 1:
        followedBy = String(
          localized: "Followed by \(first)",
          comment: "Social proof showing one mutual follower (%@ = follower name)"
        )
      case 2 where names.count >= 2:
        followedBy = String(
          localized: "Followed by \(first) and \(names[1])",
          comment: "Social proof showing two mutual followers (%1$@ = first follower, %2$@ = second follower)"
        )
      default:
        let others = total - 1
        followedBy = String(
          localized: "Followed by \(first) and \(others) others you know",
          comment: "Social proof showing a named mutual follower and count of additional mutual followers (%1$@ = first follower, %2$lld = additional follower count)"
        )
      }
      return followsYou
        ? String(
            localized: "Follows you · \(followedBy)",
            comment: "Combined social proof when the sender follows you and has mutual followers (%@ = followed-by summary)"
          )
        : followedBy
    }
    if followsYou {
      return String(
        localized: "Follows you",
        comment: "Social proof badge when the request sender follows the current user"
      )
    }
    if let accountCreatedAt {
      let age = now.timeIntervalSince(accountCreatedAt)
      if age >= 0 && age < newAccountWindow {
        return String(
          localized: "New account",
          comment: "Social context badge when the request sender's account is less than 7 days old"
        )
      }
    }
    return nil
  }

  /// Describes a group invitation: `Invited you to "Title" · 4 members`.
  static func groupInvitationDescription(title: String?, memberCount: Int?) -> String {
    let trimmed = title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    if let memberCount, memberCount > 0 {
      if trimmed.isEmpty {
        return String(
          localized: "Invited you to a group chat · \(memberCount) members",
          comment: "Preview description for an unnamed group chat invitation with member count (%lld = member count)"
        )
      }
      return String(
        localized: "Invited you to “\(trimmed)” · \(memberCount) members",
        comment: "Preview description for a named group chat invitation with member count (%1$@ = group title, %2$lld = member count)"
      )
    }
    if trimmed.isEmpty {
      return String(
        localized: "Invited you to a group chat",
        comment: "Preview description for an unnamed group chat invitation"
      )
    }
    return String(
      localized: "Invited you to “\(trimmed)”",
      comment: "Preview description for a named group chat invitation (%@ = group title)"
    )
  }

  /// Compact trailing timestamp: "now", "5m", "3h", "2d", then a short date.
  static func relativeTimestamp(for date: Date, now: Date, calendar: Calendar = .current) -> String {
    let elapsed = now.timeIntervalSince(date)
    if elapsed < 60 {
      return String(localized: "now", comment: "Compact relative timestamp for less than one minute ago")
    }
    if elapsed < 60 * 60 {
      let minutes = Int(elapsed / 60)
      return String(localized: "\(minutes)m", comment: "Compact relative timestamp in minutes (%lld = minutes)")
    }
    if elapsed < 24 * 60 * 60 {
      let hours = Int(elapsed / (60 * 60))
      return String(localized: "\(hours)h", comment: "Compact relative timestamp in hours (%lld = hours)")
    }
    if elapsed < 7 * 24 * 60 * 60 {
      let days = Int(elapsed / (24 * 60 * 60))
      return String(localized: "\(days)d", comment: "Compact relative timestamp in days (%lld = days)")
    }
    let style = Date.FormatStyle(calendar: calendar, timeZone: calendar.timeZone).month(.abbreviated).day()
    if calendar.isDate(date, equalTo: now, toGranularity: .year) {
      return date.formatted(style)
    }
    return date.formatted(style.year())
  }

  /// Non-empty sections in display order. Empty sections are hidden.
  static func sections(
    bluesky: [MessageRequestItem],
    encrypted: [MessageRequestItem]
  ) -> [MessageRequestSection] {
    [
      MessageRequestSection(source: .bluesky, items: bluesky),
      MessageRequestSection(source: .encrypted, items: encrypted),
    ].filter { !$0.items.isEmpty }
  }

  /// Parses the RFC 3339 timestamps carried in MLS request metadata.
  static func parseTimestamp(_ value: String) -> Date? {
    let fractional = ISO8601DateFormatter()
    fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    if let date = fractional.date(from: value) { return date }
    let plain = ISO8601DateFormatter()
    plain.formatOptions = [.withInternetDateTime]
    return plain.date(from: value)
  }

  /// Evaluates non-self, unexpired, non-negated moderation & Catbird anti-spam labels on a request sender.
  static func moderationWarning(
    for labels: [ComAtprotoLabelDefs.Label],
    senderDID: String?,
    now: Date = Date()
  ) -> MessageRequestModerationWarning? {
    guard !labels.isEmpty else { return nil }
    let canonicalSender = canonicalDID(senderDID)

    struct NegKey: Hashable {
      let src: String
      let val: String
    }

    var negated = Set<NegKey>()
    for label in labels where label.neg == true {
      if let exp = label.exp?.date, exp <= now { continue }
      guard let src = canonicalDID(label.src.didString()) else { continue }
      let val = label.val.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
      if !val.isEmpty {
        negated.insert(NegKey(src: src, val: val))
      }
    }

    var activeValues = Set<String>()
    for label in labels where label.neg != true {
      if let exp = label.exp?.date, exp <= now { continue }
      guard let src = canonicalDID(label.src.didString()) else { continue }
      if let canonicalSender, src == canonicalSender { continue }
      let val = label.val.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
      guard !val.isEmpty, val != "!no-unauthenticated" else { continue }
      if negated.contains(NegKey(src: src, val: val)) { continue }
      if warningSpec(for: val) != nil {
        activeValues.insert(val)
      }
    }

    guard !activeValues.isEmpty else { return nil }
    for candidate in orderedWarningLabelValues where activeValues.contains(candidate) {
      if let spec = warningSpec(for: candidate) {
        return MessageRequestModerationWarning(
          labelValue: candidate,
          severity: spec.severity,
          badgeTitle: spec.badgeTitle,
          bannerTitle: spec.bannerTitle,
          bannerMessage: spec.bannerMessage,
          additionalCount: max(0, activeValues.count - 1)
        )
      }
    }
    return nil
  }

  private static let orderedWarningLabelValues: [String] = [
    "impostor-staff",
    "scam",
    "phishing",
    "unsafe-link",
    "security",
    "impersonation",
    "inauthentic",
    "solicitation-funnel",
    "cloaked-reply",
    "mention-spam",
    "compromised-account",
    "automated-funnel",
    "follow-spam",
    "spam",
    "catbird-spam",
    "engagement-farming",
    "misleading",
    "misinformation",
    "illicit",
    "threat",
    "!hide",
    "!warn"
  ]

  private struct WarningSpec {
    let severity: MessageRequestModerationWarning.Severity
    let badgeTitle: String
    let bannerTitle: String
    let bannerMessage: String
  }

  private static func warningSpec(for val: String) -> WarningSpec? {
    switch val {
    case "impostor-staff":
      WarningSpec(
        severity: .highRisk,
        badgeTitle: String(
          localized: "Unverified Staff Claim",
          comment: "Warning badge on a message request when the sender carries the impostor-staff label"
        ),
        bannerTitle: String(
          localized: "Unverified public-figure staff claim",
          comment: "Warning banner title on message request detail for impostor-staff label"
        ),
        bannerMessage: String(
          localized:
            "This account claims a management, PR, or assistant role for a public figure without mutual follow-back or a verified domain. Be cautious with unsolicited requests.",
          comment: "Warning banner message on message request detail for impostor-staff label"
        )
      )
    case "scam", "phishing", "unsafe-link", "security":
      WarningSpec(
        severity: .highRisk,
        badgeTitle: String(
          localized: "Scam Warning",
          comment: "Warning badge on a message request when the sender is flagged for scam or phishing"
        ),
        bannerTitle: String(
          localized: "Flagged for scam or deceptive activity",
          comment: "Warning banner title on message request detail for scam/phishing labels"
        ),
        bannerMessage: String(
          localized:
            "A moderation service flagged this account for scam, phishing, or unsafe link activity. Do not share personal information or move off-platform.",
          comment: "Warning banner message on message request detail for scam/phishing labels"
        )
      )
    case "impersonation":
      WarningSpec(
        severity: .highRisk,
        badgeTitle: String(
          localized: "Impersonation Warning",
          comment: "Warning badge on a message request when the sender is flagged for impersonation"
        ),
        bannerTitle: String(
          localized: "Flagged for impersonation",
          comment: "Warning banner title on message request detail for impersonation label"
        ),
        bannerMessage: String(
          localized:
            "A moderation service flagged this account for pretending to be another person or organization.",
          comment: "Warning banner message on message request detail for impersonation label"
        )
      )
    case "inauthentic":
      WarningSpec(
        severity: .highRisk,
        badgeTitle: String(
          localized: "Inauthentic Account",
          comment: "Warning badge on a message request when the sender is flagged as inauthentic"
        ),
        bannerTitle: String(
          localized: "Flagged as inauthentic",
          comment: "Warning banner title on message request detail for inauthentic label"
        ),
        bannerMessage: String(
          localized:
            "A moderation service flagged this account as a bot or person pretending to be someone else.",
          comment: "Warning banner message on message request detail for inauthentic label"
        )
      )
    case "solicitation-funnel", "cloaked-reply", "mention-spam":
      WarningSpec(
        severity: .caution,
        badgeTitle: String(
          localized: "Solicitation Spam",
          comment: "Warning badge on a message request when the sender is flagged for solicitation spam"
        ),
        bannerTitle: String(
          localized: "Flagged for unsolicited spam outreach",
          comment: "Warning banner title on message request detail for solicitation spam labels"
        ),
        bannerMessage: String(
          localized:
            "Catbird flagged this account for mass solicitation or spam outreach across unrelated threads.",
          comment: "Warning banner message on message request detail for solicitation spam labels"
        )
      )
    case "compromised-account":
      WarningSpec(
        severity: .caution,
        badgeTitle: String(
          localized: "Possibly Compromised",
          comment: "Warning badge on a message request when the sender account may be compromised"
        ),
        bannerTitle: String(
          localized: "Account may be compromised",
          comment: "Warning banner title on message request detail for compromised-account label"
        ),
        bannerMessage: String(
          localized:
            "This account recently showed signs of automated takeover activity. Verify their identity before replying.",
          comment: "Warning banner message on message request detail for compromised-account label"
        )
      )
    case "automated-funnel", "follow-spam", "spam", "catbird-spam", "engagement-farming":
      WarningSpec(
        severity: .caution,
        badgeTitle: String(
          localized: "Spam Warning",
          comment: "Warning badge on a message request when the sender is flagged for automated or spam behavior"
        ),
        bannerTitle: String(
          localized: "Flagged for automated or spam activity",
          comment: "Warning banner title on message request detail for automated/spam labels"
        ),
        bannerMessage: String(
          localized: "This account exhibits automated mass-outreach or spam patterns.",
          comment: "Warning banner message on message request detail for automated/spam labels"
        )
      )
    case "misleading", "misinformation", "illicit", "threat", "!hide", "!warn":
      WarningSpec(
        severity: .caution,
        badgeTitle: String(
          localized: "Moderation Warning",
          comment: "Generic moderation warning badge on a message request"
        ),
        bannerTitle: String(
          localized: "Moderation warning on this account",
          comment: "Generic moderation warning banner title on message request detail"
        ),
        bannerMessage: String(
          localized: "A moderation service applied a warning label to this sender’s account.",
          comment: "Generic moderation warning banner message on message request detail"
        )
      )
    default:
      nil
    }
  }

  private static func canonicalDID(_ raw: String?) -> String? {
    guard let raw else { return nil }
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return nil }
    return trimmed.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: true).first
      .map { String($0).lowercased() }
  }
}

// MARK: - Bluesky Mapping

extension RequestParticipant {
  init(bluesky profile: ChatBskyActorDefs.ProfileViewBasic) {
    self.init(
      did: profile.did.didString(),
      handle: profile.handle.description,
      displayName: profile.displayName,
      avatarURL: profile.finalAvatarURL(),
      badge: VerificationBadge.kind(for: profile.verification, did: profile.did),
      isDeletedAccount: profile.isDeletedBlueskyChatAccount,
      labels: profile.labels ?? []
    )
  }
}

extension MessageRequestItem {
  init(bluesky convo: ChatBskyConvoDefs.ConvoView, currentUserDID: String, now: Date) {
    let others = convo.displayMembersExcludingCurrentUser(currentUserDID: currentUserDID)
    let senderProfile = Self.blueskySender(of: convo, currentUserDID: currentUserDID)
    let isGroup = convo.isGroupConversation
    let viewer = senderProfile?.viewer
    let senderLabels = senderProfile?.labels ?? []
    self.init(
      id: "bsky:\(convo.id)",
      origin: .bluesky(convoID: convo.id),
      sender: senderProfile.map(RequestParticipant.init(bluesky:)),
      participants: others.map(RequestParticipant.init(bluesky:)),
      groupTitle: isGroup ? convo.displayTitle(currentUserDID: currentUserDID) : nil,
      memberCount: isGroup ? (convo.groupMetadata?.memberCount ?? convo.members.count) : nil,
      date: Self.blueskyDate(convo.lastMessage),
      context: MessageRequestPresentation.contextLine(
        followsYou: viewer?.followedBy != nil,
        knownFollowerNames: viewer?.knownFollowers?.followers.map { profile in
          profile.displayName?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty ?? "@\(profile.handle.description)"
        } ?? [],
        knownFollowerCount: viewer?.knownFollowers?.count ?? 0,
        accountCreatedAt: senderProfile?.createdAt?.date,
        now: now
      ),
      preview: Self.blueskyPreview(convo, isGroup: isGroup),
      isUnread: convo.unreadCount > 0,
      moderationWarning: MessageRequestPresentation.moderationWarning(
        for: senderLabels,
        senderDID: senderProfile?.did.didString(),
        now: now
      )
    )
  }

  /// The member who wrote the latest message, else the group owner, else the
  /// first other member.
  private static func blueskySender(
    of convo: ChatBskyConvoDefs.ConvoView,
    currentUserDID: String
  ) -> ChatBskyActorDefs.ProfileViewBasic? {
    if case .chatBskyConvoDefsMessageView(let message) = convo.lastMessage {
      let senderDID = message.sender.did.didString()
      if senderDID != currentUserDID,
         let member = convo.members.first(where: { $0.did.didString() == senderDID }) {
        return member
      }
    }
    return convo.primaryMember(currentUserDID: currentUserDID)
  }

  private static func blueskyDate(_ message: ChatBskyConvoDefs.ConvoViewLastMessageUnion?) -> Date? {
    switch message {
    case .chatBskyConvoDefsMessageView(let view): view.sentAt.date
    case .chatBskyConvoDefsSystemMessageView(let view): view.sentAt.date
    case .chatBskyConvoDefsDeletedMessageView, .unexpected, nil: nil
    }
  }

  private static func blueskyPreview(_ convo: ChatBskyConvoDefs.ConvoView, isGroup: Bool) -> MessageRequestPreview {
    switch convo.lastMessage {
    case .chatBskyConvoDefsMessageView(let view):
      let text = view.text.trimmingCharacters(in: .whitespacesAndNewlines)
      return text.isEmpty
        ? .description(String(localized: "Sent an attachment", comment: "Message request preview when the message has no text"))
        : .message(text)
    case .chatBskyConvoDefsDeletedMessageView:
      return .description(String(localized: "Message deleted", comment: "Message request preview when the latest message was deleted"))
    case .chatBskyConvoDefsSystemMessageView, .unexpected, nil:
      if isGroup {
        return .description(MessageRequestPresentation.groupInvitationDescription(
          title: convo.groupMetadata?.name, memberCount: convo.groupMetadata?.memberCount ?? convo.members.count))
      }
      return .description(String(localized: "Wants to chat", comment: "Message request preview when no message has been sent yet"))
    }
  }
}

private extension String {
  var nonEmpty: String? { isEmpty ? nil : self }
}

// MARK: - Request Row

/// One request in the Message Requests list. The sender block opens their
/// profile, the message block opens the request detail, and the button pair
/// makes the decision. Block and Report live in the "…" menu, swipe actions,
/// and context menu.
struct RequestRow: View {
  let item: MessageRequestItem
  let inFlight: MessageRequestDecision?
  let onOpenProfile: (String) -> Void
  let onOpenDetail: () -> Void
  let onAccept: () -> Void
  let onDecline: () -> Void
  let onBlock: () -> Void
  let onReport: () -> Void

  private var isProcessing: Bool { inFlight != nil }

  var body: some View {
    VStack(alignment: .leading, spacing: Space.md) {
      HStack(alignment: .top, spacing: Space.sm) {
        senderButton
        Spacer(minLength: Space.xs)
        trailingAccessories
      }

      Button(action: onOpenDetail) {
        VStack(alignment: .leading, spacing: Space.xs) {
          if let warning = item.moderationWarning {
            CatbirdBadge(
              Text(warning.badgeTitle),
              systemImage: "exclamationmark.triangle.fill",
              tone: warning.tone
            )
            .accessibilityIdentifier("messageRequests.warningBadge.\(item.id)")
          }
          if let context = item.context {
            Label(context, systemImage: "person.2")
              .labelStyle(RequestContextLabelStyle())
          }
          previewText
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .accessibilityLabel(detailAccessibilityLabel)
      .accessibilityHint("Opens the full request")
      .accessibilityIdentifier("messageRequests.detail.\(item.id)")

      RequestDecisionButtons(
        inFlight: inFlight,
        placement: .inline,
        onAccept: onAccept,
        onDecline: onDecline
      )
    }
    .padding(.vertical, Space.sm)
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("messageRequests.row.\(item.id)")
    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
      if item.canModerateSender {
        Button(action: onBlock) {
          Label("Block", systemImage: "hand.raised")
        }
        .tint(.red)
        Button(action: onReport) {
          Label("Report", systemImage: "exclamationmark.bubble")
        }
        .tint(.orange)
      }
    }
    .contextMenu {
      Button(action: onOpenDetail) {
        Label("View Request", systemImage: "text.bubble")
      }
      if let sender = item.sender, sender.canOpenProfile {
        Button { onOpenProfile(sender.did) } label: {
          Label("View Profile", systemImage: "person.crop.circle")
        }
      }
      moderationMenuItems
    }
  }

  // MARK: - Sender

  @ViewBuilder
  private var senderButton: some View {
    if let sender = item.sender, sender.canOpenProfile {
      Button { onOpenProfile(sender.did) } label: { senderLabel }
        .buttonStyle(.plain)
        .accessibilityLabel("\(item.title), view profile")
        .accessibilityIdentifier("messageRequests.profile.\(item.id)")
    } else {
      senderLabel
    }
  }

  private var senderLabel: some View {
    HStack(alignment: .center, spacing: Space.md) {
      RequestAvatar(item: item, size: AvatarSize.lg)

      VStack(alignment: .leading, spacing: Space.xs) {
        HStack(spacing: Space.xs) {
          Text(item.title)
            .appFont(AppTextRole.callout)
            .fontWeight(.semibold)
            .foregroundStyle(.primary)
            .lineLimit(1)
          if let badge = item.sender?.badge {
            VerificationBadgeView(kind: badge)
              .appFont(AppTextRole.caption)
          }
          if item.isUnread {
            Circle()
              .fill(Color.accentColor)
              .frame(width: 8, height: 8)
              .accessibilityLabel("Unread")
          }
        }
        if let handle = item.sender?.secondaryHandle {
          Text(verbatim: handle)
            .appFont(AppTextRole.footnote)
            .foregroundStyle(.secondary)
            .lineLimit(1)
        }
      }
    }
    .contentShape(Rectangle())
  }

  // MARK: - Trailing

  private var trailingAccessories: some View {
    HStack(spacing: Space.sm) {
      if let date = item.date {
        TimelineView(.periodic(from: .now, by: 60)) { context in
          Text(MessageRequestPresentation.relativeTimestamp(for: date, now: context.date))
            .appFont(AppTextRole.caption)
            .foregroundStyle(.secondary)
            .monospacedDigit()
            .fixedSize()
        }
        .accessibilityLabel(date.formatted(.relative(presentation: .named)))
      }

      Menu {
        Button(action: onOpenDetail) {
          Label("View Request", systemImage: "text.bubble")
        }
        moderationMenuItems
      } label: {
        CatbirdIconCircleLabel(systemImage: "ellipsis", size: .sm, style: .quiet)
      }
      .menuIndicator(.hidden)
      .buttonStyle(.plain)
      .disabled(isProcessing)
      .accessibilityLabel("More actions")
      .accessibilityIdentifier("messageRequests.more.\(item.id)")
    }
  }

  @ViewBuilder
  private var moderationMenuItems: some View {
    if item.canModerateSender {
      Divider()
      Button(action: onReport) {
        Label("Report…", systemImage: "exclamationmark.bubble")
      }
      Button(role: .destructive, action: onBlock) {
        Label("Block…", systemImage: "hand.raised")
      }
    }
  }

  // MARK: - Preview

  @ViewBuilder
  private var previewText: some View {
    switch item.preview {
    case .message(let text):
      Text(verbatim: text)
        .appFont(AppTextRole.footnote)
        .foregroundStyle(.primary)
        .lineLimit(2)
        .multilineTextAlignment(.leading)
    case .description(let text):
      Text(text)
        .appFont(AppTextRole.footnote)
        .foregroundStyle(.secondary)
        .lineLimit(2)
        .multilineTextAlignment(.leading)
    }
  }

  private var detailAccessibilityLabel: String {
    [item.moderationWarning?.badgeTitle, item.context, item.preview.text]
      .compactMap { $0 }
      .joined(separator: ". ")
  }
}

/// Small secondary context line ("Follows you") with a leading glyph.
private struct RequestContextLabelStyle: LabelStyle {
  func makeBody(configuration: Configuration) -> some View {
    HStack(spacing: Space.xs) {
      configuration.icon
        .appFont(AppTextRole.caption2)
        .accessibilityHidden(true)
      configuration.title
        .appFont(AppTextRole.caption)
        .lineLimit(1)
    }
    .foregroundStyle(.secondary)
  }
}

// MARK: - Avatar

/// Sender avatar, or a stacked group avatar when the sender is unknown.
struct RequestAvatar: View {
  let item: MessageRequestItem
  let size: CGFloat
  @Environment(\.catbirdTheme) private var theme

  var body: some View {
    if let sender = item.sender {
      AsyncProfileImage(url: sender.avatarURL, displayName: sender.name, size: size, did: sender.did)
        .overlay(alignment: .bottomTrailing) { encryptedBadge }
        .accessibilityHidden(true)
    } else if !item.participants.isEmpty {
      MLSGroupAvatarView(
        participants: item.participants.map {
          MLSParticipantViewModel(id: $0.did, handle: $0.handle ?? "", displayName: $0.displayName, avatarURL: $0.avatarURL)
        },
        size: size
      )
      .overlay(alignment: .bottomTrailing) { encryptedBadge }
      .accessibilityHidden(true)
    } else {
      Image(systemName: item.isGroup ? "person.2.fill" : "lock.fill")
        .appFont(fixedSize: size * 0.4)
        .foregroundStyle(.secondary)
        .frame(width: size, height: size)
        .background(theme.surface(.card), in: Circle())
        .accessibilityHidden(true)
    }
  }

  @ViewBuilder
  private var encryptedBadge: some View {
    if item.source == .encrypted {
      Image(systemName: "lock.fill")
        .appFont(fixedSize: size * 0.2, weight: .bold)
        .foregroundStyle(theme.onAccent)
        .frame(width: size * 0.38, height: size * 0.38)
        .background(theme.accentChrome, in: Circle())
        .overlay(Circle().stroke(theme.surface(.canvas), lineWidth: 2))
        .offset(x: 2, y: 2)
    }
  }
}

// MARK: - Decision Buttons

/// Where the Decline/Accept pair is drawn. Inline pairs sit in list rows;
/// floating pairs sit in a bottom bar over scrolling content.
enum RequestDecisionPlacement {
  case inline
  case floating
}

/// Full-width Decline + Accept pair with at least 44pt touch targets. The
/// button for the in-flight decision shows a spinner; both disable meanwhile.
struct RequestDecisionButtons: View {
  let inFlight: MessageRequestDecision?
  let placement: RequestDecisionPlacement
  var canAccept = true
  var canDecline = true
  let onAccept: () -> Void
  let onDecline: () -> Void

  private var buttonSize: CatbirdButtonSize { placement == .floating ? .lg : .md }

  var body: some View {
    HStack(spacing: Space.md) {
      Button(action: onDecline) {
        buttonLabel(
          "Decline",
          progressLabel: "Declining",
          showsProgress: inFlight == .decline
        )
      }
      .modifier(
        RequestDecisionButtonStyle(
          isAccept: false, placement: placement, size: buttonSize,
          isLoading: inFlight == .decline)
      )
      .disabled(inFlight != nil || !canDecline)

      Button(action: onAccept) {
        buttonLabel(
          "Accept",
          progressLabel: "Accepting",
          showsProgress: inFlight == .accept
        )
      }
      .modifier(
        RequestDecisionButtonStyle(
          isAccept: true, placement: placement, size: buttonSize,
          isLoading: inFlight == .accept)
      )
      .disabled(inFlight != nil || !canAccept)
    }
  }

  private func buttonLabel(
    _ title: LocalizedStringKey,
    progressLabel: LocalizedStringKey,
    showsProgress: Bool
  ) -> some View {
    Text(title)
      .frame(maxWidth: .infinity)
      .accessibilityLabel(showsProgress ? Text(progressLabel) : Text(title))
  }
}

/// Kit button style: `.primary`/`.tonal` inline and `.glassProminent`/`.glass`
/// when floating over scrolling content (with unified `onAccent`, Reduce Transparency,
/// and OLED True Black support via `CatbirdButtonStyle`).
struct RequestDecisionButtonStyle: ViewModifier {
  let isAccept: Bool
  let placement: RequestDecisionPlacement
  let size: CatbirdButtonSize
  let isLoading: Bool

  private var kind: CatbirdButtonKind {
    switch (placement, isAccept) {
    case (.floating, true): return .glassProminent
    case (.floating, false): return .glass
    case (.inline, true): return .primary
    case (.inline, false): return .tonal
    }
  }

  func body(content: Content) -> some View {
    content.buttonStyle(
      .catbird(kind, size: size, fullWidth: true, isLoading: isLoading)
    )
  }
}

/// Bottom bar hosting a floating decision pair: Liquid Glass buttons over the
/// content on iOS 26 / macOS 26, a bar material before.
struct RequestDecisionBar<Header: View>: View {
  let inFlight: MessageRequestDecision?
  var canAccept = true
  var canDecline = true
  let onAccept: () -> Void
  let onDecline: () -> Void
  @ViewBuilder var header: () -> Header

  var body: some View {
    VStack(spacing: Space.sm) {
      header()
      RequestDecisionButtons(
        inFlight: inFlight,
        placement: .floating,
        canAccept: canAccept,
        canDecline: canDecline,
        onAccept: onAccept,
        onDecline: onDecline
      )
    }
    .padding(.horizontal, Space.xl)
    .padding(.top, Space.md)
    .padding(.bottom, Space.sm)
    .modifier(RequestDecisionBarBackground())
  }
}

extension RequestDecisionBar where Header == EmptyView {
  init(
    inFlight: MessageRequestDecision?,
    canAccept: Bool = true,
    canDecline: Bool = true,
    onAccept: @escaping () -> Void,
    onDecline: @escaping () -> Void
  ) {
    self.init(
      inFlight: inFlight, canAccept: canAccept, canDecline: canDecline,
      onAccept: onAccept, onDecline: onDecline, header: { EmptyView() })
  }
}

private struct RequestDecisionBarBackground: ViewModifier {
  @Environment(\.catbirdTheme) private var theme

  func body(content: Content) -> some View {
    if #available(iOS 26.0, macOS 26.0, *) {
      GlassEffectContainer { content }
    } else {
      content.background(theme.surface(.elevated))
    }
  }
}
