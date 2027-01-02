import SwiftUI

/// Colors the runs of a message bubble's text: plain words, links and `@mentions`.
enum ChatRichTextStyle {
  static func apply(
    to attributed: AttributedString,
    textColor: Color,
    linkColor: Color,
    mentionColor: Color
  ) -> AttributedString {
    var text = attributed
    for run in Array(text.runs) {
      let range = run.range
      guard let link = run.link else {
        text[range].foregroundColor = textColor
        continue
      }
      if ChatMentionLinking.isMentionURL(link) {
        // Weight and color mark a mention, so it carries no underline.
        text[range].foregroundColor = mentionColor
      } else {
        text[range].foregroundColor = linkColor
        text[range].underlineStyle = text[range].underlineStyle ?? .single
      }
    }
    return text
  }
}
