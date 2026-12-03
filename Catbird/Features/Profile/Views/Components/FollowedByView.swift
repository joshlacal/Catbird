import Petrel
import SwiftUI

/// The "Followed by …" row under another user's profile information: up to three
/// stacked avatars of followers the viewer also follows, beside a summary that
/// opens the full known-followers list.
struct FollowedByView: View {
  let knownFollowers: [AppBskyActorDefs.ProfileView]
  /// Total number of followers the viewer also follows (may exceed the loaded page).
  let knownFollowersTotal: Int
  let totalFollowersCount: Int
  let profileDID: String
  @Environment(\.catbirdTheme) private var theme
  @Environment(\.locale) private var locale
  @Binding var path: NavigationPath

  private let maxAvatarsToShow = 3

  var body: some View {
    if !knownFollowers.isEmpty {
      Button {
        path.append(ProfileNavigationDestination.knownFollowers(profileDID))
      } label: {
        // The avatars and the summary sit as two blocks, centred on each other, so
        // a two-line summary reads as one column beside the stack.
        HStack(alignment: .center, spacing: Space.md) {
          avatarStack
          summaryColumn
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, Space.md)
        .padding(.vertical, Space.sm)
        .frame(minHeight: ControlHeight.minHitTarget)
        // Blocks the row off as one tappable unit in the accent wash.
        .catbirdCard(.notice(.accent))
        .contentShape(Radius.md.shape)
      }
      .buttonStyle(.plain)
      .padding(.top, Space.md)
      .accessibilityHint(Text("Shows followers you know", comment: "Accessibility hint for the mutual followers summary row on a profile."))
    }
  }

  // MARK: - Avatars

  private var avatarStack: some View {
    HStack(spacing: -Space.sm) {
      ForEach(Array(knownFollowers.prefix(maxAvatarsToShow).enumerated()), id: \.element.did) { index, follower in
        CatbirdAvatar(
          url: follower.avatar.flatMap { URL(string: $0.uriString()) },
          displayName: follower.displayName,
          handle: follower.handle.description,
          size: AvatarSize.xs,
          did: follower.did.didString(),
          labels: follower.labels
        )
        // Erases a ring from the avatar it overlaps, so the gap shows the row's
        // background (the accent wash) in every theme and contrast setting.
        .background {
          Circle()
            .padding(-Space.hairline)
            .blendMode(.destinationOut)
        }
        .zIndex(Double(maxAvatarsToShow - index))
      }
    }
    .compositingGroup()
    .accessibilityHidden(true)
  }

  // MARK: - Summary

  private var summaryColumn: some View {
    let summary = self.summary
    return VStack(alignment: .leading, spacing: 0) {
      Text(summary.lead)
        .lineLimit(2)
      if let tail = summary.tail {
        Text(tail)
      }
    }
    .appFont(AppTextRole.caption)
    .foregroundStyle(theme.text(.secondary))
    .multilineTextAlignment(.leading)
    .fixedSize(horizontal: false, vertical: true)
  }

  /// The summary split where it should break: the names lead, and the
  /// "and N others you follow" count always starts its own line.
  struct Summary: Equatable {
    let lead: String
    let tail: String?
  }

  private var summary: Summary {
    Self.summary(
      names: knownFollowers.prefix(2).map(Self.name(for:)),
      total: max(knownFollowersTotal, knownFollowers.count),
      locale: locale
    )
  }

  static func summary(names: [String], total: Int, locale: Locale) -> Summary {
    switch total {
    case 1:
      if let first = names.first {
        return Summary(
          lead: String(
            localized: "Followed by \(first)",
            locale: locale,
            comment: "Profile mutual followers summary for 1 person — %1$@ is the follower's display name or @handle."
          ),
          tail: nil
        )
      }
      return Summary(
        lead: String(
          localized: "Followed by someone you follow",
          locale: locale,
          comment: "Profile mutual followers summary when followed by 1 person you follow whose name is unavailable."
        ),
        tail: nil
      )
    case 2 where names.count == 2:
      return Summary(
        lead: String(
          localized: "Followed by \(names[0]) and \(names[1])",
          locale: locale,
          comment: "Profile mutual followers summary for 2 people — %1$@ is the first follower's name, %2$@ is the second follower's name."
        ),
        tail: nil
      )
    default:
      guard let first = names.first else {
        return Summary(
          lead: String(
            localized: "Followed by \(total) people you follow",
            locale: locale,
            comment: "Profile mutual followers summary when names are unavailable — %1$lld is the count of mutual followers."
          ),
          tail: nil
        )
      }
      let lead =
        names.count == 2
        ? String(
          localized: "Followed by \(names[0]), \(names[1])",
          locale: locale,
          comment: "First line of the profile mutual followers summary, followed by a second line with the remaining count — %1$@ is the first follower's name, %2$@ is the second follower's name."
        )
        : String(
          localized: "Followed by \(first)",
          locale: locale,
          comment: "Profile mutual followers summary for 1 person — %1$@ is the follower's display name or @handle."
        )
      return Summary(lead: lead, tail: othersPhrase(max(1, total - names.count), locale: locale))
    }
  }

  /// "and N others you follow" with non-breaking spaces, so it wraps as one
  /// unit and never splits mid-phrase.
  private static func othersPhrase(_ others: Int, locale: Locale) -> String {
    let phrase =
      others == 1
      ? String(
        localized: "and 1 other you follow",
        locale: locale,
        comment: "Second line of the profile mutual followers summary when exactly one more mutual follower remains."
      )
      : String(
        localized: "and \(others) others you follow",
        locale: locale,
        comment: "Second line of the profile mutual followers summary — %1$lld is the count of additional mutual followers."
      )
    return phrase.replacingOccurrences(of: " ", with: "\u{00A0}")
  }

  private static func name(for follower: AppBskyActorDefs.ProfileView) -> String {
    if let displayName = follower.displayName?.trimmingCharacters(in: .whitespacesAndNewlines), !displayName.isEmpty {
      return displayName
    }
    return "@\(follower.handle.description)"
  }
}
