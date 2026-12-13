//
//  ComposerImageDropOverlay.swift
//  Catbird
//

import SwiftUI

/// Translucent full-composer overlay shown while an image drag hovers over the post composer.
struct ComposerImageDropOverlay: View {
  struct Copy: Equatable, Sendable {
    let title: String
    let subtitle: String?
  }

  let canAddMoreMedia: Bool
  let remainingSlots: Int
  let maxImagesAllowed: Int
  let disabledReason: String?

  @Environment(\.catbirdTheme) private var theme

  static func copy(
    canAddMoreMedia: Bool,
    remainingSlots: Int,
    maxImagesAllowed: Int,
    disabledReason: String?
  ) -> Copy {
    guard canAddMoreMedia else {
      return Copy(
        title: String(
          localized: "Can’t attach images",
          comment: "Drop overlay title when dragging images onto a composer that cannot accept more images"
        ),
        subtitle: disabledReason
      )
    }

    let clampedRemaining = max(0, min(remainingSlots, maxImagesAllowed))
    let subtitle: String
    if clampedRemaining >= maxImagesAllowed {
      subtitle = String(
        localized: "Up to \(maxImagesAllowed) images",
        comment: "Drop overlay subtitle showing maximum image count for an empty composer"
      )
    } else if clampedRemaining == 1 {
      subtitle = String(
        localized: "1 slot remaining",
        comment: "Drop overlay subtitle when one image slot remains in a populated composer"
      )
    } else {
      subtitle = String(
        localized: "\(clampedRemaining) slots remaining",
        comment: "Drop overlay subtitle showing remaining image slots in a populated composer"
      )
    }

    return Copy(
      title: String(
        localized: "Drop images to attach",
        comment: "Drop overlay title when dragging images over the post composer"
      ),
      subtitle: subtitle
    )
  }

  private var resolvedCopy: Copy {
    Self.copy(
      canAddMoreMedia: canAddMoreMedia,
      remainingSlots: remainingSlots,
      maxImagesAllowed: maxImagesAllowed,
      disabledReason: disabledReason
    )
  }

  private var iconName: String {
    canAddMoreMedia ? "photo.on.rectangle.angled" : "exclamationmark.circle"
  }

  private var borderColor: Color {
    canAddMoreMedia ? theme.accentChrome : theme.border(.prominent)
  }

  private var iconForeground: Color {
    canAddMoreMedia ? theme.accentText : theme.text(.secondary)
  }

  private static let iconBadgeWashOpacity: Double = 0.15
  private static let dropTintOpacity: Double = 0.08
  private static let disabledSurfaceOpacity: Double = 0.85

  private var iconBadgeFill: Color {
    canAddMoreMedia ? theme.accentChrome.opacity(Self.iconBadgeWashOpacity) : theme.surface(.elevated)
  }

  var body: some View {
    let contentCopy = resolvedCopy
    ZStack {
      Radius.md.shape
        .fill(
          canAddMoreMedia
            ? theme.accentChrome.opacity(Self.dropTintOpacity)
            : theme.surface(.elevated).opacity(Self.disabledSurfaceOpacity)
        )
        .catbirdGlass(.clear, in: Radius.md.shape, tinted: canAddMoreMedia)
        .overlay {
          Radius.md.shape
            .strokeBorder(
              borderColor,
              style: StrokeStyle(lineWidth: Space.hairline, dash: [8, 6])
            )
        }

      VStack(spacing: Space.sm) {
        ZStack {
          Radius.md.shape
            .fill(iconBadgeFill)
          Image(systemName: iconName)
            .appFont(AppTextRole.title2)
            .foregroundStyle(iconForeground)
        }
        .frame(width: ControlHeight.lg, height: ControlHeight.lg)
        .accessibilityHidden(true)

        Text(contentCopy.title)
          .appFont(AppTextRole.headline)
          .foregroundStyle(theme.text(.primary))
          .multilineTextAlignment(.center)

        if let subtitle = contentCopy.subtitle, !subtitle.isEmpty {
          Text(subtitle)
            .appFont(AppTextRole.subheadline)
            .foregroundStyle(theme.text(.secondary))
            .multilineTextAlignment(.center)
        }
      }
      .padding(.horizontal, Space.xxl)
    }
    .padding(Space.md)
    .allowsHitTesting(false)
    .accessibilityElement(children: .combine)
    .accessibilityIdentifier("composer-image-drop-overlay")
  }
}
