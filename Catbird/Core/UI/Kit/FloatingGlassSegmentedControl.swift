//
//  FloatingGlassSegmentedControl.swift
//  Catbird
//
//  Single-layer SwiftUI Liquid Glass capsule segmented control (WWDC25 219 & 323).
//  Replaces the nested UIKit UISegmentedControl inside UIGlassEffect so the selected
//  indicator renders as a concentric inset vibrant pill instead of an opaque white thumb.
//

import SwiftUI

/// Pure SwiftUI floating Liquid Glass capsule tab switcher.
///
/// Design notes (WWDC25 219 & 323):
/// - Renders a single `.catbirdGlass(.regular, in: Radius.capsule, interactive: true)` outer bar
///   with no nested glass-on-glass `UISegmentedControl`.
/// - Insets the sliding selection pill by `Space.xs` (4pt) inside the `ControlHeight.minHitTarget`
///   (44pt) outer capsule, producing a 36pt concentric inner pill while keeping every segment's
///   interactive hit target at `>= 44pt`.
/// - Fills the selected pill with vibrant hierarchical `.fill.tertiary` on translucent Liquid Glass
///   so it adapts automatically across Light and Dim backgrounds, falling back to opaque
///   `catbirdTheme.surface(.card)` with a subtle hairline in True Black and Reduce Transparency modes.
@available(iOS 26.0, macOS 26.0, *)
struct FloatingGlassSegmentedControl<SelectionValue: Hashable>: View {
  struct Segment: Equatable, Identifiable {
    let value: SelectionValue
    let title: String

    var id: SelectionValue { value }
  }

  /// Inset between the outer glass rim and the sliding selection pill (`4pt`).
  static var pillInset: CGFloat { Space.xs }
  /// Minimum outer capsule height (`44pt`).
  static var barMinHeight: CGFloat { ControlHeight.minHitTarget }
  /// Concentric inner pill height (`44pt - 2 * 4pt = 36pt`).
  static var innerPillMinHeight: CGFloat { barMinHeight - (pillInset * 2) }

  /// Returns `true` when the selected pill must use the opaque surface fallback
  /// (True Black OLED mode or Reduce Transparency).
  static func usesOpaqueSelectionFallback(
    isTrueBlack: Bool,
    reduceTransparency: Bool
  ) -> Bool {
    isTrueBlack || reduceTransparency
  }

  let segments: [Segment]
  @Binding var selection: SelectionValue
  var accessibilityIdentifier: String?
  var accessibilityLabel: String?

  @Environment(\.catbirdTheme) private var catbirdTheme
  @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
  @Namespace private var selectionNamespace

  private var usesOpaqueFallback: Bool {
    Self.usesOpaqueSelectionFallback(
      isTrueBlack: catbirdTheme.isTrueBlack,
      reduceTransparency: reduceTransparency
    )
  }

  var body: some View {
    HStack(spacing: 0) {
      ForEach(segments) { segment in
        segmentButton(for: segment)
      }
    }
    .padding(.horizontal, Self.pillInset)
    .frame(minHeight: Self.barMinHeight)
    .catbirdGlass(.regular, in: Radius.capsule, interactive: true)
    .catbirdAnimation(Motion.enter, value: selection)
    .accessibilityElement(children: .contain)
    .modifier(
      SegmentedControlAccessibilityModifier(
        identifier: accessibilityIdentifier,
        label: accessibilityLabel
      )
    )
  }

  @ViewBuilder
  private func segmentButton(for segment: Segment) -> some View {
    let isSelected = segment.value == selection

    Button {
      select(segment.value)
    } label: {
      Text(segment.title)
        .appFont(
          isSelected
            ? AppTextRole.subheadline.weight(.semibold)
            : AppTextRole.subheadline.weight(.medium)
        )
        .foregroundStyle(isSelected ? catbirdTheme.text(.primary) : catbirdTheme.text(.secondary))
        .lineLimit(1)
        .minimumScaleFactor(0.85)
        .padding(.horizontal, Space.sm)
        .frame(maxWidth: .infinity, minHeight: Self.innerPillMinHeight)
        .background {
          if isSelected {
            selectionPill
              .matchedGeometryEffect(id: Self.selectionMatchID, in: selectionNamespace)
          }
        }
        .padding(.vertical, Self.pillInset)
        .frame(minHeight: Self.barMinHeight)
        .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
  }

  @ViewBuilder
  private var selectionPill: some View {
    if usesOpaqueFallback {
      Radius.capsule
        .fill(catbirdTheme.surface(.card))
        .overlay {
          Radius.capsule
            .strokeBorder(catbirdTheme.border(.subtle), lineWidth: 1)
        }
    } else {
      Radius.capsule
        .fill(.fill.tertiary)
    }
  }

  private func select(_ value: SelectionValue) {
    guard selection != value else { return }
    #if os(iOS)
    PlatformHaptics.selection()
    #endif
    selection = value
  }

  private static var selectionMatchID: String { "floatingGlassSegmentedSelectionPill" }
}

private struct SegmentedControlAccessibilityModifier: ViewModifier {
  let identifier: String?
  let label: String?

  @ViewBuilder
  func body(content: Content) -> some View {
    switch (identifier, label) {
    case let (id?, lbl?):
      content
        .accessibilityIdentifier(id)
        .accessibilityLabel(lbl)
    case let (id?, nil):
      content.accessibilityIdentifier(id)
    case let (nil, lbl?):
      content.accessibilityLabel(lbl)
    case (nil, nil):
      content
    }
  }
}
