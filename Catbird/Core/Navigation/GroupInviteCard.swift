import Petrel
import SwiftUI

/// What an invite link says about a Bluesky group chat.
struct GroupInviteCard: View {
  let preview: ChatBskyGroupDefs.JoinLinkPreviewView

  @Environment(\.catbirdTheme) private var theme

  var body: some View {
    VStack(alignment: .leading, spacing: Space.md) {
      HStack(alignment: .top, spacing: Space.md) {
        ChatProfileAvatarView(profile: preview.owner, size: AvatarSize.lg)
          .accessibilityHidden(true)

        VStack(alignment: .leading, spacing: Space.xs) {
          name
            .appFont(AppTextRole.title3.weight(.semibold))
            .foregroundStyle(theme.text(.primary))
          Text("Owner: @\(preview.owner.handle.description)", comment: "Owner of a group chat in its invite preview.")
            .appFont(AppTextRole.footnote)
            .foregroundStyle(theme.text(.secondary))
        }
        .fixedSize(horizontal: false, vertical: true)

        Spacer(minLength: 0)
      }

      CatbirdHairline()

      LabelChipFlowLayout(horizontalSpacing: Space.sm, verticalSpacing: Space.sm) {
        CatbirdBadge(
          Text(
            "\(preview.memberCount) members",
            comment: "Member count in a group chat invite preview — variable is member count."),
          systemImage: "person.2.fill",
          wraps: true
        )
        if preview.requireApproval {
          CatbirdBadge(
            Text("Approval Required", comment: "Badge indicating joining a group chat requires admin approval."),
            systemImage: "person.badge.shield.checkmark",
            tone: .warning,
            wraps: true
          )
        }
      }
    }
    .padding(Space.lg)
    .frame(maxWidth: .infinity, alignment: .leading)
    .catbirdCard(.embed, radius: .lg)
    .accessibilityElement(children: .combine)
  }

  private var name: Text {
    preview.name.isEmpty
      ? Text("Group Chat", comment: "Fallback title for an unnamed group chat in an invite preview.")
      : Text(verbatim: preview.name)
  }
}
