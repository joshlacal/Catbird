import Petrel
import PetrelCatbird
import SwiftUI

/// Live identity preview card shown at the top of `CreateCircleView` reflecting
/// the typed Circle name, encryption status, and staged member avatars.
struct NewCirclePreviewCard: View {
  let name: String
  let isEncrypted: Bool
  let selectedMembers: [AppBskyActorDefs.ProfileViewBasic]

  @Environment(\.catbirdTheme) private var catbirdTheme

  private var trimmedName: String {
    name.trimmingCharacters(in: .whitespacesAndNewlines)
  }

  private var displayedTitle: String {
    trimmedName.isEmpty
      ? String(
        localized: "Untitled Circle",
        comment: "Placeholder title in the live Circle preview card before a name is typed."
      )
      : trimmedName
  }

  private var visibleMembers: [AppBskyActorDefs.ProfileViewBasic] {
    Array(selectedMembers.prefix(5))
  }

  private var overflowCount: Int {
    max(0, selectedMembers.count - visibleMembers.count)
  }

  var body: some View {
    Section {
      VStack(alignment: .leading, spacing: Space.md) {
        HStack(alignment: .center, spacing: Space.sm) {
          Text(verbatim: displayedTitle)
            .appFont(AppTextRole.headline)
            .foregroundStyle(trimmedName.isEmpty ? catbirdTheme.text(.tertiary) : catbirdTheme.text(.primary))
            .lineLimit(1)

          Spacer(minLength: Space.xs)

          if isEncrypted {
            CatbirdBadge("End-to-end encrypted", systemImage: "lock.fill", tone: .success)
          } else {
            CatbirdBadge("Private Circle", systemImage: "person.2.fill", tone: .neutral)
          }
        }

        HStack(spacing: Space.sm) {
          if visibleMembers.isEmpty {
            Image(systemName: "person.2.circle")
              .appFont(AppTextRole.title3)
              .foregroundStyle(catbirdTheme.text(.tertiary))
              .accessibilityHidden(true)
            Text(
              "Add people to preview your Circle roster",
              comment: "Empty-roster helper in the live Create Circle preview card."
            )
            .appFont(AppTextRole.caption)
            .foregroundStyle(catbirdTheme.text(.secondary))
          } else {
            HStack(spacing: -Space.sm) {
              ForEach(visibleMembers, id: \.did) { profile in
                CatbirdAvatar(
                  url: profile.finalAvatarURL(),
                  displayName: profile.displayName,
                  handle: profile.handle.description,
                  size: AvatarSize.sm,
                  did: profile.did.didString(),
                  labels: profile.labels
                )
              }
            }
            if overflowCount > 0 {
              CatbirdBadge(Text(verbatim: "+\(overflowCount)"), tone: .neutral)
            }
            Spacer(minLength: Space.xs)
            Text(
              "\(selectedMembers.count)/150 members",
              comment:
                "Member count summary in the live Create Circle preview card — %1$lld is the staged member count."
            )
            .appFont(AppTextRole.caption)
            .monospacedDigit()
            .foregroundStyle(catbirdTheme.text(.secondary))
          }
        }
      }
      .padding(.vertical, Space.xs)
      .accessibilityElement(children: .combine)
    } header: {
      Text("Preview", comment: "Section header for the live Circle identity preview card.")
    }
  }
}
