import AppIntents
import SwiftUI
import Petrel

/// Enhanced row view for displaying profile information in search results
struct ProfileRowView: View {
    let profile: ProfileDisplayable
    @Binding var path: NavigationPath
    private let didString: String
    private let avatarURL: URL?
    private let labels: [ComAtprotoLabelDefs.Label]?
    private let initialStatus: ViewerStatus
    private let showsFollowsBadge: Bool
    private let descriptionString: String?
    private let primaryName: String

    @Environment(AppState.self) private var appState
    @Environment(\.moderationPolicy) private var moderationPolicy
    @State private var optimisticStatus: ViewerStatus?
    @State private var showUnblockConfirmation = false
    
    private enum ViewerStatus {
        case unknown
        case notFollowing
        case following
        case blocking
    }

    init(profile: ProfileDisplayable, path: Binding<NavigationPath>) {
        self.profile = profile
        self._path = path
        self.didString = profile.did.didString()
        self.avatarURL = profile.finalAvatarURL()
        self.labels = (profile as? any ModerationAccountSubject)?.moderationLabels

        let display = profile.displayName ?? ""
        self.primaryName = display.isEmpty ? "@\(profile.handle)" : display

        var viewer: AppBskyActorDefs.ViewerState?
        var desc: String?
        if let profileView = profile as? AppBskyActorDefs.ProfileView {
            viewer = profileView.viewer
            desc = profileView.description
        } else if let profileViewBasic = profile as? AppBskyActorDefs.ProfileViewBasic {
            viewer = profileViewBasic.viewer
        } else if let profileViewDetailed = profile as? AppBskyActorDefs.ProfileViewDetailed {
            viewer = profileViewDetailed.viewer
            desc = profileViewDetailed.description
        }
        self.descriptionString = (desc?.isEmpty == false) ? desc : nil
        self.showsFollowsBadge = viewer?.followedBy != nil
        if let viewer {
            if viewer.blocking != nil {
                self.initialStatus = .blocking
            } else if viewer.following != nil {
                self.initialStatus = .following
            } else {
                self.initialStatus = .notFollowing
            }
        } else {
            self.initialStatus = .notFollowing
        }
    }

    private var isSelf: Bool {
        didString == appState.userDID
    }

    private var effectiveStatus: ViewerStatus {
        optimisticStatus ?? initialStatus
    }
    
    var body: some View {
        Button(action: {
            path.append(NavigationDestination.profile(didString))
        }) {
            HStack(alignment: .top, spacing: DesignTokens.Spacing.base) {
                // Profile avatar
                AsyncProfileImage(
                    url: avatarURL,
                    size: DesignTokens.Size.avatarLG,
                    did: didString,
                    labels: labels
                )

                // Profile info
                VStack(alignment: .leading, spacing: 2) {
                    nameLine
                    handleLine
                    descriptionText
                }
                .frame(minHeight: DesignTokens.Size.avatarLG, alignment: .top)

                Spacer(minLength: DesignTokens.Spacing.sm)

                // Follow button if logged in and not self
                if appState.isAuthenticated && !isSelf {
                    followButton()
                        .padding(.top, 2)
                }
            }
            .foregroundColor(.primary)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.vertical, DesignTokens.Spacing.base)
        .padding(.horizontal, DesignTokens.Spacing.lg)
        .entityContext(
          EntityIdentifier(for: ProfileEntity.self, identifier: didString))
        .task(id: didString, priority: .utility) {
            // The persisted resolution store carries the avatar URL, so an
            // author whose avatar stays a placeholder is not seeded (as the
            // feed row does for post authors).
            if !moderationPolicy.concealsAvatar(did: didString, labels: labels) {
                await ProfileEntityStore.shared.store(ProfileEntity(displayable: profile))
            }
        }
        .onChange(of: profile.did) { _, _ in
            optimisticStatus = nil
        }
    }
    
    // MARK: - Header lines

    @ViewBuilder
    private var nameLine: some View {
        HStack(spacing: 4) {
            Text(primaryName)
                .appFont(AppTextRole.headline)
                .fontWeight(.semibold)
                .lineLimit(1)

            if let badgeKind = VerificationBadge.kind(for: profile.verification, did: profile.did) {
                VerificationBadgeView(kind: badgeKind)
                    .appFont(AppTextRole.subheadline)
            }
            if AutomationBadge.isSelfDeclared(labels: labels, authorDID: profile.did) {
                AutomationBadgeView()
                    .layoutPriority(1)
            }

            if let pronouns = profile.pronouns, !pronouns.isEmpty {
                Text(pronouns)
                    .appFont(AppTextRole.caption)
                    .foregroundColor(.secondary)
                    .textScale(.secondary)
                    .padding(.vertical, 1)
                    .padding(.horizontal, 5)
                    .background(
                        Capsule()
                            .fill(Color.secondary.opacity(0.12))
                    )
                    .lineLimit(1)
            }
        }
    }

    @ViewBuilder
    private var handleLine: some View {
        HStack(spacing: 6) {
            Text(verbatim: "@\(profile.handle)")
                .appFont(AppTextRole.subheadline)
                .foregroundColor(.secondary)
                .lineLimit(1)

            if showsFollowsBadge {
                FollowsBadgeView()
            }
        }
    }

    @ViewBuilder
    private var descriptionText: some View {
        if let descriptionString {
            Text(descriptionString)
                .multilineTextAlignment(.leading)
                .appFont(AppTextRole.subheadline)
                .fontWeight(.regular)
                .foregroundColor(.secondary)
                .padding(.top, 4)
                .lineLimit(3)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // Follow button with appropriate state
    @ViewBuilder
    private func followButton() -> some View {
        switch effectiveStatus {
        case .blocking:
            Button {
                showUnblockConfirmation = true
            } label: {
                Text(LocalizedStringResource("Unblock", comment: "Button to unblock a blocked user account"))
            }
            .buttonStyle(.catbird(.destructive, size: .sm))
            .accessibilityHint(Text("You blocked this account", comment: "Accessibility hint on unblock button in profile search row"))
            .confirmationDialog(
                Text(
                    "Unblock @\(profile.handle.description)?",
                    comment: "Confirmation dialog title to unblock a user — variable is the user's handle"
                ),
                isPresented: $showUnblockConfirmation,
                titleVisibility: .visible
            ) {
                Button(role: .destructive) {
                    Task {
                        let previous = effectiveStatus
                        optimisticStatus = .notFollowing
                        do {
                            _ = try await appState.unblock(did: didString)
                        } catch {
                            optimisticStatus = previous
                        }
                    }
                } label: {
                    Text("Unblock", comment: "Destructive confirmation action to unblock an account")
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("They’ll be able to see your posts and interact with you again.")
            }
            
        case .following:
            FollowButton(state: .following, size: .compact) {
                Task {
                    let previous = effectiveStatus
                    optimisticStatus = .notFollowing
                    do {
                        _ = try await appState.unfollow(did: didString)
                    } catch {
                        optimisticStatus = previous
                    }
                }
            }
            
        case .notFollowing, .unknown:
            FollowButton(state: .notFollowing, size: .compact) {
                Task {
                    let previous = effectiveStatus
                    optimisticStatus = .following
                    do {
                        _ = try await appState.follow(did: didString)
                    } catch {
                        optimisticStatus = previous
                    }
                }
            }
        }
    }
}

#Preview("Profile Row") {
  AsyncPreviewDataContent { appState in
    await PreviewData.myProfile(from: appState)
  } content: { _, profile in
    NavigationStack {
      List {
        ProfileRowView(profile: profile, path: .constant(NavigationPath()))
      }
    }
  }
}
