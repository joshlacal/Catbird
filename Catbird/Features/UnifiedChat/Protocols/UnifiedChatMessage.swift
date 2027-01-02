import Foundation

// MARK: - UnifiedChatMessage

/// Protocol that unifies Bluesky Chat and MLS Chat messages
protocol UnifiedChatMessage: Identifiable, Hashable, Sendable {
  var id: String { get }
  /// Identity used for collection-view diffing. Defaults to `id`. MLS keeps
  /// one stable item identity across the optimistic-pending → server-confirmed
  /// handover so the bubble reconfigures in place instead of being deleted and
  /// re-inserted (which flickers).
  var diffableID: String { get }
  var text: String { get }
  var attributedText: AttributedString { get }
  /// Content compared when deciding whether to reconfigure a transcript cell.
  var renderSignature: String { get }
  var senderID: String { get }
  var senderDisplayName: String? { get }
  var senderAvatarURL: URL? { get }
  var sentAt: Date { get }
  var isFromCurrentUser: Bool { get }
  var reactions: [UnifiedReaction] { get }
  var embed: UnifiedEmbed? { get }
  var sendState: MessageSendState { get }
  var canEdit: Bool { get }
  var canUnsend: Bool { get }
  /// Whether a reply may name this message. Bluesky rows the server has not
  /// confirmed carry a local `pending-` ID the server cannot resolve.
  var canReply: Bool { get }
  /// Whether reactions may be added to this message; false for the same rows.
  var canReact: Bool { get }
  /// Whether "Delete for Me" is offered. A send that may still reach the server
  /// cannot be recalled by deleting its row, so it is not offered until the
  /// send has failed or been confirmed.
  var canDeleteForMe: Bool { get }
  var isEdited: Bool { get }
  var editedAt: Date? { get }
  var isTombstone: Bool { get }
  var deletedAt: Date? { get }
  var isSystemMessage: Bool { get }
  var systemEvent: UnifiedSystemEvent? { get }
  var systemGroupEvents: [UnifiedSystemEvent]? { get }
  var isSystemGroup: Bool { get }
  var isExpanded: Bool { get }
  var replyContext: UnifiedMessageReplyContext? { get }
  /// False when the message could not be read (for example an encrypted message
  /// that failed to decrypt), so its text is a placeholder, not what was sent.
  var hasReadableContent: Bool { get }
  /// True when a workspace `#channel` message was sent by an account in the viewer's
  /// local Bluesky block list (`Spec §6.1`). Rendered collapsed with a "Show hidden message" reveal.
  var isCollapsedByLocalBlock: Bool { get }
}

extension UnifiedChatMessage {
  var isCollapsedByLocalBlock: Bool { false }
}

/// Hydrated reply context for a chat message
struct UnifiedMessageReplyContext: Hashable, Sendable {
  enum Kind: Hashable, Sendable {
    case message(id: String, senderDID: String, senderDisplayName: String?, text: String)
    case deleted
    case beforeUserJoined
    case unexpected(String)
  }

  let kind: Kind
  let referencedMessageID: String?
  let senderDisplayName: String?
  let previewText: String
  let isTappable: Bool

  init(
    kind: Kind,
    referencedMessageID: String?,
    senderDisplayName: String?,
    previewText: String,
    isTappable: Bool
  ) {
    self.kind = kind
    self.referencedMessageID = referencedMessageID
    self.senderDisplayName = senderDisplayName
    self.previewText = previewText
    self.isTappable = isTappable
  }
}

/// Represents an in-stream system event (e.g. member joined, group edited, chat locked)
struct UnifiedSystemEvent: Hashable, Sendable {
  enum Kind: Hashable, Sendable {
    case memberAdded(memberDID: String, role: String?)
    case memberRemoved(memberDID: String, removedByDID: String?)
    case memberJoined(memberDID: String, role: String?)
    case memberLeave(memberDID: String)
    case convoLocked(byDID: String?)
    case convoUnlocked(byDID: String?)
    case convoEnded(byDID: String?)
    case groupEdited(oldName: String?, newName: String?)
    case joinLinkCreated
    case joinLinkEdited
    case joinLinkEnabled
    case joinLinkDisabled
    case generic(String)
  }

  let id: String
  let kind: Kind
  let sentAt: Date
  let messageText: String
  let iconName: String
  let referencedDIDs: [String]
  let referencedNames: [String: String]

  init(
    id: String,
    kind: Kind,
    sentAt: Date,
    messageText: String,
    iconName: String,
    referencedDIDs: [String] = [],
    referencedNames: [String: String] = [:]
  ) {
    self.id = id
    self.kind = kind
    self.sentAt = sentAt
    self.messageText = messageText
    self.iconName = iconName
    self.referencedDIDs = referencedDIDs
    self.referencedNames = referencedNames
  }
}

