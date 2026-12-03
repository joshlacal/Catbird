import PetrelCatbird
import SwiftUI

/// The card shown when a group member's row in `ScenePeekSheet` is touched and held: the
/// account's full bio, follower count and why it was picked, drawn from the profile the row
/// already has, so the preview opens instantly without a network request.
struct ScenePeekProfilePreview: View {
  let member: BlueCatbirdIntelDefs.CommunityMemberRef
  let profile: HydratedRecommendedProfile?
  let displayName: String

  /// Context-menu previews size to their content; a fixed width keeps long bios wrapping
  /// instead of stretching into one line.
  private static let width: CGFloat = 320

  @Environment(\.catbirdTheme) private var theme

  private var role: CommunityRole { CommunityRole(rawRole: member.role) }

  var body: some View {
    VStack(alignment: .leading, spacing: Space.md) {
      HStack(alignment: .center, spacing: Space.md) {
        CatbirdAvatar(
          url: profile?.avatarURL,
          displayName: profile?.displayName,
          handle: profile?.handle,
          size: AvatarSize.lg,
          did: member.did.didString()
        )

        VStack(alignment: .leading, spacing: Space.hairline) {
          Text(displayName)
            .appFont(AppTextRole.headline)
            .foregroundStyle(theme.text(.primary))
            .lineLimit(2)

          if let handle = profile?.handle {
            Text(verbatim: "@\(handle)")
              .appFont(AppTextRole.footnote)
              .foregroundStyle(theme.text(.secondary))
              .lineLimit(1)
          }
        }
      }

      HStack(spacing: Space.sm) {
        CatbirdBadge(Text(role.badgeTitle), tone: .accent)
        if let followers = profile?.followersCount {
          Text("\(followers, format: .number.notation(.compactName)) followers", comment: "Follower count in the group member profile preview.")
            .appFont(AppTextRole.caption.monospacedDigits())
            .foregroundStyle(theme.text(.secondary))
        }
        if profile?.alreadyFollowing == true {
          CatbirdBadge(
            Text("Following", comment: "Badge in the group member profile preview when the viewer already follows the account."),
            tone: .neutral
          )
        }
      }

      if let bio = profile?.bio, !bio.isEmpty {
        Text(verbatim: bio)
          .appFont(AppTextRole.subheadline)
          .foregroundStyle(theme.text(.primary))
          .fixedSize(horizontal: false, vertical: true)
      } else if profile != nil {
        Text("No bio", comment: "Shown in the group member profile preview when the account has no description.")
          .appFont(AppTextRole.subheadline)
          .foregroundStyle(theme.text(.tertiary))
      }

      Text(member.whyPicked)
        .appFont(AppTextRole.caption)
        .foregroundStyle(theme.text(.secondary))
        .fixedSize(horizontal: false, vertical: true)
    }
    .padding(Space.lg)
    .frame(width: Self.width, alignment: .leading)
    .background(theme.surface(.elevated))
  }
}
