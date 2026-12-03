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

  init(sender: String, text: String, time: String, hasEmbed: Bool) {
    combinesChildren = !hasEmbed
    combinedLabel = [sender, text, time].filter { !$0.isEmpty }.joined(separator: ", ")
    separateTimeLabel = hasEmbed && !time.isEmpty ? time : nil
  }
}