// MARK: - MessageSendState

/// Message send state
enum MessageSendState: Hashable, Sendable {
  case sending
  case retrying(attempt: Int, nextAttemptAt: Date, reason: String)
  case waitingForPeer(reason: String)
  case sent
  case delivered
  case read
  case failed(String)
}

// MARK: - UnifiedChatMessage Default Rich Text

extension UnifiedChatMessage {
  var diffableID: String { id }

  var attributedText: AttributedString {
    ChatTextRenderer.attributedString(for: text)
  }

  var renderSignature: String {
    UnifiedChatRenderSignature.makeSignature(for: self)
  }

  var canEdit: Bool { false }
  var canUnsend: Bool { false }
  var canReply: Bool { true }
  var canReact: Bool { true }
  var canDeleteForMe: Bool { true }
  var isEdited: Bool { false }
  var editedAt: Date? { nil }
  var isTombstone: Bool { false }
  var deletedAt: Date? { nil }
  var isSystemMessage: Bool { false }
  var systemEvent: UnifiedSystemEvent? { nil }
  var systemGroupEvents: [UnifiedSystemEvent]? { nil }
  var isSystemGroup: Bool { false }
  var isExpanded: Bool { false }
  var replyContext: UnifiedMessageReplyContext? { nil }
  var hasReadableContent: Bool { true }
}

// MARK: - ChatTextRenderer

enum ChatTextRenderer {
  private static let linkDetector = try? NSDataDetector(
    types: NSTextCheckingResult.CheckingType.link.rawValue
  )
  private static let cacheLock = NSLock()
  private static let maxCachedEntries = 1024
  nonisolated(unsafe) private static var cache: [String: AttributedString] = [:]

  /// Fast UTF-8 scan rejecting strings that cannot contain any URL, scheme, or domain.
  /// Every `NSDataDetector(.link)` match requires either `:` (e.g. `https://`, `mailto:`)
  /// or `.` followed immediately by a non-whitespace byte (e.g. `catbird.blue`).
  /// Sentence-ending periods followed by whitespace or end-of-string skip regex evaluation.
  static func mayContainLink(_ text: String) -> Bool {
    let utf8 = text.utf8
    var iterator = utf8.makeIterator()
    var prevWasDot = false
    var hasNonASCII = false
    while let byte = iterator.next() {
      if byte == UInt8(ascii: ":") {
        return true
      }
      if prevWasDot {
        if byte != UInt8(ascii: " ")
          && byte != UInt8(ascii: "\n")
          && byte != UInt8(ascii: "\r")
          && byte != UInt8(ascii: "\t")
        {
          return true
        }
        prevWasDot = false
      }
      if byte == UInt8(ascii: ".") {
        prevWasDot = true
      } else if byte >= 0x80 {
        hasNonASCII = true
      }
    }
    if hasNonASCII && (text.contains("。") || text.contains("．")) {
      return true
    }
    return false
  }

  static func attributedString(for text: String) -> AttributedString {
    guard !text.isEmpty else { return AttributedString() }

    if !mayContainLink(text) {
      return AttributedString(text)
    }

    cacheLock.lock()
    if let cached = cache[text] {
      cacheLock.unlock()
      return cached
    }
    cacheLock.unlock()

    var attributed = AttributedString(text)
    let nsText = text as NSString

    linkDetector?.enumerateMatches(
      in: text,
      options: [],
      range: NSRange(location: 0, length: nsText.length)
    ) { match, _, _ in
      guard
        let match,
        let url = match.url,
        let stringRange = Range(match.range, in: text),
        let attributedRange = Range(stringRange, in: attributed)
      else {
        return
      }

      attributed[attributedRange].link = url
      attributed[attributedRange].underlineStyle = .single
    }

    if text.utf8.count <= 4096 {
      cacheLock.lock()
      if cache.count >= maxCachedEntries {
        cache.removeAll(keepingCapacity: true)
      }
      cache[text] = attributed
      cacheLock.unlock()
    }

    return attributed
  }
}

extension UnifiedMessageGrouping {
  /// Computes grouping positions for an entire transcript in a single O(N) pass,
  /// keyed by both `diffableID` and `id` so cell configuration avoids O(N) scans per cell.
  static func groupPositions<Message: UnifiedChatMessage>(
    for messages: [Message],
    calendar: Calendar = .current
  ) -> [String: UnifiedMessageGroupPosition] {
    guard !messages.isEmpty else { return [:] }
    return ChatTranscriptPlan.build(messages: messages) { calendar.startOfDay(for: $0) }.positions
  }
}
