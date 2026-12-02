//
//  ResponsiveContentView.swift
//  Catbird
//
//  Created by Claude Code on 1/26/25.
//

import SwiftUI

// MARK: - Responsive Content Container

/// A responsive container that adapts content width based on typography measure, font settings,
/// and horizontal size class. Provides optimal reading width on iPad and macOS while maintaining
/// full width in compact iOS layouts.
struct ResponsiveContentView<Content: View>: View {
  private let content: Content
  private let role: MeasureRole
  private let maxWidth: CGFloat?
  private let alignment: HorizontalAlignment

  init(
    role: MeasureRole = .feed,
    maxWidth: CGFloat? = nil,
    alignment: HorizontalAlignment = .center,
    @ViewBuilder content: () -> Content
  ) {
    self.content = content()
    self.role = role
    self.maxWidth = maxWidth
    self.alignment = alignment
  }

  var body: some View {
    if let maxWidth {
      let frameAlignment = Alignment(horizontal: alignment, vertical: .center)
      content
        .frame(maxWidth: maxWidth, alignment: frameAlignment)
        .frame(maxWidth: .infinity, alignment: frameAlignment)
    } else {
      content.catbirdMeasure(role, alignment: alignment)
    }
  }
}

// MARK: - Responsive Grid Configuration

struct ResponsiveGridConfig {
  let columns: Int
  let spacing: CGFloat
  let itemAspectRatio: CGFloat?
  
  static func feedGrid(for screenWidth: CGFloat) -> ResponsiveGridConfig {
    switch screenWidth {
    case ..<320:
      return ResponsiveGridConfig(columns: 2, spacing: 12, itemAspectRatio: 1.0)
    case ..<375:
      return ResponsiveGridConfig(columns: 3, spacing: 14, itemAspectRatio: 1.0)
    case ..<768:
      return ResponsiveGridConfig(columns: 4, spacing: 16, itemAspectRatio: 1.0)
    case ..<1024:
      return ResponsiveGridConfig(columns: 5, spacing: 18, itemAspectRatio: 1.0)
    default:
      return ResponsiveGridConfig(columns: 6, spacing: 20, itemAspectRatio: 1.0)
    }
  }
  
  static func settingsGrid(for screenWidth: CGFloat) -> ResponsiveGridConfig {
    switch screenWidth {
    case ..<768:
      return ResponsiveGridConfig(columns: 1, spacing: 16, itemAspectRatio: nil)
    case ..<1024:
      return ResponsiveGridConfig(columns: 2, spacing: 20, itemAspectRatio: nil)
    default:
      return ResponsiveGridConfig(columns: 3, spacing: 24, itemAspectRatio: nil)
    }
  }
}

// MARK: - View Modifiers

extension View {
  /// Applies responsive content width constraints.
  func responsiveContentWidth(
    maxWidth: CGFloat? = nil,
    alignment: HorizontalAlignment = .center
  ) -> some View {
    ResponsiveContentView(maxWidth: maxWidth, alignment: alignment) {
      self
    }
  }

  /// Applies wider horizontal padding when the scene has regular width.
  func responsivePadding() -> some View {
    modifier(SizeClassHorizontalPadding(regular: Space.xxl, compact: Space.lg))
  }

  /// Applies font-relative `MeasureRole.feed` constraints for main content areas.
  func mainContentFrame() -> some View {
    catbirdMeasure(.feed)
  }
}

// MARK: - Responsive Adaptive Grid

struct ResponsiveAdaptiveGrid<Content: View>: View {
  private let config: ResponsiveGridConfig
  private let content: Content

  init(config: ResponsiveGridConfig, @ViewBuilder content: () -> Content) {
    self.config = config
    self.content = content()
  }

  var body: some View {
    LazyVGrid(
      columns: Array(repeating: GridItem(.flexible(), spacing: config.spacing), count: config.columns),
      spacing: config.spacing
    ) {
      content
    }
  }
}

// MARK: - Additional Modifiers for Common Cases

extension View {
  /// Applies font-relative `MeasureRole.wide` layout for multi-card and product surfaces.
  func responsiveAppContent() -> some View {
    catbirdMeasure(.wide)
  }

  /// Applies font-relative `MeasureRole.prose` layout for reading content without an avatar gutter.
  func responsiveReadingContent() -> some View {
    catbirdMeasure(.prose)
  }

  /// Applies font-relative `MeasureRole.form` layout for compact gates, settings, and forms.
  func responsiveFormContent() -> some View {
    catbirdMeasure(.form)
  }
}

// MARK: - Size Class Modifiers

private struct SizeClassHorizontalPadding: ViewModifier {
  #if !os(macOS)
  @Environment(\.horizontalSizeClass) private var horizontalSizeClass
  #endif
  let regular: CGFloat
  let compact: CGFloat

  private var resolvedPadding: CGFloat {
    #if os(macOS)
    return regular
    #else
    return horizontalSizeClass == .regular ? regular : compact
    #endif
  }

  func body(content: Content) -> some View {
    content.padding(.horizontal, resolvedPadding)
  }
}

// MARK: - Preview

#Preview("Responsive Content") {
  VStack(spacing: Space.xl) {
    Text(verbatim: "Feed Measure")
      .appFont(AppTextRole.body)
      .padding(Space.lg)
      .catbirdCard(.panel)
      .mainContentFrame()

    Text(verbatim: "Prose Measure")
      .appFont(AppTextRole.body)
      .padding(Space.lg)
      .catbirdCard(.panel)
      .responsiveReadingContent()

    Text(verbatim: "Form Measure")
      .appFont(AppTextRole.body)
      .padding(Space.lg)
      .catbirdCard(.panel)
      .responsiveFormContent()

    Text(verbatim: "Wide Measure")
      .appFont(AppTextRole.body)
      .padding(Space.lg)
      .catbirdCard(.panel)
      .responsiveAppContent()
  }
  .padding(Space.lg)
}
