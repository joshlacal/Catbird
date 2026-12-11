//
//  CharacterLimitIndicator.swift
//  Catbird
//
//  A circular progress indicator showing character count approaching the 300 character limit.
//  Displays with Liquid Glass aesthetic and smooth animations.
//

import SwiftUI

enum ComposerCounterDisplay {
  static let maxCharacters = 300
  static let numeralThreshold = 50
  static let baseRingSize: CGFloat = 32
  static let maxRingSize: CGFloat = ControlHeight.minHitTarget

  static func showsNumeral(
    currentCount: Int,
    maxCount: Int = ComposerCounterDisplay.maxCharacters
  ) -> Bool {
    maxCount - currentCount <= numeralThreshold
  }

  static func scaledRingSize(for rawScaledSize: CGFloat) -> CGFloat {
    min(max(rawScaledSize, baseRingSize), maxRingSize)
  }
}

@available(iOS 26.0, macOS 26.0, *)
struct CharacterLimitIndicator: View {
  let currentCount: Int
  let maxCount: Int = ComposerCounterDisplay.maxCharacters

  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.catbirdTheme) private var theme
  @ScaledMetric(relativeTo: .caption2) private var rawRingSize: CGFloat = ComposerCounterDisplay.baseRingSize

  private var ringSize: CGFloat {
    ComposerCounterDisplay.scaledRingSize(for: rawRingSize)
  }

  private var progress: Double {
    guard currentCount > 0 else { return 0 }
    return min(Double(currentCount) / Double(maxCount), 1.0)
  }

  private var remainingCount: Int {
    maxCount - currentCount
  }

  private var isOverLimit: Bool {
    currentCount > maxCount
  }

  private var state: LimitState {
    switch currentCount {
    case 0...260:
      return .safe
    case 261...280:
      return .info
    case 281...290:
      return .warning
    case 291...299:
      return .critical
    default:
      return .over
    }
  }

  private var tintColor: Color {
    switch state {
    case .safe:
      return theme.text(.secondary)
    case .info:
      return theme.semantic(.success)
    case .warning:
      return theme.semantic(.warning)
    case .critical, .over:
      return theme.semantic(.danger)
    }
  }

  private var accessibilityLabel: LocalizedStringResource {
    if isOverLimit {
      let over = abs(remainingCount)
      return LocalizedStringResource(
        "Character limit exceeded by \(over)",
        comment: "Accessibility label when post exceeds character limit; variable is number of extra characters"
      )
    } else {
      return LocalizedStringResource(
        "\(remainingCount) characters remaining",
        comment: "Accessibility label for remaining characters in post composer"
      )
    }
  }

  var body: some View {
    ZStack {
      Circle()
        .stroke(theme.border(.subtle), lineWidth: 2.5)

      Circle()
        .trim(from: 0, to: progress)
        .stroke(tintColor, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
        .rotationEffect(.degrees(-90))
        .catbirdAnimation(Motion.enter, reducedFallback: nil, value: progress)

      if isOverLimit {
        Image(systemName: "exclamationmark")
          .appFont(AppTextRole.caption2, weight: .bold)
          .foregroundStyle(tintColor)
      } else if ComposerCounterDisplay.showsNumeral(currentCount: currentCount, maxCount: maxCount) {
        Text(remainingCount, format: .number)
          .appFont(AppTextRole.caption2, weight: .semibold, design: .rounded, monospacedDigits: true)
          .foregroundStyle(tintColor)
          .lineLimit(1)
          .minimumScaleFactor(0.75)
      }
    }
    .frame(width: ringSize, height: ringSize)
    .opacity(state == .safe ? 0.85 : 1)
    .scaleEffect(state == .critical && !reduceMotion ? 1.05 : 1.0)
    .catbirdAnimation(
      Motion.emphasis.repeatCount(state == .critical ? 2 : 1),
      reducedFallback: nil,
      value: state
    )
    .transition(reduceMotion ? .opacity : .scale.combined(with: .opacity))
    .accessibilityLabel(accessibilityLabel)
    .accessibilityAddTraits(.updatesFrequently)
  }

  private enum LimitState: Equatable {
    case safe
    case info
    case warning
    case critical
    case over
  }
}

