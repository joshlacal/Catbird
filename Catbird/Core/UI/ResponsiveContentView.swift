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

// MARK: - View Modifiers

extension View {
  /// Applies font-relative `MeasureRole.feed` constraints for main content areas.
  func mainContentFrame() -> some View {
    catbirdMeasure(.feed)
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

    ResponsiveContentView {
      Text(verbatim: "Responsive Container")
        .appFont(AppTextRole.body)
        .padding(Space.lg)
        .catbirdCard(.panel)
    }
  }
  .padding(Space.lg)
}
