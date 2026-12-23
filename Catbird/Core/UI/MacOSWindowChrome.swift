//
//  MacOSWindowChrome.swift
//  Catbird
//
//  Cross-platform menu/hover/window helpers for native macOS polish.
//  On iOS, platform-scoped helpers compile to zero-overhead pass-throughs.
//

import SwiftUI
#if os(macOS)
import AppKit
#endif

// MARK: - Cross-Platform Borderless Icon Menu

/// Removes the default macOS bordered NSPopUpButton bezel and chevron from icon-only `Menu`
/// triggers (e.g. post options ellipsis, repost menu, share menu) without affecting iOS.
private struct PlatformBorderlessIconMenuModifier: ViewModifier {
  @Environment(\.catbirdTheme) private var theme
  let tone: CatbirdSemanticTone

  func body(content: Content) -> some View {
    #if os(macOS)
      // The borderless AppKit pop-up otherwise shrinks each menu to its symbol.
      content
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .tint(theme.semantic(tone))
        .fixedSize()
    #else
      content
    #endif
  }
}

extension View {
  /// Give the post and the thread's anchor the same accessible options control.
  func postOptionsMenuLabel() -> some View {
    catbirdMinHitTarget()
      .accessibilityLabel("Post Options")
      .accessibilityAddTraits(.isButton)
  }

  /// Use the full SwiftUI label for icon menu hit testing without a dropdown chevron.
  /// Defaults to `.neutral` semantic tint on macOS so borderless menu labels do not inherit
  /// the window accent color on secondary post action icons.
  func platformBorderlessIconMenu(tone: CatbirdSemanticTone = .neutral) -> some View {
    modifier(PlatformBorderlessIconMenuModifier(tone: tone))
  }

  /// Hides the default opaque AppKit scroll background on macOS text editors so they blend
  /// cleanly with Light, Dim, and True Black surfaces. Pass-through on iOS.
  func platformClearScrollBackground() -> some View {
    modifier(PlatformClearScrollBackgroundModifier())
  }
}

private struct PlatformClearScrollBackgroundModifier: ViewModifier {
  func body(content: Content) -> some View {
    #if os(macOS)
    content.scrollContentBackground(.hidden)
    #else
    content
    #endif
  }
}

// MARK: - macOS-Only Window & Hover Chrome

#if os(macOS)
/// Subtle pointer-hover surface fill and cursor feedback for interactive macOS rows and cards.
private struct MacOSHoverSurfaceModifier: ViewModifier {
  @Environment(\.catbirdTheme) private var theme
  @State private var isHovering = false
  let radius: Radius
  let isSelected: Bool

  func body(content: Content) -> some View {
    content
      .background {
        if isHovering && !isSelected {
          radius.shape
            .fill(theme.surface(.elevated).opacity(theme.isTrueBlack ? 1 : 0.72))
        }
      }
      .catbirdAnimation(MotionIntent.instant, value: isHovering)
      .onHover { hovering in
        isHovering = hovering
      }
  }
}

/// Synchronizes the hosting `NSWindow` background color with `CatbirdThemeColors.surface(.canvas)`
/// so window overscroll, resizing, and split-view seams match Light, Dim, and True Black themes.
private struct MacOSWindowSurfaceSync: NSViewRepresentable {
  let backgroundColor: NSColor

  func makeNSView(context: Context) -> MacOSWindowSurfaceProbeView {
    let view = MacOSWindowSurfaceProbeView()
    view.desiredBackgroundColor = backgroundColor
    return view
  }

  func updateNSView(_ nsView: MacOSWindowSurfaceProbeView, context: Context) {
    nsView.desiredBackgroundColor = backgroundColor
    nsView.applyToWindowIfNeeded()
  }

  final class MacOSWindowSurfaceProbeView: NSView {
    var desiredBackgroundColor: NSColor = .windowBackgroundColor

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      applyToWindowIfNeeded()
    }

    func applyToWindowIfNeeded() {
      guard let window else { return }
      if window.backgroundColor != desiredBackgroundColor {
        window.backgroundColor = desiredBackgroundColor
      }
    }
  }
}

private struct MacOSThemedWindowSurfaceModifier: ViewModifier {
  @Environment(\.catbirdTheme) private var theme

  func body(content: Content) -> some View {
    content.background {
      MacOSWindowSurfaceSync(backgroundColor: NSColor(theme.surface(.canvas)))
        .frame(width: 0, height: 0)
        .accessibilityHidden(true)
    }
  }
}

extension View {
  /// Adds a crisp macOS hover highlight surface honoring `CatbirdTheme` and Reduce Motion.
  func macOSHoverSurface(radius: Radius = .md, isSelected: Bool = false) -> some View {
    modifier(MacOSHoverSurfaceModifier(radius: radius, isSelected: isSelected))
  }

  /// Keeps the hosting macOS `NSWindow` background color aligned with the active Catbird theme canvas.
  func macOSThemedWindowSurface() -> some View {
    modifier(MacOSThemedWindowSurfaceModifier())
  }
}

extension Optional where Wrapped == String {
  /// Returns the trimmed string when non-empty, or `nil` for `nil`/blank values
  /// (common for Bluesky `displayName: ""` fields so callers cleanly fall back to handles).
  var macOSNonEmpty: String? {
    guard let trimmed = self?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
      return nil
    }
    return trimmed
  }
}
#endif

extension View {
  /// UIKit feed controllers own their insets. The Mac detail pane needs its
  /// safe area so the timeline, thread and reply bar stay beside the sidebar.
  @ViewBuilder
  func platformFeedDestination() -> some View {
    #if os(iOS)
      ignoresSafeArea()
    #else
      self
    #endif
  }

  @ViewBuilder
  func macOSFeedColumn(inset: CGFloat = 0) -> some View {
    #if os(macOS)
      padding(.horizontal, inset).catbirdMeasure(.feed)
    #else
      self
    #endif
  }

  /// Keep icon menus as full-size toolbar buttons on Mac. A native pop-up button
  /// sizes its hit area to the glyph, regardless of the label's content shape.
  @ViewBuilder
  func platformToolbarMenu() -> some View {
    #if os(macOS)
      menuStyle(.button)
    #else
      self
    #endif
  }

  @ViewBuilder
  func platformToolbarHitTarget() -> some View {
    #if os(macOS)
      frame(minWidth: ControlHeight.minHitTarget, minHeight: ControlHeight.minHitTarget)
        .contentShape(Rectangle())
    #else
      self
    #endif
  }
}
