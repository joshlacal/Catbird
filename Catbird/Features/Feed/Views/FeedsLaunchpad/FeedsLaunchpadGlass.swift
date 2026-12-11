//
//  FeedsLaunchpadGlass.swift
//  Catbird
//
//  Per-element Liquid Glass for the drawer launchpad routed through Catbird's
//  unified `.catbirdGlass` surface modifier so True Black and Reduce
//  Transparency render opaque elevated / accent surfaces consistently.
//

import SwiftUI

private func resolvedLaunchpadRadius(for cornerRadius: CGFloat) -> Radius {
  Radius.allCases.min { abs($0.value - cornerRadius) < abs($1.value - cornerRadius) } ?? .md
}

#if os(iOS)
struct LaunchpadGlassChip: ViewModifier {
  let radius: Radius
  let isEnabled: Bool

  init(radius: Radius, isEnabled: Bool) {
    self.radius = radius
    self.isEnabled = isEnabled
  }

  init(cornerRadius: CGFloat, isEnabled: Bool) {
    self.radius = resolvedLaunchpadRadius(for: cornerRadius)
    self.isEnabled = isEnabled
  }

  @ViewBuilder
  func body(content: Content) -> some View {
    if isEnabled {
      content.catbirdGlass(.regular, in: radius.shape, interactive: true)
    } else {
      content
    }
  }
}

struct LaunchpadGlassCircle: ViewModifier {
  let isEnabled: Bool

  @ViewBuilder
  func body(content: Content) -> some View {
    if isEnabled {
      content.catbirdGlass(.regular, in: Circle(), interactive: true)
    } else {
      content
    }
  }
}

/// Selection state for launchpad feed cells: the selected cell carries
/// theme-tinted glass with a stable glassEffectID so selection changes morph
/// the glass between cells on iOS 26+, and falls back to opaque `theme.accentChrome`
/// surfaces in True Black or Reduce Transparency modes. The drop-target state
/// shows a theme accent ring + scale with Reduce Motion-aware emphasis animation.
struct LaunchpadSelectionGlass: ViewModifier {
  let isSelected: Bool
  let isDropTarget: Bool
  let radius: Radius
  let namespace: Namespace.ID
  let isEnabled: Bool

  @Environment(\.catbirdTheme) private var theme
  @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

  init(
    isSelected: Bool,
    isDropTarget: Bool,
    radius: Radius,
    namespace: Namespace.ID,
    isEnabled: Bool
  ) {
    self.isSelected = isSelected
    self.isDropTarget = isDropTarget
    self.radius = radius
    self.namespace = namespace
    self.isEnabled = isEnabled
  }

  init(
    isSelected: Bool,
    isDropTarget: Bool,
    cornerRadius: CGFloat,
    namespace: Namespace.ID,
    isEnabled: Bool
  ) {
    self.isSelected = isSelected
    self.isDropTarget = isDropTarget
    self.radius = resolvedLaunchpadRadius(for: cornerRadius)
    self.namespace = namespace
    self.isEnabled = isEnabled
  }

  @ViewBuilder
  func body(content: Content) -> some View {
    if isEnabled {
      selectionSurface(content)
        .overlay {
          if isDropTarget {
            radius.shape
              .strokeBorder(theme.accentChrome, lineWidth: 2)
          }
        }
        .scaleEffect(isDropTarget ? 1.04 : 1.0)
        .catbirdAnimation(.emphasis, value: isDropTarget)
    } else {
      content
    }
  }

  @ViewBuilder
  private func selectionSurface(_ content: Content) -> some View {
    if !isSelected {
      content
    } else if reduceTransparency || theme.isTrueBlack {
      content
        .background {
          radius.shape.fill(theme.accentChrome)
        }
        .overlay {
          if theme.isHighContrast {
            radius.shape.strokeBorder(theme.border(.prominent), lineWidth: 1.5)
          }
        }
    } else {
      #if compiler(>=6.2)
      if #available(iOS 26.0, macOS 26.0, *) {
        content
          .glassEffect(
            .regular.tint(theme.accentChrome).interactive(),
            in: radius.shape
          )
          .glassEffectID("selected-feed", in: namespace)
      } else {
        content.catbirdGlass(.regular, in: radius.shape, interactive: true, tinted: true)
      }
      #else
      content.catbirdGlass(.regular, in: radius.shape, interactive: true, tinted: true)
      #endif
    }
  }
}
#endif

#if !os(iOS)
struct LaunchpadGlassChip: ViewModifier {
  let radius: Radius
  let isEnabled: Bool

  init(radius: Radius, isEnabled: Bool) {
    self.radius = radius
    self.isEnabled = isEnabled
  }

  init(cornerRadius: CGFloat, isEnabled: Bool) {
    self.radius = resolvedLaunchpadRadius(for: cornerRadius)
    self.isEnabled = isEnabled
  }

  func body(content: Content) -> some View { content }
}

struct LaunchpadGlassCircle: ViewModifier {
  let isEnabled: Bool
  func body(content: Content) -> some View { content }
}

struct LaunchpadSelectionGlass: ViewModifier {
  let isSelected: Bool
  let isDropTarget: Bool
  let radius: Radius
  let namespace: Namespace.ID
  let isEnabled: Bool

  init(
    isSelected: Bool,
    isDropTarget: Bool,
    radius: Radius,
    namespace: Namespace.ID,
    isEnabled: Bool
  ) {
    self.isSelected = isSelected
    self.isDropTarget = isDropTarget
    self.radius = radius
    self.namespace = namespace
    self.isEnabled = isEnabled
  }

  init(
    isSelected: Bool,
    isDropTarget: Bool,
    cornerRadius: CGFloat,
    namespace: Namespace.ID,
    isEnabled: Bool
  ) {
    self.isSelected = isSelected
    self.isDropTarget = isDropTarget
    self.radius = resolvedLaunchpadRadius(for: cornerRadius)
    self.namespace = namespace
    self.isEnabled = isEnabled
  }

  func body(content: Content) -> some View { content }
}
#endif
