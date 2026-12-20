import Petrel
import SwiftUI

// MARK: - Profile Avatar View

struct ChatProfileAvatarView: View {
  let profile: ChatBskyActorDefs.ProfileViewBasic?
  let size: CGFloat

  @Environment(\.catbirdTheme) private var theme

  /// Resolves the avatar source through `CatbirdAvatar.source` before any image
  /// request is built so moderated or concealed chat profiles make zero network requests.
  static func source(
    for profile: ChatBskyActorDefs.ProfileViewBasic?,
    sizeInPoints: CGFloat,
    displayScale: CGFloat,
    policy: ModerationPolicy
  ) -> CatbirdAvatar.Source {
    CatbirdAvatar.source(
      url: profile?.finalAvatarURL(),
      sizeInPoints: sizeInPoints,
      displayScale: displayScale,
      did: profile?.moderationDID,
      labels: profile?.moderationLabels,
      policy: policy
    )
  }

  var body: some View {
    let avatarURL = profile?.finalAvatarURL()
    let profileKey = "\(profile?.moderationDID ?? "nil"):\(avatarURL?.absoluteString ?? "nil")"

    CatbirdAvatar(
      url: avatarURL,
      displayName: profile?.displayName,
      handle: profile?.handle.description,
      size: size,
      shape: .circle,
      did: profile?.moderationDID,
      labels: profile?.moderationLabels
    )
    .id(profileKey)
    .overlay(Circle().stroke(theme.border(.subtle), lineWidth: 1))
  }
}

#Preview("ChatProfileAvatarView") {
  HStack(spacing: Space.lg) {
    ChatProfileAvatarView(profile: nil, size: AvatarSize.md)
    ChatProfileAvatarView(profile: nil, size: AvatarSize.xl)
  }
  .padding(Space.screenMargin)
}
