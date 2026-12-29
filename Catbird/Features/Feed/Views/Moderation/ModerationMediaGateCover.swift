import SwiftUI

enum ModerationMediaGateStyle {
  /// A cover the size of a media block.
  case card
  /// A single-line bar, for thumbnails in dense lists.
  case compact
}

struct ModerationMediaGateCoverView<PeekGesture: Gesture>: View {
  let style: ModerationMediaGateStyle
  let title: String
  let explanation: String
  let lockedLabel: String
  let noOverride: Bool
  let allowsHoldToPeek: Bool
  let onShow: () -> Void
  let peekGesture: PeekGesture

  @Environment(\.catbirdTheme) private var theme
  @Environment(\.embedCornerRadius) private var embedCornerRadius

  var body: some View {
    switch style {
    case .card:
      // The text is the sized content, so the cover is at least the height of
      // a media block and grows with Dynamic Type instead of clipping.
      VStack(spacing: Space.sm) {
        if noOverride {
          lockedCardContent
        } else {
          overridableCardContent
        }
      }
      .padding(Space.lg)
      .frame(maxWidth: .infinity, minHeight: 160)
      .background {
        ZStack {
          CatbirdScrim.statusBackdrop
          CatbirdScrim.bottomGradient
        }
      }
      .catbirdCard(.embed, radius: embedCornerRadius)
      .accessibilityElement(children: .contain)
      .accessibilityIdentifier("moderation.mediaGate")
    case .compact:
      HStack(alignment: .center, spacing: Space.sm) {
        Image(systemName: noOverride ? "lock.fill" : "eye.slash")
          .catbirdSymbol(.row)
          .foregroundStyle(theme.text(.secondary))
          .accessibilityHidden(true)
        Text(title)
          .appFont(AppTextRole.subheadline)
          .foregroundStyle(theme.text(.secondary))
          .lineLimit(1)
        Spacer(minLength: 0)
        if noOverride {
          Text(lockedLabel)
            .appFont(AppTextRole.caption)
            .foregroundStyle(theme.text(.secondary))
            .accessibilityHint(explanation)
        } else {
          Button("Show", action: onShow)
            .buttonStyle(.catbird(.quiet, size: .sm))
            .accessibilityIdentifier("moderation.mediaGate.show")
        }
      }
      .padding(.horizontal, Space.md)
      .frame(maxWidth: .infinity, minHeight: ControlHeight.minHitTarget, alignment: .leading)
      .catbirdCard(.embed, radius: .sm)
      .accessibilityElement(children: .contain)
      .accessibilityIdentifier("moderation.mediaGate")
    }
  }

  @ViewBuilder
  private var lockedCardContent: some View {
    Image(systemName: "lock.fill")
      .catbirdSymbol(.row, weight: .semibold)
      .foregroundStyle(CatbirdScrim.inkPrimary)
      .accessibilityHidden(true)
    Text(title)
      .appFont(AppTextRole.subheadline.weight(.semibold))
      .foregroundStyle(CatbirdScrim.inkPrimary)
      .multilineTextAlignment(.center)
    Text(explanation)
      .appFont(AppTextRole.caption)
      .foregroundStyle(CatbirdScrim.inkSecondary)
      .multilineTextAlignment(.center)
      .fixedSize(horizontal: false, vertical: true)
  }

  @ViewBuilder
  private var overridableCardContent: some View {
    Image(systemName: "eye.slash.fill")
      .catbirdSymbol(.row, weight: .semibold)
      .foregroundStyle(CatbirdScrim.inkSecondary)
      .accessibilityHidden(true)
    Text(title)
      .appFont(AppTextRole.subheadline.weight(.semibold))
      .foregroundStyle(CatbirdScrim.inkPrimary)
      .multilineTextAlignment(.center)
    Text(explanation)
      .appFont(AppTextRole.caption)
      .foregroundStyle(CatbirdScrim.inkSecondary)
      .multilineTextAlignment(.center)
      .fixedSize(horizontal: false, vertical: true)
    HStack(spacing: Space.sm) {
      Button("Show", action: onShow)
        .buttonStyle(.catbird(.glass, size: .sm))
        .accessibilityIdentifier("moderation.mediaGate.show")
      if allowsHoldToPeek {
        Label("Hold to Peek", systemImage: "hand.tap")
          .appFont(AppTextRole.footnote.weight(.semibold))
          .foregroundStyle(CatbirdScrim.inkPrimary)
          .padding(.horizontal, Space.md)
          .frame(minHeight: ControlHeight.sm)
          .catbirdGlass(.regular, in: Radius.capsule, interactive: true)
          .frame(minWidth: ControlHeight.minHitTarget, minHeight: ControlHeight.minHitTarget)
          .contentShape(Rectangle())
          .gesture(peekGesture)
          .accessibilityLabel("Hold to peek at hidden media")
          .accessibilityHint("Press and hold to preview while pressed; release to hide again")
          .accessibilityIdentifier("moderation.mediaGate.peek")
      }
    }
    .padding(.top, Space.xs)
  }
}

struct ModerationMediaGatePeekingIndicator: View {
  var body: some View {
    Label("Release to hide", systemImage: "eye")
      .appFont(AppTextRole.caption.weight(.semibold))
      .foregroundStyle(CatbirdScrim.inkPrimary)
      .padding(.horizontal, Space.sm)
      .padding(.vertical, Space.xs)
      .background(CatbirdScrim.statusBackdrop)
      .catbirdClipCapsule()
      .padding(Space.sm)
      .allowsHitTesting(false)
      .accessibilityHidden(true)
  }
}

struct ModerationMediaGateHideControl: View {
  let onHide: () -> Void

  var body: some View {
    Button(action: onHide) {
      Label("Hide", systemImage: "eye.slash")
    }
    .buttonStyle(.catbird(.glass, size: .sm))
    .padding(Space.sm)
    .accessibilityHint("Hides the media again")
    .accessibilityIdentifier("moderation.mediaGate.hide")
  }
}
