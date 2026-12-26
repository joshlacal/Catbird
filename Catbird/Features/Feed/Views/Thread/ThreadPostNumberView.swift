//
//  ThreadPostNumberView.swift
//  Catbird
//
//  Created by Josh LaCalamito on 2026-08-24.
//

import SwiftUI

/// Formatter and validation logic for OP thread post numbering (1/N indicators).
public enum ThreadPostNumberFormatter {
  /// Returns true if index and count are each at least one and index is not greater than count.
  public static func isValid(index: Int?, count: Int?) -> Bool {
    guard let index, let count else { return false }
    return index >= 1 && count >= 1 && index <= count
  }

  /// Formats the display string (e.g., "1/4").
  public static func displayText(index: Int, count: Int) -> String {
    "\(index.formatted(.number.grouping(.never)))/\(count.formatted(.number.grouping(.never)))"
  }

  /// Formats the VoiceOver accessibility label (e.g., "Post 1 of 4").
  public static func accessibilityLabel(index: Int, count: Int) -> String {
    String(
      localized: "Post \(index) of \(count)",
      comment: "VoiceOver label for a numbered post in an author thread — first variable is the post index, second is the total post count."
    )
  }
  /// Clamps a candidate 1-based OP post index into `1...count`.
  public static func clampedIndex(_ index: Int, count: Int) -> Int {
    guard count >= 1 else { return 1 }
    return min(max(1, index), count)
  }

  /// Resolves the target 1-based OP post index from a horizontal drag translation.
  public static func scrubbedIndex(
    from startIndex: Int,
    count: Int,
    translationWidth: CGFloat,
    stepWidth: CGFloat = 24
  ) -> Int {
    guard count >= 1, stepWidth > 0 else { return 1 }
    let delta = Int((translationWidth / stepWidth).rounded())
    return clampedIndex(startIndex + delta, count: count)
  }
}

/// Interactive OP thread index scrubber and stepper capsule (e.g., `< 2/4 >`).
///
/// When `onSelectIndex` is provided and `count > 1`, users can tap the left/right step
/// chevrons or scrub horizontally across the capsule to jump between OP posts with quiet
/// haptic detents. When `onSelectIndex` is `nil`, renders as a compact tabular readout.
public struct ThreadPostNumberView: View {
  public let index: Int
  public let count: Int
  public let onSelectIndex: ((Int) -> Void)?

  @Environment(\.catbirdTheme) private var theme
  @State private var scrubPreviewIndex: Int?
  @State private var dragOriginIndex: Int?

  private static let maxTickCount = 8
  private static let scrubStepWidth: CGFloat = Space.xxl

  public init?(index: Int?, count: Int?, onSelectIndex: ((Int) -> Void)? = nil) {
    guard ThreadPostNumberFormatter.isValid(index: index, count: count),
      let index,
      let count
    else {
      return nil
    }
    self.index = index
    self.count = count
    self.onSelectIndex = onSelectIndex
  }

  public init(index: Int, count: Int, onSelectIndex: ((Int) -> Void)? = nil) {
    self.index = index
    self.count = count
    self.onSelectIndex = onSelectIndex
  }

  private var displayedIndex: Int {
    scrubPreviewIndex ?? index
  }

  private var isInteractive: Bool {
    onSelectIndex != nil && count > 1
  }

  private var canStepBackward: Bool {
    displayedIndex > 1
  }

  private var canStepForward: Bool {
    displayedIndex < count
  }

  public var body: some View {
    if ThreadPostNumberFormatter.isValid(index: index, count: count) {
      if isInteractive {
        interactiveScrubber
      } else {
        compactReadout
      }
    }
  }

  private var compactReadout: some View {
    Text(verbatim: ThreadPostNumberFormatter.displayText(index: index, count: count))
      .appFont(AppTextRole.caption2.weight(.medium))
      .monospacedDigit()
      .foregroundStyle(theme.text(.secondary))
      .padding(.horizontal, Space.sm)
      .padding(.vertical, Space.hairline)
      .background(
        Radius.capsule
          .fill(theme.surface(.elevated))
      )
      .overlay(
        Radius.capsule
          .stroke(theme.border(.subtle), lineWidth: 1)
      )
      .accessibilityLabel(ThreadPostNumberFormatter.accessibilityLabel(index: index, count: count))
  }

