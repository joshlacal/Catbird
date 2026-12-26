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

  /// Encrypted chats carry images, GIFs, posts, voice, edits, and quoted replies
  /// inside the MLS payload.
  static let encrypted = ChatComposerCapabilities(
    attachments: [.photo, .bluemoji, .gif, .post], allowsVoice: true, allowsEdit: true,
    allowsReply: true, characterLimit: nil)
}

/// Composer attachment choices. A Bluemoji selection stages an ordinary photo.
enum ChatComposerAttachmentKind: String, CaseIterable, Sendable {
  case photo
  case bluemoji
  case gif
  case post
  case voice

  var title: String {
    switch self {
    case .photo:
      return String(localized: "Photo", comment: "Chat composer attached-content row title for a staged photo")
    case .bluemoji:
      return String(localized: "Bluemoji", comment: "Name of the custom emoji picker in encrypted chat")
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
    case .bluemoji: return "face.smiling"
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
    case .bluemoji:
      return LocalizedStringResource(
        "Bluemoji & Stickers", comment: "Chat attachment menu action to pick a custom emoji image")
    case .gif:
      return LocalizedStringResource("Add GIF", comment: "Chat attachment menu action to pick and send a GIF")
    case .post:
      return LocalizedStringResource("Share Post", comment: "Chat attachment menu action to share a Bluesky post")
    case .voice:
      return nil
    }
  }

  /// The kind's color in the glass menu over the keyboard, the same as in the post composer.
  var menuHue: CatbirdHue {
    switch self {
    case .photo: return .mulberry
    case .bluemoji: return .mulberry
    case .gif: return .goldenrod
    case .post: return .pond
    case .voice: return .rosehip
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
