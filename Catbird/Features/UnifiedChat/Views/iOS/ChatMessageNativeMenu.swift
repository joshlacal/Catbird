#if os(iOS)
import UIKit

/// Builds the long-press menu for a chat message: the quick reactions as one
/// native horizontal palette, then "More Reactions" and the other actions.
/// The palette fits six items on a phone, so "More Reactions" sits directly
/// under it as a labelled row instead of scrolling out of sight at its end.
@MainActor
enum ChatMessageNativeMenu {
  static let reactionsIdentifier = UIMenu.Identifier("chat.message.reactions")
  static let actionsIdentifier = UIMenu.Identifier("chat.message.actions")

  static func make(
    actions: [ChatMessageMenuAction],
    reactedEmojis: Set<String>,
    fontManager: FontManager,
    handler: @escaping @MainActor (ChatMessageMenuAction) -> Void
  ) -> UIMenu {
    func element(_ action: ChatMessageMenuAction) -> UIAction {
      let image: UIImage?
      var state: UIMenuElement.State = .off
      if case .reaction(let emoji) = action {
        image = emojiImage(emoji, fontManager: fontManager)
        state = reactedEmojis.contains(emoji) ? .on : .off
      } else {
        image = action.symbolName.flatMap { UIImage(systemName: $0) }
      }
      let element = UIAction(
        title: action.title,
        image: image,
        identifier: UIAction.Identifier(action.identifier),
        attributes: action.isDestructive ? [.destructive] : [],
        state: state
      ) { _ in
        MainActor.assumeIsolated { handler(action) }
      }
      return element
    }

    let paletteActions = actions.filter(\.belongsInReactionPalette)
    let otherActions = actions.filter { !$0.belongsInReactionPalette }
    var children: [UIMenuElement] = []
    if !paletteActions.isEmpty {
      children.append(UIMenu(
        title: "",
        identifier: reactionsIdentifier,
        options: [.displayInline, .displayAsPalette],
        children: paletteActions.map(element)
      ))
    }
    children += otherActions.map(element)
    return UIMenu(title: "", identifier: actionsIdentifier, children: children)
  }

  /// A palette shows images, so each emoji is drawn into one at the user's font scale.
  private static func emojiImage(_ emoji: String, fontManager: FontManager) -> UIImage {
    let font = AppUIFont.font(fontManager, size: 20, weight: .regular, textStyle: .body)
    let attributes: [NSAttributedString.Key: Any] = [.font: font]
    let text = emoji as NSString
    let size = text.size(withAttributes: attributes)
    let canvas = CGSize(width: ceil(size.width), height: ceil(size.height))
    return UIGraphicsImageRenderer(size: canvas).image { _ in
      text.draw(at: .zero, withAttributes: attributes)
    }.withRenderingMode(.alwaysOriginal)
  }
}

private extension ChatMessageMenuAction {
  var belongsInReactionPalette: Bool {
    if case .reaction = self { return true }
    return false
  }
}
#endif
