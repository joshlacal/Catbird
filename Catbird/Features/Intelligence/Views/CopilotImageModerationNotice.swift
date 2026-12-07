import SwiftUI

/// Compact floating Liquid Glass pill enforcing the same cause-key reveal and `noOverride`
/// moderation gates as feed rows for Ask Catbird's auto-attached image pipeline.
/// Never renders media pixels; zero pixels are auto-attached while hidden or locked.
struct CopilotImageModerationNotice: View {
  @Environment(\.catbirdTheme) private var theme
  @Environment(\.dynamicTypeSize) private var dynamicTypeSize
  let snapshot: CopilotImageModerationSnapshot?
  let reveal: ModerationRevealState
  let onReveal: () -> Void
  let onHide: () -> Void

  var body: some View {
    if let snapshot {
      if !snapshot.rowVisible {
        compactGlassRow(
          icon: "eye.slash",
          title: String(
            localized: "Show the post before including its images.",
            comment: "Muted pill shown in Ask Catbird when the post itself is hidden behind a moderation gate."
          ),
          subtitle: nil,
          actionTitle: nil,
          action: nil
        )
      } else if snapshot.imageUI.blur || snapshot.imageUI.noOverride {
        let isRevealed = snapshot.allows(reveal)
        let title = isRevealed
          ? String(localized: "Sensitive media shown", comment: "Compact Ask Catbird moderation pill when sensitive media is revealed.")
          : ModerationPresentation.title(for: snapshot.imageUI)
        let detail = isRevealed ? nil : ModerationGateText.explanation(for: snapshot.imageUI)
        let lockedBadge = snapshot.imageUI.noOverride
          ? ModerationGateText.lockedLabel(for: snapshot.imageUI)
          : nil
        let buttonTitle: String? = snapshot.imageUI.noOverride
          ? nil
          : (isRevealed
              ? String(localized: "Hide", comment: "Hide revealed sensitive media in Ask Catbird.")
              : String(localized: "Show", comment: "Reveal blurred sensitive media in Ask Catbird."))
        compactGlassRow(
          icon: isRevealed ? "eye" : "eye.slash",
          title: title,
          subtitle: detail,
          lockedBadge: lockedBadge,
          actionTitle: buttonTitle,
          action: snapshot.imageUI.noOverride ? nil : (isRevealed ? onHide : onReveal)
        )
        .accessibilityIdentifier("askcatbird.imageModeration")
      }
    } else {
      compactGlassRow(
        icon: "eye.slash",
        title: String(
          localized: "Images stay hidden until moderation can be checked.",
          comment: "Fail-closed notice shown in Ask Catbird when post moderation state is unavailable."
        ),
        subtitle: nil,
        lockedBadge: nil,
        actionTitle: nil,
        action: nil
      )
    }
  }

  private func compactGlassRow(
    icon: String,
    title: String,
    subtitle: String?,
    lockedBadge: String? = nil,
    actionTitle: String?,
    action: (() -> Void)?
  ) -> some View {
    let textBlock = HStack(alignment: .top, spacing: Space.sm) {
      Image(systemName: icon)
        .appFont(AppTextRole.footnote.weight(.semibold))
        .foregroundStyle(theme.semantic(.warning))
        .accessibilityHidden(true)
      VStack(alignment: .leading, spacing: Space.hairline) {
        Text(verbatim: title)
          .appFont(AppTextRole.footnote.weight(.medium))
          .foregroundStyle(theme.text(.primary))
          .fixedSize(horizontal: false, vertical: true)
        if let subtitle, !subtitle.isEmpty {
          Text(verbatim: subtitle)
            .appFont(AppTextRole.caption)
            .foregroundStyle(theme.text(.secondary))
            .fixedSize(horizontal: false, vertical: true)
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
    }

    return Group {
      if let actionTitle, let action {
        if dynamicTypeSize.isAccessibilitySize {
          VStack(alignment: .leading, spacing: Space.sm) {
            textBlock
            Button(actionTitle, action: action)
              .buttonStyle(.catbird(.tonal, size: .sm))
              .tint(theme.semantic(.warning))
          }
        } else {
          HStack(alignment: .center, spacing: Space.sm) {
            textBlock
            Button(actionTitle, action: action)
              .buttonStyle(.catbird(.tonal, size: .sm))
              .tint(theme.semantic(.warning))
          }
        }
      } else if let lockedBadge, !lockedBadge.isEmpty {
        if dynamicTypeSize.isAccessibilitySize {
          VStack(alignment: .leading, spacing: Space.sm) {
            textBlock
            CatbirdBadge(Text(verbatim: lockedBadge), tone: .warning)
          }
        } else {
          HStack(alignment: .center, spacing: Space.sm) {
            textBlock
            CatbirdBadge(Text(verbatim: lockedBadge), tone: .warning)
          }
        }
      } else {
        textBlock
      }
    }
    .padding(.horizontal, Space.md)
    .padding(.vertical, Space.sm)
    .frame(maxWidth: .infinity, alignment: .leading)
    .catbirdGlass(.regular, in: Radius.lg.shape)
    .padding(.horizontal, Space.md)
    .catbirdMeasure(.prose)
    .accessibilityElement(children: .contain)
  }
}
