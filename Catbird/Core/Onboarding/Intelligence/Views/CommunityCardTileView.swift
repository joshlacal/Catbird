import Petrel
import PetrelCatbird
import SwiftUI

/// One public activity group card in Choose Topics, built 100% with Catbird Design System
/// (`Core/UI/Kit/`) tokens and primitives.
struct CommunityCardTileView: View {
  let community: BlueCatbirdIntelDefs.CommunitySummary
  let selectionWeight: Int
  let faces: SceneOnboardingViewModel.SceneCardFaces
  let alreadyFollowingLine: String?
  let onTogglePick: () -> Void
  let onToggleBoost: () -> Void
  let onPeek: () -> Void
  let onAppear: () -> Void

  @Environment(\.catbirdTheme) private var theme

  private var isPicked: Bool { selectionWeight >= 1 }
  private var isBoosted: Bool { selectionWeight >= 2 }

  var body: some View {
    VStack(alignment: .leading, spacing: Space.md) {
      topBar
      pickBody
    }
    .padding(Space.lg)
    .catbirdCard(.panel, radius: .lg)
    .overlay {
      if isPicked {
        Radius.lg.shape.strokeBorder(
          theme.accentChrome,
          lineWidth: Space.hairline
        )
      }
    }
    .catbirdAnimation(Motion.instant, value: selectionWeight)
    .onAppear(perform: onAppear)
  }

  // MARK: - Top Bar

  private var topBar: some View {
    HStack(spacing: Space.xs) {
      CatbirdBadge(
        Text(verbatim: community.sceneTitle),
        systemImage: community.symbolName,
        tone: .accent
      )

      Spacer(minLength: Space.xs)

      Button(action: onPeek) {
        Label("Peek", systemImage: "eye")
      }
      .buttonStyle(.catbird(.muted, size: .sm))
      .accessibilityIdentifier("intel.card.peek.\(community.communityId)")
      .accessibilityLabel(Text("Preview posts for \(community.title)", comment: "Accessibility action to preview posts in a group."))

      Button(action: onToggleBoost) {
        HStack(spacing: Space.xs) {
          Image(systemName: isBoosted ? "heart.fill" : "heart")
          if isBoosted {
            Text(verbatim: "2×")
          }
        }
      }
      .buttonStyle(.catbird(isBoosted ? .primary : .muted, size: .sm))
      .accessibilityIdentifier("intel.card.boost.\(community.communityId)")
      .accessibilityLabel(
        isBoosted
          ? Text("Remove 2× priority for \(community.title)", comment: "Accessibility action to remove 2x weight from a group.")
          : Text("Prioritize \(community.title) 2×", comment: "Accessibility action to double-weight a group.")
      )
    }
  }

  // MARK: - Pick Body

