import AppIntents
import OSLog
import Petrel
import SwiftUI

/// Enhanced row view for displaying profile information in search results
struct ProfileRowView: View {
    let profile: ProfileDisplayable
  @Binding var path: CatbirdNavigationPath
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
    private let logger = Logger(subsystem: "blue.catbird", category: "ProfileRowView")
    
    private enum ViewerStatus {
        case unknown
        case notFollowing
        case following
        case blocking
    }

  init(profile: ProfileDisplayable, path: Binding<CatbirdNavigationPath>) {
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
            HStack(alignment: .top, spacing: Space.md) {
                // Profile avatar
                AsyncProfileImage(
                    url: avatarURL,
                    size: AvatarSize.lg,
                    did: didString,
                    labels: labels
                )

                // Profile info
                VStack(alignment: .leading, spacing: 2) {
                    nameLine
                    handleLine
                    descriptionText
                }
                .frame(minHeight: AvatarSize.lg, alignment: .top)

                Spacer(minLength: Space.sm)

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
        .padding(.vertical, Space.md)
        .padding(.horizontal, Space.lg)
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
        // Pronouns sit on the name's baseline; the badges stay centered on the name.
        HStack(alignment: .nameBaseline, spacing: Space.xs) {
            HStack(spacing: Space.xs) {
                Text(primaryName)
                    .appFont(AppTextRole.headline)
                    .fontWeight(.semibold)
                    .lineLimit(1)
                    .nameBaselineAnchor()

                if let badgeKind = VerificationBadge.kind(for: profile.verification, did: profile.did) {
                    VerificationBadgeView(kind: badgeKind)
                        .appFont(AppTextRole.subheadline)
                }
                if AutomationBadge.isSelfDeclared(labels: labels, authorDID: profile.did) {
                    AutomationBadgeView()
                        .layoutPriority(1)
                }
            }

            if let pronouns = profile.pronouns, !pronouns.isEmpty {
                Text(pronouns)
                    .appFont(AppTextRole.caption)
                    .foregroundColor(.secondary)
                    .textScale(.secondary)
                    .lineLimit(1)
                    .nameBaselineAnchor()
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
                            let didUnblock = try await appState.unblock(did: didString)
                            if !didUnblock {
                                optimisticStatus = previous
                            }
                        } catch {
                            optimisticStatus = previous
                            logger.error("Error unblocking \(didString): \(error.localizedDescription)")
                            appState.toastManager.showError(
                                error,
                                action: String(
                                    localized: "unblock this account",
                                    comment: "Action phrase when unblocking an account fails."
                                )
                            )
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
                        let didUnfollow = try await appState.unfollow(did: didString)
                        if !didUnfollow {
                            optimisticStatus = previous
                        }
                    } catch {
                        optimisticStatus = previous
                        logger.error("Error unfollowing \(didString): \(error.localizedDescription)")
                        appState.toastManager.showError(
                            error,
                            action: String(
                                localized: "unfollow this account",
                                comment: "Action phrase when unfollowing an account fails."
                            )
                        )
                    }
                }
            }
            
        case .notFollowing, .unknown:
            FollowButton(state: .notFollowing, size: .compact) {
                Task {
                    let previous = effectiveStatus
                    optimisticStatus = .following
                    do {
                        let didFollow = try await appState.follow(did: didString)
                        if !didFollow {
                            optimisticStatus = previous
                        }
                    } catch {
                        optimisticStatus = previous
                        logger.error("Error following \(didString): \(error.localizedDescription)")
                        appState.toastManager.showError(
                            error,
                            action: String(
                                localized: "follow this account",
                                comment: "Action phrase when following an account fails."
                            )
                        )
                    }
                }
            }
        }
    }
}

#if DEBUG
#Preview("Profile Row") {
  AsyncPreviewDataContent { appState in
    await PreviewData.myProfile(from: appState)
  } content: { _, profile in
    NavigationStack {
      List {
          ProfileRowView(profile: profile, path: .constant(CatbirdNavigationPath()))
      }
    }
  }
}
#endif