@available(iOS 18.0, macOS 13.0, *)
struct CharacterLimitIndicatorLegacy: View {
  let currentCount: Int
  let maxCount: Int = ComposerCounterDisplay.maxCharacters

  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.catbirdTheme) private var theme
  @ScaledMetric(relativeTo: .caption2) private var rawRingSize: CGFloat = ComposerCounterDisplay.baseRingSize

  private var ringSize: CGFloat {
    ComposerCounterDisplay.scaledRingSize(for: rawRingSize)
  }

  private var progress: Double {
    guard currentCount > 0 else { return 0 }
    return min(Double(currentCount) / Double(maxCount), 1.0)
  }

  private var remainingCount: Int {
    maxCount - currentCount
  }

  private var isOverLimit: Bool {
    currentCount > maxCount
  }

  private var tintColor: Color {
    switch currentCount {
    case 0...260:
      return theme.text(.secondary)
    case 261...280:
      return theme.semantic(.success)
    case 281...290:
      return theme.semantic(.warning)
    default:
      return theme.semantic(.danger)
    }
  }

  private var accessibilityLabel: LocalizedStringResource {
    if isOverLimit {
      let over = abs(remainingCount)
      return LocalizedStringResource(
        "Character limit exceeded by \(over)",
        comment: "Accessibility label when post exceeds character limit; variable is number of extra characters"
      )
    } else {
      return LocalizedStringResource(
        "\(remainingCount) characters remaining",
        comment: "Accessibility label for remaining characters in post composer"
      )
    }
  }

  var body: some View {
    ZStack {
      Circle()
        .stroke(theme.border(.subtle), lineWidth: 2.5)

      Circle()
        .trim(from: 0, to: progress)
        .stroke(tintColor, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
        .rotationEffect(.degrees(-90))
        .catbirdAnimation(Motion.enter, reducedFallback: nil, value: progress)

      if isOverLimit {
        Image(systemName: "exclamationmark")
          .appFont(AppTextRole.caption2, weight: .bold)
          .foregroundStyle(tintColor)
      } else if ComposerCounterDisplay.showsNumeral(currentCount: currentCount, maxCount: maxCount) {
        Text(remainingCount, format: .number)
          .appFont(AppTextRole.caption2, weight: .semibold, design: .rounded, monospacedDigits: true)
          .foregroundStyle(tintColor)
          .lineLimit(1)
          .minimumScaleFactor(0.75)
      }
    }
    .frame(width: ringSize, height: ringSize)
    .catbirdGlass(.regular, in: Circle())
    .opacity(currentCount <= 260 ? 0.9 : 1)
    .transition(reduceMotion ? .opacity : .scale.combined(with: .opacity))
    .accessibilityLabel(accessibilityLabel)
    .accessibilityAddTraits(.updatesFrequently)
  }
}

struct CharacterLimitIndicatorWrapper: View {
  let currentCount: Int

  var body: some View {
    if #available(iOS 26.0, macOS 26.0, *) {
      CharacterLimitIndicator(currentCount: currentCount)
    } else {
      CharacterLimitIndicatorLegacy(currentCount: currentCount)
    }
  }
}

#Preview("Character Limit States") {
  if #available(iOS 26.0, macOS 26.0, *) {
    VStack(spacing: Space.xxl) {
      HStack(spacing: Space.lg) {
        CharacterLimitIndicator(currentCount: 260)
        Text("Safe (260/300)")
      }

      HStack(spacing: Space.lg) {
        CharacterLimitIndicator(currentCount: 285)
        Text("Warning (285/300)")
      }

      HStack(spacing: Space.lg) {
        CharacterLimitIndicator(currentCount: 295)
        Text("Critical (295/300)")
      }

      HStack(spacing: Space.lg) {
        CharacterLimitIndicator(currentCount: 305)
        Text("Over Limit (305/300)")
      }
    }
    .padding()
  }
}
