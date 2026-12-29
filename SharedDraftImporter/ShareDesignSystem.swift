import SwiftUI
import UIKit

// MARK: - Spacing (4pt Grid)

enum ShareSpacing {
  static let hairline: CGFloat = 2
  static let extraSmall: CGFloat = 4
  static let small: CGFloat = 8
  static let medium: CGFloat = 12
  static let large: CGFloat = 16
  static let extraLarge: CGFloat = 20
}

// MARK: - Corner Radius (Continuous)

enum ShareRadius: CGFloat, CaseIterable, Sendable {
  case extraSmall = 4
  case small = 8
  case medium = 12
  case large = 16

  var shape: RoundedRectangle {
    RoundedRectangle(cornerRadius: rawValue, style: .continuous)
  }

  static var capsule: Capsule {
    Capsule(style: .continuous)
  }
}

extension View {
  func shareClip(_ radius: ShareRadius) -> some View {
    clipShape(radius.shape)
  }
}

// MARK: - Control & Media Sizes

enum ShareControlSize {
  static let minHitTarget: CGFloat = 44
  static let avatar: CGFloat = 24
  static let thumbnail: CGFloat = 104
  static let linkIcon: CGFloat = 36
  static let removeBadge: CGFloat = 22
  static let videoPreviewHeight: CGFloat = 168
  static let editorMinHeight: CGFloat = 76
}

// MARK: - Colors

enum ShareColors {
  static let surface = Color(uiColor: .systemBackground)
  static let surfaceSubtle = Color(uiColor: .secondarySystemBackground)
  static let surfaceElevated = Color(uiColor: .tertiarySystemBackground)
  static let textPrimary = Color(uiColor: .label)
  static let textSecondary = Color(uiColor: .secondaryLabel)
  static let border = Color(uiColor: .separator)
  static let borderSubtle = Color(uiColor: .separator).opacity(0.45)
  static let accent = Color(
    uiColor: UIColor { traits in
      if traits.userInterfaceStyle == .dark {
        return UIColor(red: 0.251, green: 0.569, blue: 1.0, alpha: 1.0)
      }
      return UIColor(red: 0.0, green: 0.439, blue: 0.922, alpha: 1.0)
    }
  )
  static let onAccent = Color.white
  static let warningBackground = Color(
    uiColor: UIColor { traits in
      if traits.userInterfaceStyle == .dark {
        return UIColor(red: 0.235, green: 0.145, blue: 0.063, alpha: 1.0)
      }
      return UIColor(red: 1.0, green: 0.910, blue: 0.835, alpha: 1.0)
    }
  )
  static let warningForeground = Color(
    uiColor: UIColor { traits in
      if traits.userInterfaceStyle == .dark {
        return UIColor(red: 1.0, green: 0.718, blue: 0.510, alpha: 1.0)
      }
      return UIColor(red: 0.439, green: 0.220, blue: 0.0, alpha: 1.0)
    }
  )
  static let error = Color(uiColor: .systemRed)
  static let success = Color(uiColor: .systemGreen)
  static let badgeScrim = Color.black.opacity(0.72)
  static let badgeForeground = Color.white
}

// MARK: - Typography

enum ShareTextRole: Sendable {
  case bodyLarge
  case headlineSmall
  case labelMedium
  case labelSmall
  case bodySmall
  case counterTabular
  case monogram

  var baseSize: CGFloat {
    switch self {
    case .bodyLarge, .headlineSmall: return 17
    case .labelMedium: return 15
    case .labelSmall, .bodySmall, .counterTabular: return 13
    case .monogram: return 11
    }
  }

  var maxSize: CGFloat {
    switch self {
    case .bodyLarge, .headlineSmall: return 24
    case .labelMedium: return 20
    case .labelSmall, .bodySmall, .counterTabular: return 18
    case .monogram: return 14
    }
  }

  var relativeTextStyle: Font.TextStyle {
    switch self {
    case .bodyLarge: return .body
    case .headlineSmall: return .headline
    case .labelMedium: return .subheadline
    case .labelSmall, .bodySmall, .counterTabular: return .footnote
    case .monogram: return .caption
    }
  }

  var weight: Font.Weight {
    switch self {
    case .headlineSmall, .monogram: return .semibold
    case .labelMedium, .labelSmall, .counterTabular: return .medium
    case .bodyLarge, .bodySmall: return .regular
    }
  }

  var design: Font.Design {
    switch self {
    case .monogram: return .rounded
    default: return .default
    }
  }
}

private struct ShareScaledFontModifier: ViewModifier {
  @ScaledMetric private var scaledSize: CGFloat
  let role: ShareTextRole

  init(role: ShareTextRole) {
    self._scaledSize = ScaledMetric(wrappedValue: role.baseSize, relativeTo: role.relativeTextStyle)
    self.role = role
  }

  func body(content: Content) -> some View {
    let font = Font.system(size: min(scaledSize, role.maxSize), weight: role.weight, design: role.design)
    if role == .counterTabular {
      content.font(font).monospacedDigit()
    } else {
      content.font(font)
    }
  }
}

extension View {
  func shareFont(_ role: ShareTextRole) -> some View {
    modifier(ShareScaledFontModifier(role: role))
  }
}

// MARK: - Button Styles

struct SharePrimaryPillButtonStyle: ButtonStyle {
  @Environment(\.isEnabled) private var isEnabled

  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .shareFont(.labelSmall)
      .foregroundStyle(ShareColors.onAccent)
      .padding(.horizontal, ShareSpacing.medium)
      .padding(.vertical, ShareSpacing.small)
      .frame(minHeight: ShareControlSize.minHitTarget)
      .background(
        ShareRadius.capsule
          .fill(ShareColors.accent.opacity(isEnabled ? (configuration.isPressed ? 0.78 : 1.0) : 0.4))
          .padding(.vertical, ShareSpacing.extraSmall)
      )
      .contentShape(Rectangle())
  }
}

struct ShareRemoveBadgeButtonStyle: ButtonStyle {
  func makeBody(configuration: Configuration) -> some View {
    ZStack {
      Circle()
        .fill(ShareColors.badgeScrim.opacity(configuration.isPressed ? 0.55 : 1.0))
        .frame(width: ShareControlSize.removeBadge, height: ShareControlSize.removeBadge)
      configuration.label
        .foregroundStyle(ShareColors.badgeForeground)
    }
    .frame(minWidth: ShareControlSize.minHitTarget, minHeight: ShareControlSize.minHitTarget)
    .contentShape(Rectangle())
  }
}

// MARK: - Account Avatar

struct ShareAccountAvatar: View {
  let displayName: String
  let handle: String
  let size: CGFloat

  private var initial: String {
    let candidate = displayName.trimmingCharacters(in: CharacterSet(charactersIn: "@ "))
    if let first = candidate.first {
      return String(first).uppercased()
    }
    let handleCandidate = handle.trimmingCharacters(in: CharacterSet(charactersIn: "@ "))
    if let first = handleCandidate.first {
      return String(first).uppercased()
    }
    return "?"
  }

  var body: some View {
    ZStack {
      Circle()
        .fill(ShareColors.accent.opacity(0.16))
        .overlay(
          Circle()
            .strokeBorder(ShareColors.borderSubtle, lineWidth: 1)
        )
      Text(initial)
        .shareFont(.monogram)
        .foregroundStyle(ShareColors.accent)
    }
    .frame(width: size, height: size)
    .accessibilityHidden(true)
  }
}
