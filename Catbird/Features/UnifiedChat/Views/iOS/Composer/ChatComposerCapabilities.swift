import Foundation

/// What one chat kind's composer may offer. The composer view is shared; the
/// differences between Bluesky DMs and encrypted chats are only this value.
struct ChatComposerCapabilities: Equatable, Sendable {
  /// Attachment kinds offered by the plus menu, in menu order.
  var attachments: [ChatComposerAttachmentKind]
  var allowsVoice: Bool
  var allowsEdit: Bool
  var allowsReply: Bool
  /// Grapheme limit of the trimmed message text, `nil` for none.
  var characterLimit: Int?

  /// Images can enter the composer (picker or clipboard paste).
  var allowsImages: Bool { attachments.contains(.photo) }

  /// `chat.bsky.convo.defs#messageInput` embeds only `app.bsky.embed.record`
  /// (a shared post); replies and the 1,000-grapheme limit come from the same lexicon.
  static func bluesky(characterLimit: Int) -> ChatComposerCapabilities {
    ChatComposerCapabilities(
      attachments: [.post], allowsVoice: false, allowsEdit: false,
      allowsReply: true, characterLimit: characterLimit)
  }

  /// Encrypted chats carry images, GIFs, posts and voice inside the MLS payload,
  /// and support editing. Replies are not part of the encrypted payload today.
  static let encrypted = ChatComposerCapabilities(
    attachments: [.photo, .gif, .post], allowsVoice: true, allowsEdit: true,
    allowsReply: false, characterLimit: nil)
}

/// A staged attachment kind, named in the attached-content row.
enum ChatComposerAttachmentKind: String, CaseIterable, Sendable {
  case photo
  case gif
  case post
  case voice

  var title: String {
    switch self {
    case .photo:
      return String(localized: "Photo", comment: "Chat composer attached-content row title for a staged photo")
    case .gif:
      return String(localized: "GIF", comment: "Chat composer attached-content row title for a staged GIF")
    case .post:
      return String(localized: "Post", comment: "Chat composer attached-content row title for a staged Bluesky post")
    case .voice:
      return String(localized: "Voice message", comment: "Chat composer attached-content row title for a staged voice message")
    }
  }

  var systemImage: String {
    switch self {
    case .photo: return "photo"
    case .gif: return "photo.on.rectangle"
    case .post: return "text.bubble"
    case .voice: return "waveform"
    }
  }

  /// Plus-menu action title for kinds that are picked from the menu.
  var menuTitle: LocalizedStringResource? {
    switch self {
    case .photo:
      return LocalizedStringResource("Send Image", comment: "Chat attachment menu action to pick and send an image")
    case .gif:
      return LocalizedStringResource("Add GIF", comment: "Chat attachment menu action to pick and send a GIF")
    case .post:
      return LocalizedStringResource("Share Post", comment: "Chat attachment menu action to share a Bluesky post")
    case .voice:
      return nil
    }
  }

  /// Brand palette of the kind's icon in the glass menu over the keyboard.
  var menuTint: AccentColorOption {
    switch self {
    case .photo: return .catbird
    case .gif: return .lavender
    case .post: return .twilight
    case .voice: return .sunrise
    }
  }
}

/// Character-count presentation for composers with a limit.
struct ChatComposerCharacterBudget: Equatable, Sendable {
  /// Counter appears this many graphemes before the limit.
  static let warningMargin = 100

  let length: Int
  let limit: Int?

  init(text: String, limit: Int?) {
    self.length = text.trimmingCharacters(in: .whitespacesAndNewlines).count
    self.limit = limit
  }

  var showsCounter: Bool {
    guard let limit else { return false }
    return length > limit - Self.warningMargin
  }

  var isOverLimit: Bool {
    guard let limit else { return false }
    return length > limit
  }
}
