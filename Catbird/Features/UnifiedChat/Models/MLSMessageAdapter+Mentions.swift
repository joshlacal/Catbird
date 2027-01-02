import Foundation

extension MLSMessageAdapter {
  var attributedText: AttributedString {
    let base = ChatTextRenderer.attributedString(for: text)
    guard !isSystemMessage else { return base }
    return ChatMentionLinking.linking(base, text: text, roster: mentionRoster)
  }

  /// The content signature, plus who is linked as mentioned, so a row is redrawn when the
  /// roster learns a handle its text names.
  var renderSignature: String {
    let mentioned = ChatMentionLinking.mentions(in: storedText, roster: mentionRoster)
    guard !isSystemMessage, !mentioned.isEmpty else { return contentSignature }
    return "\(contentSignature)|\(mentioned.map(\.did).joined(separator: ","))"
  }
}
