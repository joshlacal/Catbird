import SwiftUI

// MARK: - Hidden row

/// Replaces a post that `contentList` filters on a surface that does not drop
/// rows (profile tabs, likes, bookmarks, thread replies, notifications). The
/// headline names who hides it: the account's adult-content setting, the
/// moderators, or the user's own label setting.
struct ModerationHiddenPostRow: View {
  let presentation: PostModerationPresentation
  let onReveal: () -> Void
  @Environment(\.catbirdTheme) private var theme

  var body: some View {
    HStack(alignment: .center, spacing: Space.md) {
      Image(systemName: "eye.slash")
        .catbirdSymbol(.row)
        .foregroundStyle(theme.text(.secondary))
        .accessibilityHidden(true)
      VStack(alignment: .leading, spacing: Space.hairline) {
        Text(ModerationGateText.hiddenRowHeadline(for: presentation))
          .appFont(AppTextRole.subheadline)
          .foregroundStyle(theme.text(.secondary))
        Text(ModerationGateText.hiddenRowDetail(for: presentation))
          .appFont(AppTextRole.caption)
          .foregroundStyle(theme.text(.secondary))
      }
      Spacer(minLength: 0)
      if presentation.hiddenRowAllowsReveal {
        Button("Show", action: onReveal)
          .buttonStyle(.catbird(.quiet, size: .sm))
          .accessibilityHint("Shows the hidden post")
      }
    }
    .padding(.horizontal, Space.md)
    .padding(.vertical, Space.sm)
    .frame(maxWidth: .infinity, alignment: .leading)
    .accessibilityElement(children: .combine)
    .accessibilityIdentifier("moderation.hiddenRow")
  }
}

/// The bar above a hidden row's post once the viewer showed it. It keeps the
/// cause in view and offers Hide, so the reveal is reversible like the body
/// and media gates (upstream `PostHider` keeps its header after override).
struct ModerationRevealedPostBar: View {
  let presentation: PostModerationPresentation
  let onHide: () -> Void
  @Environment(\.catbirdTheme) private var theme

  var body: some View {
    HStack(alignment: .center, spacing: Space.sm) {
      Image(systemName: "eye")
        .catbirdSymbol(.row)
        .foregroundStyle(theme.text(.secondary))
        .accessibilityHidden(true)
      Text(ModerationGateText.hiddenRowDetail(for: presentation))
        .appFont(AppTextRole.subheadline.weight(.medium))
        .foregroundStyle(theme.text(.secondary))
        .lineLimit(1)
      Spacer(minLength: 0)
      Button("Hide", action: onHide)
        .buttonStyle(.catbird(.quiet, size: .sm))
        .accessibilityHint("Hides the post again")
    }
    .padding(.horizontal, Space.md)
    .frame(maxWidth: .infinity, minHeight: ControlHeight.minHitTarget, alignment: .leading)
    .catbirdCard(.embed, radius: .md)
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("moderation.revealedRow")
  }
}

// MARK: - Avatar placeholder

/// The neutral avatar shown instead of a moderated avatar. The same artwork
/// `AsyncProfileImage` uses while an avatar loads, so no image is fetched.
struct ModeratedAvatarPlaceholder: View {
  let size: CGFloat
  @Environment(\.catbirdTheme) private var theme

  var body: some View {
    Circle()
      .fill(theme.surface(.elevated))
      .overlay {
        Image(systemName: "person.crop.circle.fill")
          .resizable()
          .scaledToFill()
          .foregroundStyle(theme.text(.tertiary))
          .padding(size * 0.08)
      }
      .frame(width: size, height: size)
      .clipShape(Circle())
      .accessibilityHidden(true)
  }
}
