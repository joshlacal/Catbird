#if os(iOS)
  import UIKit

  struct ChatPendingMessageScrollRequest: Equatable {
    let id: String
    let highlight: Bool
  }

  extension ChatCollectionViewController {
    /// Scrolls to a matched message (centered vertically) and applies a brief accent highlight wash.
    func scrollToMessageWithSearchHighlight(id: String) {
      scrollToMessage(id: id, highlight: true)
    }

    /// Scrolls the transcript back to the newest message from the search bottom bar.
    func scrollToLatestMessageFromSearch() {
      pendingMessageScrollRequest = nil
      scrollToBottom(animated: true)
    }

    func scrollToMessage(id: String, highlight: Bool = true) {
      let request = ChatPendingMessageScrollRequest(id: id, highlight: highlight)
      guard let indexPath = messageIndexPath(for: id) else {
        pendingMessageScrollRequest = request
        return
      }
      pendingMessageScrollRequest = nil
      performScrollToMessage(at: indexPath, highlight: highlight)
    }

    func finishSnapshotUpdate() {
      applyPendingMessageScrollIfPossible()
      readStateAfterSnapshot()
    }

    func applyPendingMessageScrollIfPossible() {
      guard let request = pendingMessageScrollRequest,
        let indexPath = messageIndexPath(for: request.id)
      else {
        return
      }
      pendingMessageScrollRequest = nil
      performScrollToMessage(at: indexPath, highlight: request.highlight)
    }

    private func performScrollToMessage(at indexPath: IndexPath, highlight: Bool) {
      let layout = collectionView.collectionViewLayout as? ChatAnchoredLayout
      layout?.preservesSelfSizingAnchor = false
      defer { layout?.preservesSelfSizingAnchor = true }
      UIView.performWithoutAnimation {
        collectionView.layoutIfNeeded()
        collectionView.scrollToItem(at: indexPath, at: .centeredVertically, animated: false)
        collectionView.layoutIfNeeded()
      }

      guard highlight else { return }
      DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
        guard let self, let cell = self.collectionView.cellForItem(at: indexPath) else { return }
        let highlightColor = UIColor(self.resolvedTheme.surface(.card))
        CatbirdUIMotion.animate(.instant) {
          cell.contentView.backgroundColor = highlightColor
        } completion: { [weak cell] in
          DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            guard let cell else { return }
            CatbirdUIMotion.animate(.exit) {
              cell.contentView.backgroundColor = .clear
            }
          }
        }
      }
    }
  }
#endif
