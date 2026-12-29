//
//  CatbirdQRPassCard.swift
//  Catbird
//
//  Shared tokenized sky-tinted QR pass card used by InviteFriendsView and StarterPackQRCodeCard.
//

import Petrel
import SwiftUI

#if os(iOS)
  import UIKit
#elseif os(macOS)
  import AppKit
#endif

/// Unified embossed sky-tinted QR pass card for personal profile invites and starter packs.
struct CatbirdQRPassCard: View {
  let title: String
  let subtitle: String
  let footerText: String
  let theme: InviteTheme
  let qrImage: PlatformImage?
  let avatarURL: URL?
  let avatarDID: String?
  let avatarLabels: [ComAtprotoLabelDefs.Label]?
  let preloadedAvatar: PlatformImage?
  let isExporting: Bool
  let footerCopied: Bool
  let onSwipeStep: ((Int) -> Void)?
  let onTapFooter: (() -> Void)?

  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.dynamicTypeSize) private var dynamicTypeSize
  @GestureState private var dragOffset: CGFloat = 0

  private static let qrSize: CGFloat = 200
  private static let swipeCommitThreshold: CGFloat = 40
  private static let maxVisualDragOffset: CGFloat = 28

  init(
    title: String,
    subtitle: String,
    footerText: String,
    theme: InviteTheme,
    qrImage: PlatformImage?,
    avatarURL: URL? = nil,
    avatarDID: String? = nil,
    avatarLabels: [ComAtprotoLabelDefs.Label]? = nil,
    preloadedAvatar: PlatformImage? = nil,
    isExporting: Bool = false,
    footerCopied: Bool = false,
    onSwipeStep: ((Int) -> Void)? = nil,
    onTapFooter: (() -> Void)? = nil
  ) {
    self.title = title
    self.subtitle = subtitle
    self.footerText = footerText
    self.theme = theme
    self.qrImage = qrImage
    self.avatarURL = avatarURL
    self.avatarDID = avatarDID
    self.avatarLabels = avatarLabels
    self.preloadedAvatar = preloadedAvatar
    self.isExporting = isExporting
    self.footerCopied = footerCopied
    self.onSwipeStep = onSwipeStep
    self.onTapFooter = onTapFooter
  }

  private var palette: CatbirdInvitePalette.Entry {
    theme.palette
  }

  var body: some View {
    cardSurface
      .offset(x: reduceMotion ? 0 : dragOffset)
      .catbirdAnimation(MotionIntent.enter, value: theme)
      .gesture(swipeGesture, including: onSwipeStep != nil && !isExporting ? .all : .subviews)
  }

  @ViewBuilder
  private var passHeader: some View {
    if let onSwipeStep, !isExporting {
      headerRow
        .accessibilityValue(Text(theme.displayName))
        .accessibilityHint(Text("Swipe up or down to change the card theme."))
        .accessibilityAdjustableAction { direction in
          switch direction {
          case .increment:
            onSwipeStep(1)
          case .decrement:
            onSwipeStep(-1)
          @unknown default:
            break
          }
        }
    } else {
      headerRow
    }
  }

  private var cardSurface: some View {
    VStack(spacing: Space.lg) {
      passHeader
      qrPlate
      footerView
    }
    .padding(Space.xl)
    .background(
      LinearGradient(
        colors: palette.gradientColors,
        startPoint: .topLeading,
        endPoint: .bottomTrailing
      )
    )
    .catbirdClip(.xl)
    .overlay(
      Radius.xl.shape
        .strokeBorder(palette.border, lineWidth: 1.5)
    )
    .catbirdElevation(isExporting ? .flat : .floating)
  }

  private var headerRow: some View {
    let stacked = dynamicTypeSize.isAccessibilitySize && !isExporting
    let layout = stacked ? AnyLayout(VStackLayout(spacing: Space.sm)) : AnyLayout(HStackLayout(spacing: Space.md))
    return layout {
      avatarView
      VStack(alignment: stacked ? .center : .leading, spacing: Space.hairline) {
        Text(title)
          .appFont(AppTextRole.headline.weight(.bold))
          .foregroundStyle(palette.inkPrimary)

        Text(subtitle)
          .appFont(AppTextRole.subheadline)
          .foregroundStyle(palette.inkSecondary)
      }
      .lineLimit(stacked ? 2 : 1)
      .multilineTextAlignment(stacked ? .center : .leading)
    }
    .frame(maxWidth: .infinity, minHeight: ControlHeight.minHitTarget, alignment: stacked ? .center : .leading)
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(Text(verbatim: "\(title), \(subtitle)"))
  }

  @ViewBuilder
  private var avatarView: some View {
    if let preloadedAvatar {
      Image(platformImage: preloadedAvatar)
        .resizable()
        .scaledToFill()
        .frame(width: AvatarSize.lg, height: AvatarSize.lg)
        .clipShape(Circle())
        .overlay(Circle().stroke(palette.avatarRing, lineWidth: 1.5))
    } else if isExporting {
      exportFallbackAvatar
    } else {
      CatbirdAvatar(
        url: avatarURL,
        displayName: title,
        handle: subtitle,
        size: AvatarSize.lg,
        did: avatarDID,
        labels: avatarLabels
      )
      .overlay(Circle().stroke(palette.avatarRing, lineWidth: 1.5))
    }
  }

  private var exportFallbackAvatar: some View {
    Circle()
      .fill(palette.avatarPlaceholderFill)
      .frame(width: AvatarSize.lg, height: AvatarSize.lg)
      .overlay {
        if let initial = CatbirdAvatar.fallbackInitial(displayName: title, handle: subtitle) {
          Text(initial)
            .appFont(AppTextRole.title3.weight(.bold))
            .foregroundStyle(palette.inkPrimary)
        } else {
          Image(systemName: "person.fill")
            .catbirdSymbol(.row)
            .foregroundStyle(palette.inkPrimary)
        }
      }
      .overlay(Circle().stroke(palette.avatarRing, lineWidth: 1.5))
  }

  private var qrPlate: some View {
    Group {
      if let qrImage {
        Image(platformImage: qrImage)
          .interpolation(.none)
          .resizable()
          .scaledToFit()
          .frame(width: Self.qrSize, height: Self.qrSize)
      } else {
        Radius.md.shape
          .fill(palette.qrBackground)
          .frame(width: Self.qrSize, height: Self.qrSize)
          .overlay {
            ProgressView()
          }
      }
    }
    .padding(Space.lg)
    .background(palette.qrBackground)
    .catbirdClip(.lg)
    .overlay(
      Radius.lg.shape
        .stroke(palette.qrPlateBorder, lineWidth: 1)
    )
    .catbirdElevation(isExporting ? .flat : .raised)
    .environment(\.colorScheme, .light)
  }

  @ViewBuilder
  private var footerView: some View {
    let copiedLabel = String(
      localized: "Link Copied",
      comment: "Brief confirmation shown on the QR pass footer after copying the link."
    )
    let labelText = footerCopied ? copiedLabel : footerText

    if let onTapFooter, !isExporting {
      Button(action: onTapFooter) {
        Text(labelText)
          .appFont(AppTextRole.caption.weight(.medium))
          .monospacedDigit()
          .foregroundStyle(palette.inkSecondary)
          .lineLimit(1)
          .truncationMode(.middle)
          .frame(maxWidth: .infinity, minHeight: ControlHeight.minHitTarget)
          .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .padding(.vertical, -Space.sm)
      .accessibilityLabel(Text(footerText))
      .accessibilityHint(
        Text(
          "Double tap to copy invite link",
          comment: "VoiceOver hint for tapping the QR pass URL footer to copy the link."
        )
      )
    } else {
      Text(footerText)
        .appFont(AppTextRole.caption.weight(.medium))
        .monospacedDigit()
        .foregroundStyle(palette.inkSecondary)
        .lineLimit(1)
        .truncationMode(.middle)
    }
  }

  private var swipeGesture: some Gesture {
    DragGesture(minimumDistance: 24, coordinateSpace: .local)
      .updating($dragOffset) { value, state, _ in
        guard abs(value.translation.width) > abs(value.translation.height) else { return }
        let damped = value.translation.width * 0.25
        let clamped = max(-Self.maxVisualDragOffset, min(Self.maxVisualDragOffset, damped))
        state = clamped
      }
      .onEnded { value in
        guard let onSwipeStep else { return }
        guard abs(value.translation.width) > abs(value.translation.height) else { return }
        if value.translation.width <= -Self.swipeCommitThreshold {
          onSwipeStep(1)
        } else if value.translation.width >= Self.swipeCommitThreshold {
          onSwipeStep(-1)
        }
      }
  }
}
