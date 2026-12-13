//
//  FeedsLaunchpadGlass.swift
//  Catbird
//
//  Per-element Liquid Glass for the drawer launchpad routed through
//  `.catbirdGlass` and `catbirdTheme` so True Black and Reduce Transparency
//  render crisp opaque elevated surfaces while iOS 26+ Light/Dark renders
//  unified interactive Liquid Glass.
//

import SwiftUI

private func resolveLaunchpadRadius(_ value: CGFloat) -> Radius {
  Radius.allCases.min(by: { abs($0.value - value) < abs($1.value - value) }) ?? .md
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
    self.init(radius: resolveLaunchpadRadius(cornerRadius), isEnabled: isEnabled)
  }

  func body(content: Content) -> some View {
    if isEnabled {
      content
        .catbirdGlass(.regular, in: radius.shape, interactive: true)
        .catbirdElevation(.raised)
    } else {
      content
    }
  }
}

struct LaunchpadGlassCircle: ViewModifier {
  let isEnabled: Bool

  func body(content: Content) -> some View {
    if isEnabled {
      content
        .catbirdGlass(.regular, in: Circle(), interactive: true)
        .catbirdElevation(.raised)
    } else {
      content
    }
  }
}

/// Selection state for launchpad feed cells: the selected cell is lit rather than
/// filled. It carries clear glass with a stable `glassEffectID` (so selection
/// morphs between cells on iOS 26+), an accent rim and an accent glow; in True
/// Black or Reduce Transparency the glass becomes an opaque elevated surface.
/// The drop-target state shows a themed accent ring + scale with Reduce Motion support.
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
    self.init(
      isSelected: isSelected,
      isDropTarget: isDropTarget,
      radius: resolveLaunchpadRadius(cornerRadius),
      namespace: namespace,
      isEnabled: isEnabled
    )
  }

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
    if isSelected {
      selectedSurface(content)
        .overlay {
          radius.shape.strokeBorder(
            theme.accentChrome,
            lineWidth: theme.isHighContrast ? 2 : 1.5
          )
        }
        .catbirdGlow()
    } else {
      content
    }
  }

  @ViewBuilder
  private func selectedSurface(_ content: Content) -> some View {
    if reduceTransparency || theme.isTrueBlack {
      content.background {
        radius.shape.fill(theme.surface(.elevated))
      }
    } else {
      #if compiler(>=6.2)
      if #available(iOS 26.0, *) {
        content
          .glassEffect(.regular.interactive(), in: radius.shape)
          .glassEffectID("selected-feed", in: namespace)
      } else {
        content.catbirdGlass(.regular, in: radius.shape, interactive: true)
      }
      #else
      content.catbirdGlass(.regular, in: radius.shape, interactive: true)
      #endif
    }
  }
}

#else

struct LaunchpadGlassChip: ViewModifier {
  let radius: Radius
  let isEnabled: Bool

  init(radius: Radius, isEnabled: Bool) {
    self.radius = radius
    self.isEnabled = isEnabled
  }

  init(cornerRadius: CGFloat, isEnabled: Bool) {
    self.init(radius: resolveLaunchpadRadius(cornerRadius), isEnabled: isEnabled)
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
    self.init(
      isSelected: isSelected,
      isDropTarget: isDropTarget,
      radius: resolveLaunchpadRadius(cornerRadius),
      namespace: namespace,
      isEnabled: isEnabled
    )
  }

  func body(content: Content) -> some View { content }
}

#endif