  private var pickBody: some View {
    Button(action: onTogglePick) {
      VStack(alignment: .leading, spacing: Space.sm) {
        Text(community.title)
          .appFont(AppTextRole.headline)
          .foregroundStyle(theme.text(.primary))
          .multilineTextAlignment(.leading)
          .lineLimit(2)

        Text(community.description)
          .appFont(AppTextRole.footnote)
          .foregroundStyle(theme.text(.secondary))
          .multilineTextAlignment(.leading)
          .lineLimit(3)

        if !community.curatedListTags.isEmpty {
          HStack(spacing: Space.xs) {
            ForEach(Array(community.curatedListTags.prefix(3)), id: \.self) { tag in
              CatbirdBadge(
                Text(verbatim: "#\(tag.replacingOccurrences(of: "\\'", with: "'"))"),
                tone: .neutral
              )
            }
          }
        }

        if !faces.isEmpty {
          SceneCardFacesRow(faces: faces)
        }

        if let alreadyFollowingLine {
          Label(alreadyFollowingLine, systemImage: "person.crop.circle.badge.checkmark")
            .appFont(AppTextRole.caption2.weight(.medium))
            .foregroundStyle(theme.text(.secondary))
        }

        footer
      }
      .frame(maxWidth: .infinity, minHeight: ControlHeight.minHitTarget, alignment: .leading)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityLabel(pickAccessibilityLabel)
    .accessibilityValue(
      isBoosted
        ? Text("Prioritized 2×", comment: "Accessibility value when group is 2x-weighted.")
        : (isPicked
          ? Text("Selected", comment: "Accessibility value when group is selected.")
          : Text("Not selected", comment: "Accessibility value when group is not selected."))
    )
    .accessibilityIdentifier("intel.card.\(community.communityId)")
  }

  private var footer: some View {
    HStack(spacing: Space.sm) {
      Label {
        Text("\(community.eligibleCount) accounts", comment: "Count of accounts in an activity group.")
      } icon: {
        Image(systemName: "person.2.fill")
      }
      .appFont(AppTextRole.caption2)
      .foregroundStyle(theme.text(.secondary))

      Spacer()

      HStack(spacing: Space.xs) {
        Image(systemName: isPicked ? "checkmark.circle.fill" : "plus.circle")
        if isBoosted {
          Text("Selected 2×", comment: "Badge label when group is double-weighted.")
        } else if isPicked {
          Text("Selected", comment: "Badge label when group is selected.")
        } else {
          Text("Select", comment: "Button label on group card to select the group.")
        }
      }
      .appFont(AppTextRole.caption.weight(.semibold))
      .foregroundStyle(isPicked ? theme.accentText : theme.text(.secondary))
    }
    .padding(.top, Space.hairline)
  }

  private var pickAccessibilityLabel: String {
    var parts = [community.title, community.description]
    if let followLine = SceneCardFacesRow.accessibilitySummary(for: faces) {
      parts.append(followLine)
    }
    if let alreadyFollowingLine {
      parts.append(alreadyFollowingLine)
    }
    parts.append(String(localized: "\(community.eligibleCount) accounts", comment: "Count of accounts in an activity group."))
    return parts.joined(separator: ". ")
  }
}

// MARK: - Sample Accounts Row

struct SceneCardFacesRow: View {
  let faces: SceneOnboardingViewModel.SceneCardFaces

  @Environment(\.catbirdTheme) private var theme

  var body: some View {
    VStack(alignment: .leading, spacing: Space.xs) {
      Text("Sample accounts")
        .appFont(AppTextRole.caption2.weight(.semibold))
        .foregroundStyle(theme.text(.secondary))

      HStack(spacing: Space.sm) {
        HStack(spacing: -Space.sm) {
          ForEach(faces.profiles) { profile in
            CatbirdAvatar(
              url: profile.avatarURL,
              displayName: profile.displayName,
              handle: profile.handle,
              size: AvatarSize.xs,
              did: profile.did
            )
            .overlay {
              Circle().strokeBorder(theme.surface(.elevated), lineWidth: 1.5)
            }
          }
          ForEach(0..<faces.loadingCount, id: \.self) { _ in
            Circle()
              .fill(theme.surface(.card))
              .frame(width: AvatarSize.xs, height: AvatarSize.xs)
              .overlay {
                Circle().strokeBorder(theme.border(.subtle), lineWidth: 1)
              }
          }
        }

        if let lead = faces.profiles.first {
          Text(leadNames(startingWith: lead))
            .appFont(AppTextRole.caption2)
            .foregroundStyle(theme.text(.secondary))
            .lineLimit(1)
        }
      }
    }
  }

  private func leadNames(startingWith lead: HydratedRecommendedProfile) -> String {
    let others = faces.profiles.count - 1
    return others > 0
      ? String(
        localized: "\(lead.displayName) and \(others) more",
        comment: "Summary of sample accounts on a group card — %1$@ is lead account name, %2$lld is additional count."
      )
      : lead.displayName
  }

  nonisolated static func accessibilitySummary(for faces: SceneOnboardingViewModel.SceneCardFaces) -> String? {
    let names = faces.profiles.map(\.displayName)
    guard let last = names.last else { return nil }
    guard names.count > 1 else {
      return String(
        localized: "Includes \(last)",
        comment: "Accessibility summary naming 1 sample account in this group — variable is display name."
      )
    }
    let leadingNames = names.dropLast().joined(separator: ", ")
    return String(
      localized: "Includes \(leadingNames) and \(last)",
      comment: "Accessibility summary naming sample accounts in this group — %1$@ is comma-separated leading names, %2$@ is final name."
    )
  }
}
