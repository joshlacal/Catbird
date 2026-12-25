import SwiftUI
import Petrel
import NukeUI

/// Profile row view specifically designed for chat contacts
struct ChatProfileRowView: View {
    let profile: ProfileDisplayable
    var isStartingConversation: Bool = false
    var showMessageIcon: Bool = true
    var requiresBlueskyMessageability: Bool = true
    var onSelect: (() -> Void)?

    @Environment(AppState.self) private var appState
  @Environment(\.catbirdTheme) private var theme
    @State private var isMessageable: Bool?
    @State private var isCheckingAvailability: Bool = false

    private var isSelfOrBlocked: Bool {
        if profile.did.didString() == appState.userDID { return true }
        if let profileView = profile as? AppBskyActorDefs.ProfileView {
            return profileView.viewer?.blocking != nil || profileView.viewer?.blockedBy == true
        }
        if let profileViewBasic = profile as? AppBskyActorDefs.ProfileViewBasic {
            return profileViewBasic.viewer?.blocking != nil || profileViewBasic.viewer?.blockedBy == true
        }
        if let chatProfile = profile as? ChatBskyActorDefs.ProfileViewBasic {
            return chatProfile.viewer?.blocking != nil || chatProfile.viewer?.blockedBy == true
        }
        return true
    }

    private var canSelect: Bool {
        !isSelfOrBlocked && (!requiresBlueskyMessageability || isMessageable != false)
    }

    var body: some View {
        Button {
            onSelect?()
        } label: {
      HStack(spacing: Space.md) {
                // Avatar
                AsyncProfileImage(
          url: profile.finalAvatarURL(),
          displayName: profile.displayName,
          handle: profile.handle.description,
          size: AvatarSize.lg,
          did: profile.did.didString(),
          labels: extractLabels(from: profile)
                )

        VStack(alignment: .leading, spacing: Space.hairline) {
          HStack(spacing: Space.xs) {
                        Text(verbatim: profile.displayName?.isEmpty == false ? profile.displayName ?? "" : profile.handle.description)
                            .appFont(AppTextRole.headline)
            .foregroundStyle(theme.text(canSelect ? .primary : .secondary))
                            .lineLimit(1)
                            .truncationMode(.tail)

                        if let badgeKind = VerificationBadge.kind(
                            for: profile.verification,
                            did: profile.did
                        ) {
                            VerificationBadgeView(kind: badgeKind)
                                .appFont(AppTextRole.caption)
                        }
                    }

          HStack(spacing: Space.xs) {
                        Text(verbatim: "@\(profile.handle.description)")
                            .appFont(AppTextRole.subheadline)
              .foregroundStyle(theme.text(.secondary))
                            .lineLimit(1)

                        if requiresBlueskyMessageability && isMessageable == false {
                            Text("· Can’t be messaged")
                                .appFont(AppTextRole.caption)
                .foregroundStyle(theme.text(.secondary))
                                .lineLimit(1)
                        }
                    }
                }

                Spacer()

                if isStartingConversation {
                    ProgressView()
            .padding(.trailing, Space.xs)
                } else if isCheckingAvailability {
                    ProgressView()
            .controlSize(.small)
            .padding(.trailing, Space.xs)
                } else if showMessageIcon && canSelect {
                    Image(systemName: "message")
            .foregroundStyle(theme.accentChrome)
                } else if !canSelect {
                    Image(systemName: "person.crop.circle.badge.xmark")
            .foregroundStyle(theme.text(.secondary))
                        .appFont(AppTextRole.caption)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(isStartingConversation || !canSelect)
        .task {
            if requiresBlueskyMessageability { await checkMessageability() }
        }
    }

    /// Checks if the user can be messaged using authoritative server-side check
    private func checkMessageability() async {
        let localCheck = await performLocalMessageabilityCheck()
        if let localCheck {
            isMessageable = localCheck
            return
        }
        await performServerMessageabilityCheck()
    }
    
    /// Performs local heuristic check for obvious non-messageability cases
    private func performLocalMessageabilityCheck() async -> Bool? {
        let chatSetting: String
        let viewerStatePresent: Bool
        let profileFollowsMe: Bool

        if let profileView = profile as? AppBskyActorDefs.ProfileView {
            if profileView.viewer?.blocking != nil || profileView.viewer?.blockedBy == true {
                return false
            }
            chatSetting = profileView.associated?.chat?.allowIncoming ?? "all"
            viewerStatePresent = profileView.viewer != nil
            profileFollowsMe = profileView.viewer?.followedBy != nil
        } else if let profileViewBasic = profile as? AppBskyActorDefs.ProfileViewBasic {
            if profileViewBasic.viewer?.blocking != nil || profileViewBasic.viewer?.blockedBy == true {
                return false
            }
            chatSetting = profileViewBasic.associated?.chat?.allowIncoming ?? "all"
            viewerStatePresent = profileViewBasic.viewer != nil
            profileFollowsMe = profileViewBasic.viewer?.followedBy != nil
        } else if let chatProfile = profile as? ChatBskyActorDefs.ProfileViewBasic {
            if chatProfile.chatDisabled == true || chatProfile.viewer?.blocking != nil || chatProfile.viewer?.blockedBy == true {
                return false
            }
            chatSetting = chatProfile.associated?.chat?.allowIncoming ?? "all"
            viewerStatePresent = chatProfile.viewer != nil
            profileFollowsMe = chatProfile.viewer?.followedBy != nil
        } else {
            return nil
        }

        switch chatSetting {
        case "all":
            return true
        case "none":
            return false
        case "following":
            if viewerStatePresent {
                return profileFollowsMe
            }
            // Viewer state missing: check the account-scoped relationship cache.
            if let client = appState.atProtoClient,
               let actorDid = try? DID(didString: await client.getDid()),
               let targetDid = try? DID(didString: profile.did.didString()),
               let info = try? await appState.graphManager.getRelationship(actor: actorDid, target: targetDid) {
                return info.followedBy
            }
            return false
        default:
            return nil
        }
    }
    
    /// Performs authoritative server-side messageability check
    private func performServerMessageabilityCheck() async {
        let currentUserDID = appState.userDID
        guard !currentUserDID.isEmpty else {
            return
        }
        
        // Extract profile DID
        let profileDID: String
        if let profileView = profile as? AppBskyActorDefs.ProfileView {
            profileDID = profileView.did.didString()
        } else if let profileViewBasic = profile as? AppBskyActorDefs.ProfileViewBasic {
            profileDID = profileViewBasic.did.didString()
        } else if let chatProfile = profile as? ChatBskyActorDefs.ProfileViewBasic {
            profileDID = chatProfile.did.didString()
        } else {
            isMessageable = false
            return
        }
        
        // Don't check messaging yourself
        if profileDID == currentUserDID {
            isMessageable = false
            return
        }
        
        isCheckingAvailability = true
        
        // Use the authoritative server check (cached per person)
        let canChat = await appState.chatManager.canMessage(members: [currentUserDID, profileDID])
        
        isCheckingAvailability = false
        // A cancelled or failed check is "unknown", not "restricted"
        guard !Task.isCancelled, let canChat else { return }
        isMessageable = canChat
    }

    
    private func extractLabels(from profile: any ProfileDisplayable) -> [ComAtprotoLabelDefs.Label]? {
        (profile as? any ModerationAccountSubject)?.moderationLabels
    }
}

// MARK: - Preview
#if DEBUG
#Preview {
  AsyncPreviewContent { appState in
    VStack {
            // Placeholder for preview
            Text(verbatim: "ChatProfileRowView Preview")
                .padding()
        }
  }
}
#endif
