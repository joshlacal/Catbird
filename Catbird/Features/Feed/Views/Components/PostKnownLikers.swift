import Petrel
import SwiftUI

/// A viewer-specific preview from the hydrated post. Never use the unfiltered
/// total to infer more names, fetch profiles, or reveal who was moderated.
struct PostKnownLikers: Equatable, Sendable {
  struct Actor: Identifiable, Equatable, Sendable {
    let id: String
    let name: String
    let avatarURL: URL?
  }

  let actors: [Actor]

  init?(_ source: AppBskyFeedDefs.KnownLikers?, policy: ModerationPolicy) {
    guard let source, !source.actors.isEmpty, policy.isConfirmed,
      policy.accountDID != nil
    else { return nil }
    var visible: [Actor] = []
    // The feed Lexicon supplies at most five accounts. Three visible avatars fit the row.
    for profile in source.actors.prefix(5) {
      let did = profile.did.didString()
      guard profile.viewer?.blockedBy != true, profile.viewer?.blocking == nil,
        profile.viewer?.blockingByList == nil, profile.viewer?.muted != true,
        !visible.contains(where: { $0.id == did })
      else { continue }

      let decision = policy.decide(profile: profile)
      guard !decision.ui(.profileList).filter else { continue }
      let name = decision.ui(.displayName).blur ? nil : Self.displayName(profile.displayName)
      let url = decision.ui(.avatar).blur ? nil : profile.avatar.flatMap { URL(string: $0.uriString()) }
      visible.append(Actor(id: did, name: name ?? "@\(profile.handle)", avatarURL: url))
      if visible.count == 3 { break }
    }
    guard !visible.isEmpty else { return nil }
    actors = visible
  }

  private static func displayName(_ raw: String?) -> String? {
    guard let raw else { return nil }
    // Keep the surrounding attribution legible even if the name contains bidi
    // controls or a pasted verification check mark. Preserve emoji joiners.
    let scalars = raw.unicodeScalars.filter { scalar in
      !scalar.properties.isBidiControl && scalar.properties.generalCategory != .control
        && !"✅✓✔☑".unicodeScalars.contains(scalar)
    }
    let name = String(scalars).split(whereSeparator: \.isWhitespace).joined(separator: " ")
    guard
      name.unicodeScalars.contains(where: {
        !$0.properties.isWhitespace && !$0.properties.isDefaultIgnorableCodePoint
      })
    else { return nil }
    return name
  }

  func label(locale: Locale = .current) -> String {
    if actors.count > 1 {
      return String(
        localized: "Liked by \(actors[0].name) and \(actors[1].name)",
        locale: locale, comment: "Attribution for two people the viewer follows who liked this post."
      )
    }
    return String(
      localized: "Liked by \(actors[0].name)",
      locale: locale, comment: "Attribution for a person the viewer follows who liked this post."
    )
  }
}

/// The same preview on the expanded post and hosted feed rows.
struct PostKnownLikersView: View {
  let likers: PostKnownLikers
  let postURI: String
  @Binding var path: CatbirdNavigationPath
  @Environment(\.catbirdTheme) private var theme
  @Environment(\.locale) private var locale

  var body: some View {
    Button {
      path.append(NavigationDestination.postLikes(postURI))
    } label: {
      HStack(spacing: Space.sm) {
        HStack(spacing: -Space.sm) {
          ForEach(likers.actors) { actor in
            CatbirdAvatar(url: actor.avatarURL, displayName: actor.name, size: AvatarSize.xs, did: actor.id)
              .background {
                Circle().padding(-Space.hairline).blendMode(.destinationOut)
              }
          }
        }
        .compositingGroup()
        .accessibilityHidden(true)
        Text(verbatim: likers.label(locale: locale))
          .appFont(AppTextRole.caption)
          .foregroundStyle(theme.text(.secondary))
          .multilineTextAlignment(.leading)
          .lineLimit(2)
      }
      .frame(maxWidth: .infinity, minHeight: ControlHeight.minHitTarget, alignment: .leading)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityIdentifier("post.knownLikers")
    .accessibilityHint("Shows who liked this post")
    .contextMenu { profileButtons }
    .accessibilityActions { profileButtons }
  }

  @ViewBuilder
  private var profileButtons: some View {
    ForEach(likers.actors) { actor in
      Button {
        path.append(NavigationDestination.profile(actor.id))
      } label: {
        Label("View profile of \(actor.name)", systemImage: "person")
      }
    }
  }
}
