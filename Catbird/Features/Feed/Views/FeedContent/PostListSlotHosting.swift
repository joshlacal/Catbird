//
//  PostListSlotHosting.swift
//  Catbird
//
//  Observable slot holders for post list header, pinned header, and empty views so
//  UIHostingConfiguration mounts once per dequeue and updates in place.
//

#if os(iOS)
import Observation
import SwiftUI

@MainActor
@Observable
final class PostListSlotState {
  var content: AnyView?
  var environment = EnvironmentValues()
  var appState: AppState?
    var sceneContext: SceneNavigationContext?
    var appStateManager: AppStateManager?

    /// Untracked mirror of `content` so UIKit/representable updates never register
    /// an `@Observable` read dependency on `PostListSlotState` during
    /// `UIViewControllerRepresentable.updateUIViewController`.
    @ObservationIgnored private var _untrackedContent: AnyView?

    var untrackedContent: AnyView? {
      _untrackedContent
    }

  var hasContent: Bool {
      _untrackedContent != nil
  }

  func updateContent(_ newContent: AnyView?) {
      if _untrackedContent == nil, newContent == nil { return }
      _untrackedContent = newContent
    content = newContent
  }

    static func rowEnvironmentDiffers(_ lhs: EnvironmentValues, _ rhs: EnvironmentValues) -> Bool {
      lhs.colorScheme != rhs.colorScheme
        || lhs.catbirdTheme != rhs.catbirdTheme
        || lhs.colorSchemeContrast != rhs.colorSchemeContrast
        || lhs.dynamicTypeSize != rhs.dynamicTypeSize
        || lhs.legibilityWeight != rhs.legibilityWeight
        || lhs.layoutDirection != rhs.layoutDirection
        || lhs.horizontalSizeClass != rhs.horizontalSizeClass
        || lhs.displayScale != rhs.displayScale
        || lhs.catbirdAccessibilityPolicy != rhs.catbirdAccessibilityPolicy
        || lhs.moderationListFilterExemptDID != rhs.moderationListFilterExemptDID
        || lhs.isReadOnlyPostPreview != rhs.isReadOnlyPostPreview
    }

    static func slotEnvironmentDiffers(_ lhs: EnvironmentValues, _ rhs: EnvironmentValues) -> Bool {
      lhs.scenePhase != rhs.scenePhase
        || lhs.verticalSizeClass != rhs.verticalSizeClass
        || lhs.accessibilityReduceMotion != rhs.accessibilityReduceMotion
        || lhs.accessibilityReduceTransparency != rhs.accessibilityReduceTransparency
        || lhs.composerTransitionNamespace != rhs.composerTransitionNamespace
        || lhs.platformAgePresenter !== rhs.platformAgePresenter
    }
}

struct PostListSlotHostView: View {
  let slot: PostListSlotState
  var invalidateHeight: (() -> Void)?

  var body: some View {
      // Keep invalidateFeedRowHeight, sceneContext, and appStateManager inside
      // .environment(\.self, slot.environment) so the base environment copy does not
      // overwrite the per-cell callback or direct UIKit-hosted observable environments.
    let sizedContent = (slot.content ?? AnyView(EmptyView()))
      .environment(\.invalidateFeedRowHeight, invalidateHeight)
        .modifier(
          PostListOptionalShellEnvironmentModifier(
            sceneContext: slot.sceneContext,
            appStateManager: slot.appStateManager
          )
        )
    let accountID = slot.appState?.userDID
    if let appState = slot.appState {
      sizedContent
        .trackingModerationPolicy(of: appState)
        .applyAppStateEnvironment(appState)
        .environment(\.fontManager, appState.fontManager)
        .environment(\.self, slot.environment)
        .id(accountID)
    } else {
      sizedContent
        .environment(\.self, slot.environment)
        .id(accountID)
    }
  }
}

  /// Injects `sceneContext` and `appStateManager` only when non-nil so SwiftUI-hosted
  /// `PostListCollectionRepresentable` callers do not overwrite their inherited environment with `nil`.
  struct PostListOptionalShellEnvironmentModifier: ViewModifier {
    let sceneContext: SceneNavigationContext?
    let appStateManager: AppStateManager?

    func body(content: Content) -> some View {
      content
        .modifier(OptionalObservableEnvironmentModifier(value: sceneContext))
        .modifier(OptionalObservableEnvironmentModifier(value: appStateManager))
    }
  }

  private struct OptionalObservableEnvironmentModifier<Value: AnyObject & Observable>: ViewModifier {
    let value: Value?

    @ViewBuilder
    func body(content: Content) -> some View {
      if let value {
        content.environment(value)
      } else {
        content
      }
    }
  }
#endif
