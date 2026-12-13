//
//  CatbirdAccessibilityModifiers.swift
//  Catbird
//
//  Reusable CatbirdKit SwiftUI modifiers for VoiceOver container actions,
//  leaf card buttons, and 44x44pt ControlHeight.minHitTarget hit bounds.
//

import SwiftUI

// MARK: - Localized Accessibility Copy

/// Centralized localized accessibility strings shared across feed and chat surfaces.
enum CatbirdAccessibilityCopy {
  static var openPost: String {
    String(
      localized: "Open post",
      comment: "VoiceOver action to open a post thread"
    )
  }

  static var openQuotedPost: String {
    String(
      localized: "Open quoted post",
      comment: "VoiceOver action to open a quoted post"
    )
  }

  static var openFeedHint: String {
    String(
      localized: "Opens this feed",
      comment: "VoiceOver hint for an embedded feed card"
    )
  }

  static var openListHint: String {
    String(
      localized: "Opens this list",
      comment: "VoiceOver hint for an embedded list card"
    )
  }

  static var hiddenImageState: String {
    String(
      localized: "Hidden",
      comment: "VoiceOver value announcing a blurred content-warning gallery image"
    )
  }

  static var visibleImageState: String {
    String(
      localized: "Visible",
      comment: "VoiceOver value announcing a revealed content-warning gallery image"
    )
  }

  static var revealHiddenImageHint: String {
    String(
      localized: "Double tap to reveal hidden image",
      comment: "VoiceOver hint for a blurred gallery image"
    )
  }

  static var openImageFullscreenHint: String {
    String(
      localized: "Double tap to view image fullscreen",
      comment: "VoiceOver hint for a visible gallery image"
    )
  }

  static var revealImageAction: String {
    String(
      localized: "Reveal image",
      comment: "VoiceOver action to reveal a blurred gallery image"
    )
  }

  static var hideImageAction: String {
    String(
      localized: "Hide image",
      comment: "VoiceOver action to re-blur a revealed gallery image"
    )
  }

  static var openFullscreenAction: String {
    String(
      localized: "View fullscreen",
      comment: "VoiceOver action to open a gallery image fullscreen"
    )
  }

  static var moreReactions: String {
    String(
      localized: "More reactions",
      comment: "Accessibility label for the chat quick reaction plus button"
    )
  }
}

// MARK: - View Modifiers

extension View {
  /// Exposes tap navigation and an explicit VoiceOver custom action on a composite container
  /// (such as a feed post row or full-style quoted post) without wrapping nested interactive
  /// controls inside a SwiftUI `Button`.
  ///
  /// When `isEnabled` is `false` (for example in read-only previews), neither the tap gesture
  /// nor the VoiceOver action is attached.
  func catbirdAccessibleContainerAction(
    _ actionName: String,
    isEnabled: Bool = true,
    action: @escaping () -> Void
  ) -> some View {
    modifier(
      CatbirdAccessibleContainerActionModifier(
        actionName: actionName,
        isEnabled: isEnabled,
        action: action
      )
    )
  }

  /// Marks a leaf card without nested interactive controls as an accessible button with
  /// combined children, optional hint, tap gesture, and default VoiceOver activation.
  ///
  /// When `isEnabled` is `false` (for example in read-only previews), children are still
  /// combined for reading, while button traits, hints, and tap/activation actions are omitted.
  func catbirdAccessibleCardButton(
    hint: String? = nil,
    isEnabled: Bool = true,
    action: @escaping () -> Void
  ) -> some View {
    modifier(
      CatbirdAccessibleCardButtonModifier(
        hint: hint,
        isEnabled: isEnabled,
        action: action
      )
    )
  }

  /// Ensures an interactive control's hit-test layout box meets at least
  /// `ControlHeight.minHitTarget` (44x44pt) while allowing compact visual styling inside.
  func catbirdMinHitTarget(
    minWidth: CGFloat = ControlHeight.minHitTarget,
    minHeight: CGFloat = ControlHeight.minHitTarget,
    alignment: Alignment = .center
  ) -> some View {
    let resolved = CatbirdMinHitTargetModifier.resolvedSize(
      minWidth: minWidth,
      minHeight: minHeight
    )
    return modifier(
      CatbirdMinHitTargetModifier(
        minWidth: resolved.width,
        minHeight: resolved.height,
        alignment: alignment
      )
    )
  }
}

// MARK: - Modifier Implementations

struct CatbirdAccessibleContainerActionModifier: ViewModifier {
  let actionName: String
  let isEnabled: Bool
  let action: () -> Void

  @ViewBuilder
  func body(content: Content) -> some View {
    if isEnabled {
      content
        .contentShape(Rectangle())
        .onTapGesture(perform: action)
        .accessibilityAction(named: Text(actionName), action)
    } else {
      content
    }
  }
}

struct CatbirdAccessibleCardButtonModifier: ViewModifier {
  let hint: String?
  let isEnabled: Bool
  let action: () -> Void

  @ViewBuilder
  func body(content: Content) -> some View {
    if isEnabled {
      if let hint, !hint.isEmpty {
        content
          .contentShape(Rectangle())
          .onTapGesture(perform: action)
          .accessibilityElement(children: .combine)
          .accessibilityAddTraits(.isButton)
          .accessibilityHint(Text(hint))
          .accessibilityAction(perform: action)
      } else {
        content
          .contentShape(Rectangle())
          .onTapGesture(perform: action)
          .accessibilityElement(children: .combine)
          .accessibilityAddTraits(.isButton)
          .accessibilityAction(perform: action)
      }
    } else {
      content
        .accessibilityElement(children: .combine)
    }
  }
}

struct CatbirdMinHitTargetModifier: ViewModifier {
  let minWidth: CGFloat
  let minHeight: CGFloat
  let alignment: Alignment

  /// Clamps requested minimum dimensions so hit targets never drop below `ControlHeight.minHitTarget`.
  static func resolvedSize(minWidth: CGFloat, minHeight: CGFloat) -> CGSize {
    CGSize(
      width: max(minWidth, ControlHeight.minHitTarget),
      height: max(minHeight, ControlHeight.minHitTarget)
    )
  }

  func body(content: Content) -> some View {
    content
      .frame(minWidth: minWidth, minHeight: minHeight, alignment: alignment)
      .contentShape(Rectangle())
  }
}
