#if os(iOS)
import UIKit

// MARK: - Read State

extension ChatCollectionViewController {
  func makeReadTracker() -> ChatTranscriptReadTracker {
    let dataSource = self.dataSource
    return ChatTranscriptReadTracker(
      setEligible: { eligible in dataSource.setTranscriptReadEligible(eligible) },
      markRead: { Task { @MainActor in await dataSource.markTranscriptRead() } }
    )
  }

  /// The transcript shows its newest row: measured from the current geometry
  /// rather than the last scroll callback, so a snapshot that just landed counts.
  private var showsNewestRow: Bool {
    guard isViewLoaded, let collectionView, hasPerformedInitialScroll,
          !dataSource.messages.isEmpty else { return false }
    let visibleBottom =
      collectionView.contentOffset.y +
      collectionView.bounds.height -
      collectionView.adjustedContentInset.bottom
    return visibleBottom >= collectionView.contentSize.height - bottomLockThreshold
  }

  /// Re-checks the read condition (on screen, at the bottom, scene active).
  func refreshReadState() {
    readTracker.attach(to: view.window?.windowScene)
    readTracker.update(isOnScreen: isTranscriptOnScreen, isAtBottom: showsNewestRow)
  }

  /// After each snapshot: re-check the condition, then report a new message
  /// from someone else so it is read if the transcript is already at the bottom.
  func readStateAfterSnapshot() {
    refreshReadState()
    guard let newest = dataSource.messages.last else { return }
    defer { lastNewestMessageID = newest.id }
    guard let previous = lastNewestMessageID, previous != newest.id, !newest.isFromCurrentUser else {
      return
    }
    readTracker.incomingMessageArrived()
  }
}
#endif
