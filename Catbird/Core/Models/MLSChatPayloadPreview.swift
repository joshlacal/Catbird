import Foundation

// MARK: - MLSChatPayloadPreview

/// What a person should read for a decrypted encrypted-chat payload on surfaces that show a
/// single line of text: notification banners and chat request previews.
///
/// The chat engine hands these surfaces either the message text it already extracted or, for a
/// payload with no `text` field (a reaction, an edit, a read receipt, a photo with no caption),
/// the payload's raw JSON. This type turns both into words, and says when a payload is a control
/// message that should not be announced at all. It reads the JSON loosely, so it also covers a
/// bare `{"text": …}` frame that has no `version` or `messageType`.
///
/// Compiled into the app, the Notification Service Extension and the test bundle.
enum MLSChatPayloadPreview: Equatable, Sendable {
  /// Text to show.
  case visible(String)
  /// A control message (removed reaction, edit, read receipt, typing, delivery ack, recovery
  /// request, history marker, or a type this build does not know). Nothing worth announcing.
  case silent

  /// The text to show, or `nil` for a silent payload.
  var text: String? {
    switch self {
    case .visible(let text): text
    case .silent: nil
    }
  }

  // MARK: Entry Points

  /// Classifies the body the engine returned for a decrypted push.
  ///
  /// The engine already extracted the text of a text message, so a body is read as a payload only
  /// when it is a JSON object that names its `messageType`. Anything else is the message text.
  static func notificationBody(forEngineBody body: String) -> MLSChatPayloadPreview {
    if let object = payloadObject(from: body), object["messageType"] is String {
      return classify(object)
    }
    let trimmed = body.trimmingCharacters(in: .whitespacesAndNewlines)
    return trimmed.isEmpty ? .visible(sentAMessage) : .visible(body)
  }

  /// The opening text of an encrypted chat request, or `nil` when the request carries nothing
  /// a person should read (callers then show their own "wants to start a chat" line).
  static func requestPreviewText(payloadJSON: String) -> String? {
    let trimmed = payloadJSON.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return nil }
    guard let object = payloadObject(from: trimmed) else { return trimmed }
    if object["messageType"] is String {
      return classify(object).text
    }
    if let text = nonEmptyText(in: object) {
      return text
    }
    if let embed = object["embed"] as? [String: Any] {
      return embedDescription(embed)
    }
    return nil
  }

  // MARK: Classification

  private static func classify(_ object: [String: Any]) -> MLSChatPayloadPreview {
    let messageType = object["messageType"] as? String ?? "text"
    switch messageType {
    case "text":
      if let text = nonEmptyText(in: object) {
        return .visible(text)
      }
      if let embed = object["embed"] as? [String: Any] {
        return .visible(embedDescription(embed))
      }
      return .visible(sentAMessage)
    case "reaction":
      return reactionPreview(object["reaction"] as? [String: Any])
    case "adminRoster", "adminAction":
      return .visible(
        String(
          localized: "Group settings updated",
          comment: "Notification body when encrypted group settings or admins change"
        )
      )
    default:
      // edit, readReceipt, typing, deliveryAck, recoveryRequest, system, and unknown types.
      return .silent
    }
  }

  private static func reactionPreview(_ reaction: [String: Any]?) -> MLSChatPayloadPreview {
    guard let reaction,
          let emoji = (reaction["emoji"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
          !emoji.isEmpty
    else {
      return .silent
    }
    let action = (reaction["action"] as? String)?.lowercased() ?? "add"
    guard action == "add" else { return .silent }
    return .visible(
      String(
        localized: "Reacted \(emoji) to a message",
        comment: "Notification body when someone reacts to an encrypted chat message. The placeholder is the emoji."
      )
    )
  }

  private static func embedDescription(_ embed: [String: Any]) -> String {
    let kind = (embed["type"] as? String)?.lowercased() ?? ""
    switch kind {
    case "image", "images", "photo":
      return String(localized: "Sent a photo", comment: "Chat preview when an encrypted message is a photo with no text")
    case "video":
      return String(localized: "Sent a video", comment: "Chat preview when an encrypted message is a video with no text")
    case "gif":
      return String(localized: "Sent a GIF", comment: "Chat preview when an encrypted message is a GIF with no text")
    case "audio", "voice", "voicememo", "voicemessage":
      return String(
        localized: "Sent a voice message",
        comment: "Chat preview when an encrypted message is a voice message with no text"
      )
    case "groupinvitation":
      return String(
        localized: "Sent a group invitation",
        comment: "Chat preview when an encrypted message is an invitation to a group chat"
      )
    case "record", "post", "blueskypost", "bskypost":
      return String(localized: "Shared a post", comment: "Chat preview when an encrypted message shares a Bluesky post")
    case "link", "external":
      return String(localized: "Shared a link", comment: "Chat preview when an encrypted message shares a link")
    default:
      return String(
        localized: "Sent an attachment",
        comment: "Chat preview when an encrypted message carries an attachment of an unrecognized kind"
      )
    }
  }

  // MARK: Helpers

  private static var sentAMessage: String {
    String(localized: "Sent a message", comment: "Chat preview when an encrypted message has no text to show")
  }

  private static func payloadObject(from string: String) -> [String: Any]? {
    let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
    guard trimmed.hasPrefix("{"), let data = trimmed.data(using: .utf8) else { return nil }
    return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
  }

  private static func nonEmptyText(in object: [String: Any]) -> String? {
    for key in ["text", "content", "plaintext"] {
      if let text = object[key] as? String,
         !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      {
        return text
      }
    }
    return nil
  }
}
