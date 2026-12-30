#if os(iOS)
  import UIKit

  extension ChatCollectionViewController {
    /// Scrolls to a matched message (centered vertically) and applies a brief accent highlight wash.
    func scrollToMessageWithSearchHighlight(id: String) {
      scrollToMessage(id: id, highlight: true)
    }

    /// Scrolls the transcript back to the newest message from the search bottom bar.
    func scrollToLatestMessageFromSearch() {
      scrollToBottom(animated: true)
    }
  }
#endif
