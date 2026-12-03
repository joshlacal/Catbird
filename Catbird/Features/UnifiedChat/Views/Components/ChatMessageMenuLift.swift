import Observation

/// The message whose bubble is lifted into an open long-press menu.
///
/// The system keeps a lifted preview inside the screen margins, so it can sit a
/// few points away from the bubble it came from. Hiding that bubble while the
/// menu is open stops its edge from peeking out from under the preview.
@MainActor @Observable
final class ChatMessageMenuLift {
  var liftedMessageID: String?

  func isLifted(_ messageID: String) -> Bool {
    liftedMessageID == messageID
  }
}
