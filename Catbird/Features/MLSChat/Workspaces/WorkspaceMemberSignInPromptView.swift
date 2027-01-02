import SwiftUI

/// Shown when the user opens Chat while `"Acting as @group via @member"` and `@member` is NOT
/// signed in on this device. Keeps Chat closed and names `@member` clearly without raw DIDs.
struct WorkspaceMemberSignInPromptView: View {
  let resolution: WorkspaceSessionIdentityResolution
  let onSignInAsMember: () -> Void
  let onSwitchAccount: () -> Void

  @Environment(\.catbirdTheme) private var theme

  var body: some View {
    ScrollView {
      VStack(spacing: Space.lg) {
        CatbirdKindMark(systemImage: "person.badge.key.fill", hue: .pond, size: AvatarSize.xl)

        VStack(spacing: Space.sm) {
          Text("Sign In to Use Encrypted Chat", comment: "Title when group session approving member is missing.")
            .appFont(AppTextRole.prominentHeading)
            .foregroundStyle(theme.text(.primary))
            .multilineTextAlignment(.center)
            .accessibilityAddTraits(.isHeader)

          if let actingBanner = resolution.actingAsBannerLabel {
            CatbirdBadge(Text(verbatim: actingBanner), systemImage: "person.2.fill", tone: .info, wraps: true)
          }

          Text(
            "Group accounts never hold encryption keys directly. Sign in as \(resolution.memberDisplayLabel) on this device to open workspace channels and direct messages.",
            comment: "Explanation shown when acting as a group whose approving member is not signed in."
          )
          .appFont(AppTextRole.body)
          .foregroundStyle(theme.text(.secondary))
          .multilineTextAlignment(.center)
        }

        VStack(spacing: Space.sm) {
          Button(action: onSignInAsMember) {
            Text(
              "Sign In as \(resolution.memberDisplayLabel)",
              comment: "Primary CTA to sign in with the approving personal member account."
            )
          }
          .buttonStyle(.catbird(.primary, size: .lg, fullWidth: true))
          .accessibilityIdentifier("workspaces.groupSession.signInMember")

          Button(action: onSwitchAccount) {
            Text("Switch Account", comment: "Secondary CTA to open the account switcher.")
          }
          .buttonStyle(.catbird(.tonal, size: .md, fullWidth: true))
          .accessibilityIdentifier("workspaces.groupSession.switchAccount")
        }
      }
      .padding(Space.x3l)
      .frame(maxWidth: .infinity)
    }
    .background(theme.surface(.canvas))
    .accessibilityIdentifier("workspaces.groupSession.signInPrompt")
  }
}
