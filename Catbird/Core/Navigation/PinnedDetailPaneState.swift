//
//  PinnedDetailPaneState.swift
//  Catbird
//
//  Cross-platform state for the 1-tap Pinned Detail Pane (>= 800pt on iPadOS and macOS).
//  Preserves the pinned route stack in memory across Stage Manager / window resizes below 800pt
//  and automatically re-expands when the container widens back to >= 800pt.
//

import CoreGraphics
import Foundation
import Observation
import SwiftUI

@MainActor
@Observable
final class PinnedDetailPaneState {
  /// Minimum container width required to show the pinned detail column beside the primary feed.
  static let minimumSplitWidth: CGFloat = 800

  /// Independent navigation stack owned by the pinned detail column.
  private(set) var pinnedRoutes: [CatbirdRoute] = []

  /// Optional author handle for a pinned thread, used to build a clear docked-pill label
  /// if the window narrows below `minimumSplitWidth`.
  private(set) var pinnedAuthorHandle: String?

  /// Most recently measured container width in points.
  private(set) var containerWidth: CGFloat = 0

  /// Whether the container currently has a regular horizontal size class (always true on macOS).
  private(set) var isRegularHorizontalSizeClass: Bool = true

  var isPinned: Bool {
    !self.pinnedRoutes.isEmpty
  }

  var canSplitForCurrentWidth: Bool {
    self.isRegularHorizontalSizeClass
      && self.containerWidth.isFinite
      && self.containerWidth >= Self.minimumSplitWidth
  }

  // periphery:ignore - MacOSDetailRouter uses this when the window resizes.
  /// True when a detail stack is pinned AND the container is wide enough (>= 800pt) to split.
  var isShowingPinnedSplit: Bool {
    self.isPinned && self.canSplitForCurrentWidth
  }

  // periphery:ignore - MacOSDetailRouter uses this when the window resizes.
  /// True when a pinned stack is preserved in memory while the window is narrowed (< 800pt).
  var isCollapsedBelowThreshold: Bool {
    self.isPinned && !self.canSplitForCurrentWidth
  }

  // periphery:ignore - MacOSDetailRouter uses this when the window resizes.
  var pinnedRootRoute: CatbirdRoute? {
    self.pinnedRoutes.first
  }

  // periphery:ignore - MacOSDetailRouter uses this when the window resizes.
  var pinnedTopRoute: CatbirdRoute? {
    self.pinnedRoutes.last
  }

  // periphery:ignore - MacOSPinnedDetailColumn binds its NavigationStack to this path.
  /// Binding for SwiftUI `NavigationStack` / detail destinations hosted inside the pinned pane.
  ///
  /// The pinned root route renders as the stack's root view, while any routes pushed after it
  /// (`pinnedRoutes.dropFirst()`) live in the SwiftUI `NavigationStack` path.
  var pinnedSubstackPathBinding: Binding<CatbirdNavigationPath> {
    Binding(
      get: {
        guard self.pinnedRoutes.count > 1 else { return CatbirdNavigationPath() }
        return CatbirdNavigationPath(Array(self.pinnedRoutes.dropFirst()))
      },
      set: { newSubstack in
        guard let root = self.pinnedRoutes.first else {
          if !newSubstack.isEmpty {
            self.pinnedRoutes = newSubstack.routes
          }
          return
        }
        let updated = [root] + newSubstack.routes
        if self.pinnedRoutes != updated {
          self.pinnedRoutes = updated
        }
      }
    )
  }

  /// Updates container geometry without discarding pinned routes when width drops below 800pt.
  func updateGeometry(width: CGFloat, isRegularHorizontalSizeClass: Bool = true) {
    let sanitizedWidth = width.isFinite ? max(0, width) : 0
    if abs(self.containerWidth - sanitizedWidth) > 0.5 {
      self.containerWidth = sanitizedWidth
    }
    if self.isRegularHorizontalSizeClass != isRegularHorizontalSizeClass {
      self.isRegularHorizontalSizeClass = isRegularHorizontalSizeClass
    }
  }

  /// Pins an entire existing detail route stack side-by-side.
  func pin(routes: [CatbirdRoute], authorHandle: String? = nil) {
    guard !routes.isEmpty else { return }
    self.pinnedRoutes = routes
    self.pinnedAuthorHandle = authorHandle.map(DockedThreadDescriptor.normalizedHandle)
  }

  /// Opens or replaces the pinned pane with a single root route.
  func pin(route: CatbirdRoute, authorHandle: String? = nil) {
    self.pin(routes: [route], authorHandle: authorHandle)
  }

  /// Synchronizes the full pinned route stack (for example after an interactive pop in the pinned column).
  func setPinnedRoutes(_ routes: [CatbirdRoute]) {
    if routes.isEmpty {
      self.unpin()
    } else if self.pinnedRoutes != routes {
      self.pinnedRoutes = routes
    }
  }

  // periphery:ignore - MacOSPinnedDetailColumn invokes this from the back button.
  /// Pops one destination inside the pinned pane while keeping the pinned root open.
  @discardableResult
  func popPinnedSubstack() -> Bool {
    guard self.pinnedRoutes.count > 1 else { return false }
    self.pinnedRoutes.removeLast()
    return true
  }

  /// Unpins and closes the pinned detail column.
  func unpin() {
    guard !self.pinnedRoutes.isEmpty || self.pinnedAuthorHandle != nil else { return }
    self.pinnedRoutes = []
    self.pinnedAuthorHandle = nil
  }

  // periphery:ignore - MacOSMainView toggles the pinned pane from its toolbar.
  /// Toggles pin state using `currentDetailRoutes` when unpinned.
  /// - Returns: `true` if the pane is now pinned, `false` if unpinned or ineligible.
  @discardableResult
  func togglePin(currentDetailRoutes: [CatbirdRoute], authorHandle: String? = nil) -> Bool {
    if self.isPinned {
      self.unpin()
      return false
    }
    guard self.canSplitForCurrentWidth, !currentDetailRoutes.isEmpty else {
      return false
    }
    self.pin(routes: currentDetailRoutes, authorHandle: authorHandle)
    return true
  }

  /// Resets all pinned state on account switch or scene teardown.
  func clear() {
    self.pinnedRoutes = []
    self.pinnedAuthorHandle = nil
  }
}

#if os(macOS)
  extension EnvironmentValues {
    /// Dismisses the root route of `MacOSPinnedDetailColumn` when docking a thread with an empty substack path.
    @Entry var dismissPinnedDetailRoot: (@MainActor () -> Void)?
  }
#endif
