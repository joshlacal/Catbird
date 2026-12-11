import SwiftUI
import UniformTypeIdentifiers
#if os(iOS)
import UIKit
#endif

@MainActor
struct FeedDropDelegate: DropDelegate {
  let item: String
  let items: [String]
  let category: String
  let viewModel: FeedsStartPageViewModel
  @Binding var draggedItem: String?
  @Binding var isDragging: Bool
  @Binding var draggedItemCategory: String?
  @Binding var dropTargetItem: String?
  let resetDragState: () -> Void
  let appSettings: AppSettings

  func dropEntered(info: DropInfo) {
    guard draggedItem != nil, draggedItem != item else { return }
    Motion.withAnimation(Motion.enter, reduceMotion: appSettings.effectiveReduceMotion) {
      dropTargetItem = item
    }
    PlatformHaptics.customImpact(intensity: 0.7)
  }

  func performDrop(info: DropInfo) -> Bool {
    defer {
      Motion.withAnimation(Motion.enter, reduceMotion: appSettings.effectiveReduceMotion) {
        resetDragState()
      }
    }
    guard let currentDraggedItem = draggedItem,
          let currentDraggedCategory = draggedItemCategory
    else {
      return false
    }

    let fromItem = currentDraggedItem
    let toItem = item
    let fromCategory = currentDraggedCategory
    let toCategory = category

    PlatformHaptics.customImpact(intensity: 1.0)

    // Then do the database operations async
    Task {
      if fromCategory == toCategory {
        if fromCategory == "pinned" {
          await viewModel.reorderPinnedFeed(from: fromItem, to: toItem)
        } else {
          await viewModel.reorderSavedFeed(from: fromItem, to: toItem)
        }
      } else {
        await viewModel.togglePinStatus(for: fromItem)
      }
      // Cache update and state invalidation are handled by the individual methods above
    }

    return true
  }

  func dropExited(info: DropInfo) {
    if dropTargetItem == item {
      Motion.withAnimation(Motion.enter, reduceMotion: appSettings.effectiveReduceMotion) {
        dropTargetItem = nil
      }
    }
  }

  func dropUpdated(info: DropInfo) -> DropProposal? {
    return DropProposal(operation: .move)
  }

  func validateDrop(info: DropInfo) -> Bool {
    return draggedItem != nil && draggedItem != item
  }
}
