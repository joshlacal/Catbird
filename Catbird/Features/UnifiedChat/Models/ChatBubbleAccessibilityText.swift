import Foundation

/// What VoiceOver reads for one chat bubble. Plain bubbles are one element
/// (sender, text, time). Bubbles with embeds keep their children so shared
/// posts and links stay reachable, so the time is exposed as its own trailing
/// element instead; the time must never depend on the tap-to-reveal row.
struct ChatBubbleAccessibilityText: Equatable {
  let combinesChildren: Bool
  /// Label for the combined element; unused when children are kept.
  let combinedLabel: String
  /// Separate time element for bubbles that keep their children.
  let separateTimeLabel: String?

  /// - Parameter isHidden: The bubble shows the blocked-account placeholder, so its text must not be
  ///   read, and its button to show the message has to stay reachable.
  init(sender: String, text: String, time: String, hasEmbed: Bool, isHidden: Bool = false) {
    let keepsChildren = hasEmbed || isHidden
    combinesChildren = !keepsChildren
    combinedLabel = [sender, isHidden ? "" : text, time].filter { !$0.isEmpty }.joined(separator: ", ")
    separateTimeLabel = keepsChildren && !time.isEmpty ? time : nil
  }
}
