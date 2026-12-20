import CoreGraphics

/// How far each visible transcript row must travel so a non-animated update
/// reads as motion: every row starts where it was on screen and springs to its
/// new place. Pure arithmetic, shared by the UIKit driver and its tests.
enum ChatRowMotionPlan {
  /// Rows closer than this to their old place do not move.
  static let threshold: CGFloat = 0.5
  /// Extra rise for a new message, on top of the transcript's own travel.
  static let entranceRise: CGFloat = 14

  /// Row motion can only carry a jump to the bottom when at least one row was
  /// on screen both before and after it; otherwise nothing travels and the
  /// transcript would cut, so the caller glides the scroll instead.
  static func canCarryJump<Key: Hashable>(old: some Collection<Key>, new: some Sequence<Key>) -> Bool {
    let before = Set(old)
    guard !before.isEmpty else { return true }
    return new.contains { before.contains($0) }
  }

  /// Start offsets (old screen Y minus new screen Y) for the rows in `order`,
  /// top to bottom. A row that was not on screen before (an appended message,
  /// or a row uncovered by a neighbour shrinking) travels with the nearest row
  /// above it that was, or below it when none above was, so a new message
  /// rises with the transcript it pushes. Rows that do not need to move are
  /// left out.
  static func offsets<Key: Hashable>(
    order: [Key],
    old: [Key: CGFloat],
    new: [Key: CGFloat]
  ) -> [Key: CGFloat] {
    var known: [CGFloat?] = order.map { key in
      guard let before = old[key], let after = new[key] else { return nil }
      return before - after
    }
    var lastAbove: CGFloat?
    var inherited: [Int: CGFloat] = [:]
    for index in known.indices {
      if let value = known[index] {
        lastAbove = value
      } else if let lastAbove {
        inherited[index] = lastAbove
      }
    }
    var nextBelow: CGFloat?
    for index in known.indices.reversed() {
      if let value = known[index] {
        nextBelow = value
      } else if inherited[index] == nil, let nextBelow {
        inherited[index] = nextBelow
      }
    }
    for (index, value) in inherited { known[index] = value }

    var result: [Key: CGFloat] = [:]
    for (index, key) in order.enumerated() {
      guard let offset = known[index], abs(offset) > threshold else { continue }
      result[key] = offset
    }
    return result
  }
}

#if os(iOS)
import UIKit

/// Drives `ChatRowMotionPlan` on a live collection view. Capture before a
/// non-animated change, then `animate` once the final layout and offset are in
/// place: each visible row's content view is moved back to where it was and
/// springs home. Reduce Motion cross-fades the old picture away instead.
@MainActor
struct ChatTranscriptRowMotion<Item: Hashable> {
  /// Screen Y of each visible row, including any travel still in flight.
  let positions: [Item: CGFloat]
  /// The transcript as it looked, kept only under Reduce Motion.
  let crossfadeSnapshot: UIView?

  static func capture(
    in collectionView: UICollectionView,
    itemAt: (IndexPath) -> Item?
  ) -> Self {
    let offsetY = collectionView.layer.presentation()?.bounds.origin.y ?? collectionView.contentOffset.y
    var positions: [Item: CGFloat] = [:]
    for cell in collectionView.visibleCells {
      guard let indexPath = collectionView.indexPath(for: cell), let item = itemAt(indexPath) else { continue }
      let travel = cell.contentView.layer.presentation()?.affineTransform().ty ?? cell.contentView.transform.ty
      positions[item] = cell.frame.minY - offsetY + travel
    }
    // No cross-fade picture while the person is scrolling: a still image of
    // the old position laid over moving rows reads as a ghost.
    let isScrolling = collectionView.isTracking || collectionView.isDragging || collectionView.isDecelerating
    let snapshot = CatbirdUIMotion.isReduceMotionEnabled && collectionView.window != nil && !isScrolling
      ? collectionView.snapshotView(afterScreenUpdates: false)
      : nil
    return Self(positions: positions, crossfadeSnapshot: snapshot)
  }

  /// Whether any row captured here is still on screen.
  func sharesVisibleRow(in collectionView: UICollectionView, itemAt: (IndexPath) -> Item?) -> Bool {
    ChatRowMotionPlan.canCarryJump(
      old: positions.keys,
      new: collectionView.indexPathsForVisibleItems.compactMap(itemAt)
    )
  }

  /// `entering` rows appeared in this update (new messages): they fade in
  /// while they travel, rising a little when there is nothing to travel with.
  func animate(
    in collectionView: UICollectionView,
    entering: Set<Item> = [],
    itemAt: (IndexPath) -> Item?
  ) {
    guard collectionView.window != nil, UIView.areAnimationsEnabled else { return }
    if let crossfadeSnapshot {
      crossfade(crossfadeSnapshot, over: collectionView)
      return
    }
    let offsetY = collectionView.contentOffset.y
    let rows: [(item: Item, cell: UICollectionViewCell, y: CGFloat)] = collectionView.visibleCells
      .compactMap { cell in
        guard let indexPath = collectionView.indexPath(for: cell), let item = itemAt(indexPath) else { return nil }
        return (item, cell, cell.frame.minY - offsetY)
      }
      .sorted { $0.y < $1.y }
    let offsets = ChatRowMotionPlan.offsets(
      order: rows.map(\.item),
      old: positions,
      new: Dictionary(rows.map { ($0.item, $0.y) }, uniquingKeysWith: { first, _ in first })
    )
    let moving = rows.filter { offsets[$0.item] != nil || entering.contains($0.item) }
    guard !moving.isEmpty else { return }
    for row in moving {
      let content = row.cell.contentView
      // Restart from what is on screen now: an in-flight travel or fade is
      // folded into the new start rather than stacked on top of it.
      let opacity = content.layer.presentation()?.opacity ?? Float(content.alpha)
      content.layer.removeAllAnimations()
      let isEntering = entering.contains(row.item)
      let rise = isEntering ? ChatRowMotionPlan.entranceRise : 0
      content.alpha = isEntering ? 0 : CGFloat(opacity)
      content.transform = CGAffineTransform(translationX: 0, y: (offsets[row.item] ?? 0) + rise)
    }
    CatbirdUIMotion.animate(timing: CatbirdUIMotion.transcriptTiming(reduceMotion: false)) {
      for row in moving {
        row.cell.contentView.transform = .identity
        row.cell.contentView.alpha = 1
      }
    }
  }

  private func crossfade(_ snapshot: UIView, over collectionView: UICollectionView) {
    guard let container = collectionView.superview else { return }
    snapshot.frame = collectionView.frame
    snapshot.isUserInteractionEnabled = false
    container.insertSubview(snapshot, aboveSubview: collectionView)
    CatbirdUIMotion.animate(
      timing: CatbirdUIMotion.transcriptTiming(reduceMotion: true),
      changes: { snapshot.alpha = 0 },
      completion: { snapshot.removeFromSuperview() }
    )
  }
}
#endif