  private var interactiveScrubber: some View {
    HStack(spacing: Space.xs) {
      stepButton(
        systemImage: "chevron.left",
        isEnabled: canStepBackward,
        accessibilityLabel: String(
          localized: "Previous OP post",
          comment: "VoiceOver label for stepping backward in an author thread"
        )
      ) {
        step(by: -1)
      }

      VStack(spacing: Space.hairline) {
        Text(verbatim: ThreadPostNumberFormatter.displayText(index: displayedIndex, count: count))
          .appFont(AppTextRole.caption2.weight(.medium))
          .monospacedDigit()
          .foregroundStyle(theme.text(.primary))

        scrubberTicks
      }
      .padding(.horizontal, Space.xs)

      stepButton(
        systemImage: "chevron.right",
        isEnabled: canStepForward,
        accessibilityLabel: String(
          localized: "Next OP post",
          comment: "VoiceOver label for stepping forward in an author thread"
        )
      ) {
        step(by: 1)
      }
    }
    .padding(.horizontal, Space.xs)
    .padding(.vertical, Space.xs)
    .background(
      Radius.capsule
        .fill(theme.surface(.elevated))
    )
    .overlay(
      Radius.capsule
        .stroke(scrubPreviewIndex != nil ? theme.accentChrome : theme.border(.subtle), lineWidth: 1)
    )
    .frame(minHeight: ControlHeight.minHitTarget)
    .contentShape(Radius.capsule)
    .gesture(scrubGesture)
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(ThreadPostNumberFormatter.accessibilityLabel(index: displayedIndex, count: count))
    .accessibilityHint(
      Text(
        "Swipe up or down to jump between author posts",
        comment: "VoiceOver hint for the interactive OP thread post-number scrubber"
      )
    )
    .accessibilityAdjustableAction { direction in
      switch direction {
      case .increment:
        step(by: 1)
      case .decrement:
        step(by: -1)
      @unknown default:
        break
      }
    }
    .accessibilityAction(
      named: Text("Previous post", comment: "VoiceOver custom action to jump to the previous OP post")
    ) {
      step(by: -1)
    }
    .accessibilityAction(
      named: Text("Next post", comment: "VoiceOver custom action to jump to the next OP post")
    ) {
      step(by: 1)
    }
    .accessibilityIdentifier("thread.opScrubber")
  }

  private var scrubberTicks: some View {
    let visibleTicks = min(count, Self.maxTickCount)
    let activeTick: Int = {
      guard count > 1, visibleTicks > 1 else { return 0 }
      let fraction = Double(displayedIndex - 1) / Double(count - 1)
      return Int((fraction * Double(visibleTicks - 1)).rounded())
    }()

    return HStack(spacing: Space.hairline) {
      ForEach(0..<visibleTicks, id: \.self) { tick in
        let isActive = tick == activeTick
        Radius.capsule
          .fill(isActive ? theme.accentChrome : theme.border(.prominent))
          .frame(width: isActive ? Space.sm : Space.xs, height: Space.xs)
      }
    }
    .accessibilityHidden(true)
  }

  private func stepButton(
    systemImage: String,
    isEnabled: Bool,
    accessibilityLabel: String,
    action: @escaping () -> Void
  ) -> some View {
    Button(action: action) {
      Image(systemName: systemImage)
        .appFont(AppTextRole.caption2.weight(.semibold))
        .foregroundStyle(isEnabled ? theme.text(.secondary) : theme.text(.disabled))
        .frame(minWidth: ControlHeight.minHitTarget, minHeight: ControlHeight.minHitTarget)
        .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .disabled(!isEnabled)
    .accessibilityLabel(accessibilityLabel)
  }

  private var scrubGesture: some Gesture {
    DragGesture(minimumDistance: Space.xs)
      .onChanged { value in
        let origin = dragOriginIndex ?? index
        if dragOriginIndex == nil {
          dragOriginIndex = origin
        }
        let target = ThreadPostNumberFormatter.scrubbedIndex(
          from: origin,
          count: count,
          translationWidth: value.translation.width,
          stepWidth: Self.scrubStepWidth
        )
        if target != (scrubPreviewIndex ?? origin) {
          scrubPreviewIndex = target
          PlatformHaptics.selection()
          onSelectIndex?(target)
        }
      }
      .onEnded { value in
        let origin = dragOriginIndex ?? index
        let target = ThreadPostNumberFormatter.scrubbedIndex(
          from: origin,
          count: count,
          translationWidth: value.translation.width,
          stepWidth: Self.scrubStepWidth
        )
        if target != index {
          onSelectIndex?(target)
        }
        dragOriginIndex = nil
        scrubPreviewIndex = nil
      }
  }

  private func step(by delta: Int) {
    let target = ThreadPostNumberFormatter.clampedIndex(displayedIndex + delta, count: count)
    guard target != displayedIndex else { return }
    PlatformHaptics.selection()
    onSelectIndex?(target)
  }
}
