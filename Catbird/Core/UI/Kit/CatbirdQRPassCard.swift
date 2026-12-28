//
//  CatbirdQRPassCard.swift
//  Catbird
//
//  Shared tokenized sky-tinted QR pass card, swipe theme indicator, and Dark/OLED-safe
//  ImageRenderer export helper used by InviteFriendsView and StarterPackQRCodeCard.
//

import Petrel
import SwiftUI

#if os(iOS)
  import UIKit
#elseif os(macOS)
  import AppKit
#endif

// MARK: - CatbirdQRPassCard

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
      .accessibilityAdjustableAction { direction in
        guard let onSwipeStep else { return }
        switch direction {
        case .increment:
          onSwipeStep(1)
        case .decrement:
          onSwipeStep(-1)
        @unknown default:
          break
        }
      }
  }

  private var cardSurface: some View {
    VStack(spacing: Space.lg) {
      headerRow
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
        .stroke(palette.border, lineWidth: 1.5)
    )
    .catbirdElevation(isExporting ? .flat : .floating)
  }

  private var headerRow: some View {
    HStack(spacing: Space.md) {
      avatarView
      VStack(alignment: .leading, spacing: Space.hairline) {
        Text(title)
          .appFont(AppTextRole.headline.weight(.bold))
          .foregroundStyle(palette.inkPrimary)
          .lineLimit(1)

        Text(subtitle)
          .appFont(AppTextRole.subheadline)
          .foregroundStyle(palette.inkSecondary)
          .lineLimit(1)
      }
      Spacer(minLength: 0)
    }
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
    let labelText = footerCopied
      ? String(localized: "Link Copied", comment: "Brief confirmation shown on the QR pass footer after copying the link.")
      : footerText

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
        Text("Double tap to copy invite link", comment: "VoiceOver hint for tapping the QR pass URL footer to copy the link.")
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
        let clamped = max(-Self.maxVisualDragOffset, min(Self.maxVisualDragOffset, value.translation.width * 0.25))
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

// MARK: - CatbirdSkyThemeIndicator

/// Accessible six-dot sky theme page indicator with previous/next controls beneath `CatbirdQRPassCard`.
struct CatbirdSkyThemeIndicator: View {
  let selectedTheme: InviteTheme
  let onStep: (Int) -> Void

  @Environment(\.catbirdTheme) private var catbirdTheme
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  private var currentIndex: Int {
    InviteTheme.allCases.firstIndex(of: selectedTheme) ?? 0
  }

  var body: some View {
    HStack(spacing: Space.md) {
      Button {
        onStep(-1)
      } label: {
        Image(systemName: "chevron.left")
          .catbirdSymbol(.compact, weight: .semibold)
          .foregroundStyle(catbirdTheme.text(.tertiary))
          .frame(minWidth: ControlHeight.minHitTarget, minHeight: ControlHeight.minHitTarget)
          .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .accessibilityLabel(
        Text("Previous Sky Theme", comment: "VoiceOver label for stepping to the previous QR pass sky theme.")
      )

      HStack(spacing: Space.sm) {
        ForEach(InviteTheme.allCases) { theme in
          let isSelected = theme == selectedTheme
          Circle()
            .fill(isSelected ? catbirdTheme.accentChrome : catbirdTheme.border(.prominent))
            .frame(width: isSelected ? Space.sm : 6, height: isSelected ? Space.sm : 6)
            .catbirdAnimation(MotionIntent.instant, value: selectedTheme)
        }
      }
      .accessibilityElement(children: .ignore)
      .accessibilityLabel(
        Text("Sky Theme", comment: "VoiceOver label for the QR pass sky theme selector.")
      )
      .accessibilityValue(
        Text(
          "\(selectedTheme.displayName), \(currentIndex + 1) of \(InviteTheme.allCases.count)",
          comment: "VoiceOver value announcing the selected sky theme and its position among the six themes."
        )
      )
      .accessibilityAdjustableAction { direction in
        switch direction {
        case .increment:
          onStep(1)
        case .decrement:
          onStep(-1)
        @unknown default:
          break
        }
      }

      Button {
        onStep(1)
      } label: {
        Image(systemName: "chevron.right")
          .catbirdSymbol(.compact, weight: .semibold)
          .foregroundStyle(catbirdTheme.text(.tertiary))
          .frame(minWidth: ControlHeight.minHitTarget, minHeight: ControlHeight.minHitTarget)
          .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .accessibilityLabel(
        Text("Next Sky Theme", comment: "VoiceOver label for stepping to the next QR pass sky theme.")
      )
    }
  }
}

// MARK: - CatbirdQRPassRenderer

/// Off-body `ImageRenderer` helper producing high-contrast pass exports across Light, Dim, and OLED True Black.
@MainActor
enum CatbirdQRPassRenderer {
  static let exportWidth: CGFloat = 332

  static func renderPassImage(
    title: String,
    subtitle: String,
    footerText: String,
    theme: InviteTheme,
    qrImage: PlatformImage?,
    preloadedAvatar: PlatformImage?,
    displayScale: CGFloat,
    fontManager: FontManager,
    moderationPolicy: ModerationPolicy
  ) -> PlatformImage? {
    let card = CatbirdQRPassCard(
      title: title,
      subtitle: subtitle,
      footerText: footerText,
      theme: theme,
      qrImage: qrImage,
      preloadedAvatar: preloadedAvatar,
      isExporting: true
    )
    .frame(width: exportWidth)
    .padding(Space.lg)
    .environment(\.fontManager, fontManager)
    .environment(\.moderationPolicy, moderationPolicy)
    .environment(\.colorScheme, .light)
    .dynamicTypeSize(.large)

    let renderer = ImageRenderer(content: card)
    renderer.scale = max(displayScale, 2.0)
    #if os(iOS)
      return renderer.uiImage
    #elseif os(macOS)
      return renderer.nsImage
    #else
      return nil
    #endif
  }
}
