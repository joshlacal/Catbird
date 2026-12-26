import CatbirdShared
import Combine
import Foundation
import NukeUI
import OSLog
import Petrel
import SwiftUI
#if os(iOS)
import UIKit
#elseif os(macOS)
import AppKit
#endif

struct ProfileHeader: View {
    let profile: AppBskyActorDefs.ProfileViewDetailed
    let viewModel: ProfileViewModel
    let appState: AppState
    @Binding var isEditingProfile: Bool
  @Binding var path: CatbirdNavigationPath
  // periphery:ignore - part of the initializer every profile screen passes.
    let screenWidth: CGFloat
    let hideAvatar: Bool
    var requestUnblock: (@MainActor () -> Void)? = nil
    var onSuggestedFollowsLoaded: (@MainActor ([AppBskyActorDefs.ProfileView]) -> Void)? = nil
    var onSelectPostsTab: (@MainActor () -> Void)? = nil
    
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.catbirdTheme) private var theme
    @Environment(\.moderationPolicy) private var moderationPolicy
    @Environment(\.displayScale) private var displayScale

    private static let bioLinkDetector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)
    private static let bioHandleRegex = try? NSRegularExpression(pattern: "(?<![\\w@])@[A-Za-z0-9][A-Za-z0-9.-]*", options: [.caseInsensitive])

    static func validatedWebsiteURL(from rawWebsite: String?) -> URL? {
        URLSchemePolicy.validatedWebURL(from: rawWebsite)
    }
    /// What the Follow button shows. It flips on tap; `viewModel.followWrites` keeps it from
    /// flipping back while the write and the AppView catch up.
    @State private var localIsFollowing = false
    @State private var localActivitySubscription: AppBskyNotificationDefs.ActivitySubscription?
    @State private var isActivitySubscriptionLoading = false
    @State private var activitySubscriptionError: String?
    @State private var isShowingProfileImageViewer = false
    #if os(iOS)
    @Environment(MediaZoomCoordinator.self) private var environmentMediaZoom: MediaZoomCoordinator?
    @State private var avatarZoomScopeID = UUID().uuidString

    private var resolvedMediaZoom: MediaZoomCoordinator {
        environmentMediaZoom ?? .shared
    }

    private var avatarZoomID: String {
        MediaViewerItem.itemID(scopeID: avatarZoomScopeID, index: 0)
    }
    #endif
    @State private var verificationInfoKind: VerificationBadgeKind?
    @State private var showUnfollowConfirmation = false
    @State private var showingAccountLabels = false
    @State private var selectedAccountLabelID: String?
    @State private var chatOpeningTask: Task<Void, Never>?
    @State private var isOpeningChat = false
    @State private var chatOpenError: String?
    @State private var chatOperationID: UUID?
    @Environment(SceneNavigationContext.self) private var sceneContext
    #if os(macOS)
    @Namespace private var imageTransition
    #endif
    private let verticalSpacing: CGFloat = Space.md
    private let avatarSize: CGFloat = AvatarSize.xxl
    
    private let logger = Logger(subsystem: "blue.catbird", category: "ProfileHeader")
    
    var body: some View {
        ZStack(alignment: .topLeading) {
            profileInfoContent
                .padding(.top, hideAvatar ? verticalSpacing : Space.sm)

            if !hideAvatar {
                avatarView
                    .overlay(alignment: .bottom) {
                        liveStatusBadgeOverlay
                    }
                    .offset(y: -avatarSize / 2)
            }
        }
        .modifier(macOSProfileAvatarSheetModifier)
        .onChange(of: isAvatarConcealed) { _, isConcealed in
            if isConcealed {
                isShowingProfileImageViewer = false
                #if os(iOS)
                resolvedMediaZoom.dismissIfPresenting(mediaID: avatarZoomID)
                #endif
            }
        }
        .sheet(item: $verificationInfoKind) { kind in
            VerificationInfoSheet(
                kind: kind,
                displayName: profile.displayName ?? profile.handle.description,
                verifications: profile.verification?.verifications ?? [],
        verificationAction: ProfileVerificationAction.available(for: profile, in: appState),
                onSelectProfile: { did in
                    path.append(NavigationDestination.profile(did))
                }
            )
        }
        .sheet(isPresented: $showingAccountLabels) {
            if let client = appState.atProtoClient {
                LabelsOnMeView(
                    labels: inspectedAccountLabels,
                    targetDescription: String(
                        localized: "Account @\(profile.handle)",
                        comment: "Target description in the account moderation labels sheet — %1$@ is the account handle (without @)."
                    ),
                    viewerDID: appState.userDID,
                    reportingService: ReportingService(client: client)
                )
            }
        }
        .alert("Bluesky Chat", isPresented: Binding(
            get: { chatOpenError != nil },
            set: { if !$0 { chatOpenError = nil } }
        )) {
            Button("OK", role: .cancel) { chatOpenError = nil }
        } message: {
            Text(chatOpenError ?? "")
        }
        .onReceive(NotificationCenter.default.publisher(for: ProfileLabelRefresh.notificationName).receive(on: DispatchQueue.main)) { notification in
            guard ProfileLabelRefresh.matches(
                notification, preferencesManager: appState.preferencesManager,
                viewerDID: appState.userDID, isActiveViewer: isActiveProfileViewer
            ) else { return }
            Task { @MainActor in
                guard isActiveProfileViewer else { return }
                await viewModel.loadProfile()
            }
        }
        .onChange(of: isActiveProfileViewer) { _, isActive in
            if !isActive {
                cancelChatOpening()
                showingAccountLabels = false
                selectedAccountLabelID = nil
            }
        }
        .onAppear {
            localIsFollowing = viewModel.followWrites.isFollowing(serverSays: profile.viewer?.following != nil)
            updateLocalActivitySubscription()
        }
        .onChange(of: profile) { _, newProfile in
            localIsFollowing = viewModel.followWrites.isFollowing(serverSays: newProfile.viewer?.following != nil)
            updateLocalActivitySubscription()
        }
        .onChange(of: viewModel.followWrites.revision) { _, _ in
            localIsFollowing = viewModel.followWrites.isFollowing(serverSays: profile.viewer?.following != nil)
        }
        .onChange(of: profileSubscriptionSnapshot) { _, _ in
            updateLocalActivitySubscription()
        }
        .onChange(of: canOfferChat) { _, canOpen in
            if !canOpen { cancelChatOpening() }
        }
        .onChange(of: profile.did) { _, _ in cancelChatOpening() }
        .onChange(of: AppStateManager.shared.settingsAccountContextRevision) { _, _ in cancelChatOpening() }
        .onDisappear { cancelChatOpening() }
        .alert("Unfollow", isPresented: $showUnfollowConfirmation) {
            Button("Cancel", role: .cancel) { }
            Button("Unfollow", role: .destructive) { performUnfollow() }
        } message: {
            Text(
                "Unfollow @\(profile.handle)? You'll stop seeing their posts in your following feed.",
                comment: "Confirmation message when unfollowing a user — %1$@ is the user's handle (without @)."
            )
        }
    }
    
    private var activitySubscriptionService: ActivitySubscriptionService {
        appState.activitySubscriptionService
    }

    private struct SubscriptionSnapshot: Equatable {
    // periphery:ignore - read only through the synthesized Equatable conformance.
        let id: String
    // periphery:ignore - read only through the synthesized Equatable conformance.
        let post: Bool
    // periphery:ignore - read only through the synthesized Equatable conformance.
        let reply: Bool
    }

    private var profileSubscriptionSnapshot: SubscriptionSnapshot? {
        let targetDID = profile.did.didString()
        guard let subscription = activitySubscriptionService.subscription(for: targetDID) else {
            return nil
        }
        return SubscriptionSnapshot(
            id: targetDID,
            post: subscription.post,
            reply: subscription.reply
        )
    }
    
    private var isSubscriptionUpdating: Bool {
        isActivitySubscriptionLoading || activitySubscriptionService.isUpdating(did: profile.did.didString())
    }
    
    private var canSubscribeToActivity: Bool {
        guard !viewModel.isCurrentUser else { return false }
        if profile.viewer?.blocking != nil || profile.viewer?.blockedBy == true {
            return false
        }
        if let allowSubscriptions = profile.associated?.activitySubscription?.allowSubscriptions {
            // The lexicon currently allows: followers, mutuals, or none.
            switch allowSubscriptions {
            case "none":
                return false
            case "followers":
                return localIsFollowing
            case "mutuals":
                return localIsFollowing && profile.viewer?.followedBy != nil
            default:
                return true
            }
        }
        return true
    }
    
    private var currentActivitySubscriptionState: ActivitySubscriptionState {
        guard let subscription = localActivitySubscription else { return .none }
        switch (subscription.post, subscription.reply) {
        case (true, true):
            return .postsAndReplies
        case (true, false):
            return .postsOnly
        case (false, true):
            return .repliesOnly
        default:
            return .none
        }
    }
    
    private var subscriptionButtonIcon: String {
        switch currentActivitySubscriptionState {
        case .none:
            return "bell"
        case .postsOnly:
            return "bell.badge"
        case .postsAndReplies:
            return "bell.badge.fill"
        case .repliesOnly:
            return "bubble.left"
        }
    }
    
    private var subscriptionButtonAccessibilityLabel: LocalizedStringResource {
        switch currentActivitySubscriptionState {
        case .none:
            return LocalizedStringResource("Activity notifications off", comment: "Accessibility label when activity notifications for a profile are disabled.")
        case .postsOnly:
            return LocalizedStringResource("Activity notifications for posts", comment: "Accessibility label when activity notifications are enabled for posts only.")
        case .postsAndReplies:
            return LocalizedStringResource("Activity notifications for posts and replies", comment: "Accessibility label when activity notifications are enabled for both posts and replies.")
        case .repliesOnly:
            return LocalizedStringResource("Activity notifications for replies", comment: "Accessibility label when activity notifications are enabled for replies only.")
        }
    }
    
    private var isSubscriptionControlDisabled: Bool {
        isSubscriptionUpdating
    }
    
    @ViewBuilder
    private var activitySubscriptionControl: some View {
        Menu {
            activitySubscriptionOption(.postsOnly, title: "Posts Only")
            activitySubscriptionOption(.repliesOnly, title: "Replies Only")
            activitySubscriptionOption(.postsAndReplies, title: "Posts & Replies")
            activitySubscriptionOption(.none, title: "Turn Off")

            Divider()

            Button {
                sceneContext.presentSettings(SettingsRoute(target: .init(screen: .activitySubscriptions)))
            } label: {
                Label("Manage All Alerts", systemImage: "bell.badge")
            }
        } label: {
            CatbirdIconCircleLabel(
                systemImage: subscriptionButtonIcon,
                kind: currentActivitySubscriptionState == .none ? .glass : .glassProminent,
                size: .md,
                isLoading: isSubscriptionUpdating
            )
        }
        .disabled(isSubscriptionControlDisabled)
        .accessibilityLabel(Text(subscriptionButtonAccessibilityLabel))
        .accessibilityHint("Choose which activity alerts to receive for this account")
    }

    @ViewBuilder
    private func activitySubscriptionOption(
        _ option: ActivitySubscriptionState,
        title: LocalizedStringKey
    ) -> some View {
        let isSelected = currentActivitySubscriptionState == option
        Button(role: option == .none && currentActivitySubscriptionState != .none ? .destructive : nil) {
            setActivitySubscriptionState(option)
        } label: {
            if isSelected {
                Label(title, systemImage: "checkmark")
            } else {
                Text(title)
            }
        }
    }
    
    private func setActivitySubscriptionState(_ targetState: ActivitySubscriptionState) {
        guard canSubscribeToActivity, !isSubscriptionControlDisabled else { return }
        guard targetState != currentActivitySubscriptionState else { return }
        let did = profile.did.didString()
        let handle = profile.handle.description
        activitySubscriptionError = nil
        isActivitySubscriptionLoading = true

        Task {
            do {
                let updatedSubscription: AppBskyNotificationDefs.ActivitySubscription?

                switch targetState {
                case .none:
                    try await activitySubscriptionService.clearSubscription(for: did)
                    updatedSubscription = nil
                case .postsOnly:
                    updatedSubscription = try await activitySubscriptionService.setSubscription(for: did, posts: true, replies: false)
                case .postsAndReplies:
                    updatedSubscription = try await activitySubscriptionService.setSubscription(for: did, posts: true, replies: true)
                case .repliesOnly:
                    updatedSubscription = try await activitySubscriptionService.setSubscription(for: did, posts: false, replies: true)
                }

                await MainActor.run {
                    localActivitySubscription = updatedSubscription
                    activitySubscriptionError = nil
                    appState.toastManager.show(activityToast(for: targetState, handle: handle))
                }
            } catch {
                logger.error("Failed to update activity subscription: \(error.localizedDescription)")
                await MainActor.run {
                    activitySubscriptionError = String(
                        localized: "Couldn’t update notifications for this account.",
                        comment: "Error message shown on a profile header when updating activity notification preferences fails."
                    )
                }
            }

            await MainActor.run {
                isActivitySubscriptionLoading = false
            }
        }
    }

    private func activityToast(for state: ActivitySubscriptionState, handle: String) -> ToastItem {
        switch state {
        case .postsOnly:
            return ToastItem(
                message: String(localized: "Alerts on for posts from @\(handle)", comment: "Confirmation toast after turning on post alerts for a profile."),
                icon: "bell.badge"
            )
        case .repliesOnly:
            return ToastItem(
                message: String(localized: "Alerts on for replies from @\(handle)", comment: "Confirmation toast after turning on reply alerts for a profile."),
                icon: "bubble.left.fill"
            )
        case .postsAndReplies:
            return ToastItem(
                message: String(localized: "Alerts on for posts & replies from @\(handle)", comment: "Confirmation toast after turning on post and reply alerts for a profile."),
                icon: "bell.badge.fill"
            )
        case .none:
            return ToastItem(
                message: String(localized: "Alerts turned off for @\(handle)", comment: "Confirmation toast after turning off activity alerts for a profile."),
                icon: "bell.slash"
            )
        }
    }

    /// Follows at once: the button shows Following on tap, suggestions load alongside the
    /// write, and the header reloads its counts afterwards without holding the button.
    private func performFollow() {
        let writes = viewModel.followWrites
        guard writes.begin(following: true) else { return }
        localIsFollowing = true
        let did = profile.did.didString()
        let suggestions = Task { await fetchSuggestedFollows() }

        Task(priority: .userInitiated) {
            let success: Bool
            do {
                success = try await appState.follow(did: did)
            } catch {
                logger.error("Error following \(did): \(error.localizedDescription)")
                appState.toastManager.showError(
                    error,
                    action: String(
                        localized: "follow this account",
                        comment: "Action phrase when following an account fails."
                    )
                )
                success = false
            }
            writes.end(success: success)
            localIsFollowing = success

            guard success else {
                suggestions.cancel()
                return
            }
            viewModel.refreshHeaderAfterFollowWrite()

            let found = await suggestions.value
            if !found.isEmpty {
                onSuggestedFollowsLoaded?(found)
            }
        }
    }

    /// Unfollows at once. It deletes the follow record GraphManager last created for this
    /// account when it has one (after Follow > Unfollow > Follow that is newer than the
    /// profile's `viewer.following`), then the one the profile names, then looks it up.
    private func performUnfollow() {
        let writes = viewModel.followWrites
        guard writes.begin(following: false) else { return }
        localIsFollowing = false
        onSuggestedFollowsLoaded?([])
        let did = profile.did.didString()
        let followURI = appState.graphManager.followingCache[did] ?? profile.viewer?.following

        Task(priority: .userInitiated) {
            let success: Bool
            do {
                if let followURI {
                    try await appState.graphManager.unfollowByUri(followingUri: followURI)
                    success = true
                } else {
                    success = try await appState.unfollow(did: did)
                }
            } catch {
                logger.error("Error unfollowing \(did): \(error.localizedDescription)")
                appState.toastManager.showError(
                    error,
                    action: String(
                        localized: "unfollow this account",
                        comment: "Action phrase when unfollowing an account fails."
                    )
                )
                success = false
            }
            writes.end(success: success)
            localIsFollowing = !success

            if success {
                viewModel.refreshHeaderAfterFollowWrite()
            }
        }
    }

    /// Similar accounts to show after a follow; empty when there is nothing to suggest.
    private func fetchSuggestedFollows() async -> [AppBskyActorDefs.ProfileView] {
        guard let client = appState.atProtoClient else { return [] }
        do {
            return try await ContextualSuggestedFollowsSheet.fetchSuggestions(
                client: client,
                actorDID: profile.did.didString(),
                currentUserDID: appState.userDID
            )
        } catch {
            logger.debug("Suggested follows unavailable: \(error.localizedDescription)")
            return []
        }
    }

    private func updateLocalActivitySubscription() {
        let did = profile.did.didString()
        if let subscription = profile.viewer?.activitySubscription {
            localActivitySubscription = subscription
        } else if let cached = activitySubscriptionService.subscription(for: did) {
            localActivitySubscription = cached
        } else {
            localActivitySubscription = nil
        }
    }

    private enum ActivitySubscriptionState {
        case none
        case postsOnly
        case postsAndReplies
        case repliesOnly
    }
    
    private var isLabeler: Bool {
        viewModel.isLabeler
    }
    
    /// Whether the moderation policy blurs this profile's avatar. A blurred
    /// avatar is never loaded and never opens the full-size viewer.
    private var isAvatarConcealed: Bool {
        moderationPolicy.concealsAvatar(did: profile.did.didString(), labels: profile.labels)
    }

    private var macOSProfileAvatarSheetModifier: some ViewModifier {
        #if os(macOS)
        MacOSProfileAvatarSheetModifier(
            isPresented: $isShowingProfileImageViewer,
            avatar: isAvatarConcealed ? nil : viewModel.profile?.avatar,
            namespace: imageTransition
        )
        #else
        EmptyModifier.identity
        #endif
    }

    private func avatarZoomSourceModifier(isLabeler: Bool) -> some ViewModifier {
        #if os(iOS)
        ProfileAvatarZoomSourceModifier(
            id: avatarZoomID,
            clipShape: isLabeler ? .radius(.md) : .capsule,
            coordinator: resolvedMediaZoom
        )
        #else
        EmptyModifier.identity
        #endif
    }

    private func openAvatarViewer() {
        #if os(iOS)
        guard !isAvatarConcealed,
              let avatarURI = viewModel.profile?.avatar ?? profile.avatar,
              let avatarURL = URL(string: avatarURI.uriString()) else {
            return
        }
        let item = MediaViewerItem(
            id: avatarZoomID,
            fullURL: avatarURL,
            thumbnailURL: avatarURL,
            aspectRatio: CGSize(width: 1, height: 1),
            altText: nil
        )
        var placeholders: [String: UIImage] = [:]
        let avatarRequest = ImageRequestFactory.avatar(avatarURL, pointSize: avatarSize, scale: displayScale)
        if let cached = ImageLoadingManager.cachedImage(for: avatarRequest) {
            placeholders[item.id] = cached
        }
        let viewerTheme = MediaZoomCoordinator.defaultDarkViewerTheme(
            accent: appState.themeManager.currentAccentColor
        )
        resolvedMediaZoom.presentViewer(
            items: [item],
            initialIndex: 0,
            placeholderImages: placeholders,
            fontManager: appState.fontManager,
            theme: viewerTheme
        )
        #elseif os(macOS)
        isShowingProfileImageViewer = true
        #endif
    }

  private var avatarFallback: some View {
    CatbirdAvatarFallback(
      did: profile.did.didString(),
      displayName: profile.displayName,
      handle: profile.handle.description,
      size: avatarSize
    )
  }

  private var avatarView: some View {
        let isConcealed = isAvatarConcealed
        let canOpenAvatarViewer = !isConcealed && profile.avatar != nil
        
        return Group {
            if isLabeler {
                // Square avatar for labelers
                Group {
                    if isConcealed {
                        // Hidden avatar placeholder
                        Radius.md.shape
                            .fill(theme.surface(.elevated))
                            .overlay(
                                Image(systemName: "eye.slash.fill")
                                    .resizable()
                                    .aspectRatio(contentMode: .fit)
                                    .foregroundStyle(theme.text(.tertiary))
                                    .frame(width: avatarSize * 0.4, height: avatarSize * 0.4)
                            )
                    } else {
                        let avatarURL = profile.avatar.flatMap { URL(string: $0.uriString()) }
                        LazyImage(request: ImageRequestFactory.avatar(avatarURL, pointSize: avatarSize, scale: displayScale)) { state in
                            if let image = state.image {
                                image.resizable().aspectRatio(contentMode: .fill)
              } else if avatarURL == nil || state.error != nil {
                avatarFallback
              } else {
                CatbirdAvatarLoadingFill()
                            }
                        }
                        .modifier(avatarZoomSourceModifier(isLabeler: true))
                    }
                }
                .onTapGesture {
                    if canOpenAvatarViewer {
                        openAvatarViewer()
                    }
                }
                .modifier(AvatarViewerAccessibility(isEnabled: canOpenAvatarViewer))
                .frame(width: avatarSize, height: avatarSize)
                .catbirdClip(.md)
                .background(
                    Radius.lg.shape
                        .fill(theme.surface(.canvas))
                        .padding(-Space.xs)
                )
                .zIndex(10)
            } else {
                // Circular avatar for regular users
                Group {
                    if isConcealed {
                        // Hidden avatar placeholder
                        Circle()
                            .fill(theme.surface(.elevated))
                            .overlay(
                                Image(systemName: "eye.slash.fill")
                                    .resizable()
                                    .aspectRatio(contentMode: .fit)
                                    .foregroundStyle(theme.text(.tertiary))
                                    .frame(width: avatarSize * 0.4, height: avatarSize * 0.4)
                            )
                    } else {
                        let avatarURL = profile.avatar.flatMap { URL(string: $0.uriString()) }
                        LazyImage(request: ImageRequestFactory.avatar(avatarURL, pointSize: avatarSize, scale: displayScale)) { state in
                            if let image = state.image {
                                image.resizable().aspectRatio(contentMode: .fill)
              } else if avatarURL == nil || state.error != nil {
                avatarFallback
              } else {
                CatbirdAvatarLoadingFill()
                            }
                        }
                        .modifier(avatarZoomSourceModifier(isLabeler: false))
                    }
                }
                .onTapGesture {
                    if canOpenAvatarViewer {
                        openAvatarViewer()
                    }
                }
                .modifier(AvatarViewerAccessibility(isEnabled: canOpenAvatarViewer))
                .frame(width: avatarSize, height: avatarSize)
                .clipShape(Circle())
                .background(
                    Circle()
                        .foregroundStyle(theme.surface(.canvas))
                        .scaleEffect((avatarSize + Space.sm) / avatarSize)
                )
                .zIndex(10)
            }
        }
    }

    @ViewBuilder
    private var liveStatusBadgeOverlay: some View {
        if let status = profile.status, status.isLiveNow {
            LiveStatusBadge(embedURL: status.liveEmbedURL)
                .offset(y: Space.sm)
                .zIndex(11)
        }
    }

    private var profileInfoContent: some View {
        VStack(alignment: .leading, spacing: Space.sm) {
            // Top section with edit/follow/subscribe button aligned to trailing edge
            HStack(alignment: .top, spacing: Space.sm) {
                Spacer()
                
                if viewModel.isCurrentUser {
                    editProfileButton
                        .allowsHitTesting(true)
                } else if isLabeler {
                    HStack(spacing: Space.sm) {
                        subscribeButton
                            .allowsHitTesting(true)
                        labelerLikeButton
                            .allowsHitTesting(true)
                    }
                } else {
                    HStack(spacing: Space.sm) {
                        if canOfferChat {
                            messageButton
                        }
                        followButton
                            .allowsHitTesting(true)
                        if canSubscribeToActivity {
                            activitySubscriptionControl
                        }
                    }
                }
            }
            .padding(.top, Space.xs)

            if let activitySubscriptionError {
                Text(activitySubscriptionError)
                    .appCaption()
                    .foregroundStyle(theme.semantic(.danger))
                    .padding(.top, Space.hairline)
            }
            
            // Display name and handle
            VStack(alignment: .leading, spacing: Space.xs) {
        // Pronouns sit on the name's first baseline; the badges stay centered on the name.
        HStack(alignment: .nameBaseline, spacing: Space.sm) {
          HStack(spacing: Space.sm) {
            Text(
              profile.displayName.flatMap {
                $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0
              } ?? profile.handle.description
            )
            .appFont(AppTextRole.profileDisplayName)
            .lineLimit(nil)
            .fixedSize(horizontal: false, vertical: true)
            .nameBaselineAnchor()

            if let badgeKind = VerificationBadge.kind(for: profile.verification, did: profile.did) {
              VerificationBadgeView(kind: badgeKind) {
                verificationInfoKind = badgeKind
              }
              .appFont(AppTextRole.title3)
            }
            if AutomationBadge.isSelfDeclared(labels: profile.labels, authorDID: profile.did) {
              AutomationBadgeView(size: 18, relativeTo: .title2)
                .layoutPriority(1)
                        }
                    }

                    if let pronouns = profile.pronouns, !pronouns.isEmpty {
                        Text(pronouns)
                            .appFont(AppTextRole.subheadline)
                            .foregroundStyle(theme.text(.secondary))
                            .textScale(.secondary)
              .nameBaselineAnchor()
                    }
                }
                HStack(spacing: Space.sm) {
                    Text(verbatim: "@\(profile.handle)")
                        .appFont(AppTextRole.subheadline)
                        .foregroundStyle(theme.text(.secondary))
                        .lineLimit(1)
                    
                    NewskieBadge(
                        profile: profile,
                        isSelf: viewModel.isCurrentUser,
                        path: $path
                    )

                    if profile.viewer?.followedBy != nil {
                        FollowsBadgeView()
                    }

                    if !viewModel.isCurrentUser && profile.viewer?.muted == true {
                        ProfileMicroBadge(
                            Text("Muted", comment: "Status badge shown on a profile when the viewer has muted this account."),
                            systemImage: "speaker.slash"
                        )
                    }
                }
            }
            
            if !visibleAccountLabels.isEmpty {
                if viewModel.isCurrentUser {
                    Button {
                        selectedAccountLabelID = nil
                        showingAccountLabels = true
                    } label: {
                        Label("\(visibleAccountLabels.count) account labels", systemImage: "tag")
                            .appFont(AppTextRole.subheadline)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(theme.accentText)
                    .padding(.vertical, Space.xs)
                    .accessibilityHint("Opens label names, issuing services, and eligible appeals")
                } else {
                    ProfileAccountLabelsView(
                        labels: visibleAccountLabels,
                        viewerDID: appState.userDID,
                        isActiveViewer: { isActiveProfileViewer },
                        onSelectLabel: { label in
                            selectedAccountLabelID = label.id
                            showingAccountLabels = true
                        }
                    )
                    .environment(appState)
                }
            }

      if !activeProfileSpamCalloutLabels.isEmpty {
        ProfileAutomatedFunnelCallout(
          labelValues: activeProfileSpamCalloutLabels,
          onViewDetails: {
            selectedAccountLabelID = nil
            showingAccountLabels = true
          }
        )
        .padding(.top, Space.xs)
      }

            // Bio
            if let attributedBio = bioAttributedString(for: profile) {
                TappableTextView(attributedString: attributedBio)
                    .padding(.top, Space.hairline)
            } else if let description = profile.description, !description.isEmpty {
                Text(description)
                    .appFont(AppTextRole.body)
                    .lineLimit(nil)
                    .fixedSize(horizontal: false, vertical: true)
            }

      if let links = profile.links, !links.isEmpty {
        ProfileLinksView(profile: profile).environment(appState)
      } else if let websiteURL = Self.validatedWebsiteURL(from: profile.website?.uriString()) {
                let urlString = websiteURL.absoluteString
                Button {
                    switch sceneContext.urlHandler.outcome(for: websiteURL) {
                    case .openInSystem:
                        PlatformApplication.open(websiteURL)
                    case .handled, .discarded:
                        break
                    }
                } label: {
                    HStack(spacing: Space.xs) {
                        Image(systemName: "link")
                            .appFont(AppTextRole.caption)
                        Text(urlString.replacingOccurrences(of: "https://", with: "").replacingOccurrences(of: "http://", with: ""))
                            .lineLimit(1)
                    }
                    .appFont(AppTextRole.subheadline)
                    .foregroundStyle(theme.accentText)
                }
                .buttonStyle(.plain)
            }
            
            profileStatisticsStrip
                .padding(.top, Space.sm)
                .padding(.horizontal, -Space.screenMargin)

        }
    }

    private var profileStatisticsStrip: some View {
        VStack(spacing: 0) {
            CatbirdHairline(extent: .fullWidth)

            // Keep each count and caption intact; use rows when the horizontal strip cannot fit.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 0) {
                    followingStatisticButton(isHorizontal: true)

                    CatbirdHairline(axis: .vertical)

                    followersStatisticButton(isHorizontal: true)

                    if let postsCount = profile.postsCount {
                        CatbirdHairline(axis: .vertical)

                        postsStatisticButton(count: postsCount, isHorizontal: true)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)

                VStack(alignment: .leading, spacing: Space.xs) {
                    followingStatisticButton(isHorizontal: false)
                    followersStatisticButton(isHorizontal: false)
                    if let postsCount = profile.postsCount {
                        postsStatisticButton(count: postsCount, isHorizontal: false)
                    }
                }
                .padding(.horizontal, Space.screenMargin)
                .padding(.vertical, Space.xs)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxWidth: .infinity)

            CatbirdHairline(extent: .fullWidth)
        }
    }

    private func followingStatisticButton(isHorizontal: Bool) -> some View {
        Button {
            path.append(ProfileNavigationDestination.following(profile.did.didString()))
        } label: {
            profileStatistic(
                count: profile.followsCount ?? 0,
                title: LocalizedStringResource("Following", comment: "Profile statistic label for the number of accounts this user follows."),
                isHighlighted: false,
                isHorizontal: isHorizontal
            )
        }
        .buttonStyle(.plain)
    }

    private func followersStatisticButton(isHorizontal: Bool) -> some View {
        Button {
            path.append(ProfileNavigationDestination.followers(profile.did.didString()))
        } label: {
            profileStatistic(
                count: profile.followersCount ?? 0,
                title: LocalizedStringResource("Followers", comment: "Profile statistic label for the number of accounts following this user."),
                isHighlighted: false,
                isHorizontal: isHorizontal
            )
        }
        .buttonStyle(.plain)
    }

    private func postsStatisticButton(count: Int, isHorizontal: Bool) -> some View {
        let isPostsSelected = viewModel.selectedProfileTab == .posts
        return Button {
            if let onSelectPostsTab {
                onSelectPostsTab()
            } else {
                viewModel.selectedProfileTab = .posts
            }
        } label: {
            profileStatistic(
                count: count,
                title: LocalizedStringResource("Posts", comment: "Profile statistic label for the number of posts published by this user."),
                isHighlighted: isPostsSelected,
                isHorizontal: isHorizontal
            )
            .overlay(alignment: .bottom) {
                if isHorizontal && isPostsSelected {
                    Radius.capsule
                        .fill(theme.accentChrome)
                        .frame(width: Space.x3l, height: Space.hairline)
                }
            }
        }
        .buttonStyle(.plain)
        .accessibilityHint("Switches to the Posts tab and scrolls to posts")
    }

    private func profileStatistic(
        count: Int,
        title: LocalizedStringResource,
        isHighlighted: Bool,
        isHorizontal: Bool
    ) -> some View {
        HStack(spacing: Space.xs) {
            Text(verbatim: CountFormatter.format(count))
                .appFont(AppTextRole.subheadline.weight(.semibold))
                .monospacedDigit()
                .foregroundStyle(isHighlighted ? theme.accentText : theme.text(.primary))
            Text(title)
                .appFont(isHighlighted ? AppTextRole.subheadline.weight(.medium) : AppTextRole.subheadline)
                .foregroundStyle(isHighlighted ? theme.accentText : theme.text(.secondary))
        }
        .lineLimit(1)
        .fixedSize(horizontal: true, vertical: true)
        .padding(.horizontal, Space.sm)
        .padding(.vertical, Space.md)
        .frame(
            minWidth: ControlHeight.minHitTarget,
            maxWidth: isHorizontal ? .infinity : nil,
            minHeight: ControlHeight.minHitTarget,
            alignment: isHorizontal ? .center : .leading
        )
        .contentShape(Rectangle())
        .macOSHitTarget()
        .accessibilityElement(children: .combine)
    }

  private var effectiveIsFollowing: Bool {
    _ = localIsFollowing
    _ = viewModel.followWrites.revision
    return viewModel.followWrites.isFollowing(serverSays: profile.viewer?.following != nil)
  }

  private var activeProfileSpamCalloutLabels: [String] {
    AutomatedFunnelLabelPolicy.activeProfileCalloutSpamLabels(
      profile: profile,
      policy: moderationPolicy,
      viewerDID: appState.userDID,
      isCurrentUser: viewModel.isCurrentUser,
      isFollowedByViewer: effectiveIsFollowing
    )
  }

    private var isActiveProfileViewer: Bool {
        viewModel.currentUserDID == appState.userDID
            && AppStateManager.shared.lifecycle.appState === appState
            && !AppStateManager.shared.authentication.isSwitchingAccount
    }

    private var visibleAccountLabels: [ComAtprotoLabelDefs.Label] {
        guard isActiveProfileViewer, let labels = profile.labels, !labels.isEmpty else { return [] }
        return AccountLabelPresentation.accountLabels(labels, subjectDID: profile.did.didString(), subscribedIssuers: Set(subscribedLabelerDIDs))
    }

    private var inspectedAccountLabels: [ComAtprotoLabelDefs.Label] {
        guard let selectedAccountLabelID else { return visibleAccountLabels }
        return visibleAccountLabels.filter { $0.id == selectedAccountLabelID }
    }

  private var subscribedLabelerDIDs: [String] {
    let preferences = try? appState.preferencesManager.getLocalPreferences()
    let subscribed = preferences?.labelers.map { $0.did.didString() } ?? []
    let combined = Set(subscribed + [ReportingService.officialBlueskyDID])
      .union(AutomatedFunnelLabelPolicy.defaultTrustedLabelerDIDs)
    return combined.sorted()
  }

    private var canOfferChat: Bool {
        guard isActiveProfileViewer, !sceneContext.isInvalidated,
              sceneContext.accountDID == appState.userDID,
              profile.did.didString() != appState.userDID,
              profile.viewer?.blocking == nil,
              profile.viewer?.blockedBy != true,
              profile.viewer?.blockingByList == nil else { return false }
        // Bluesky DM preferences govern only the Bluesky option. They must not
        // hide an existing encrypted chat or the encrypted-chat choice.
        return true
    }

    private func cancelChatOpening() {
        chatOpeningTask?.cancel()
        chatOpeningTask = nil
        chatOperationID = nil
        isOpeningChat = false
        chatOpenError = nil
    }

    private func openChat() {
        guard canOfferChat, !isOpeningChat else { return }
        let sourceAppState = appState
        let chatManager = appState.chatManager
        let context = sceneContext
        let viewerDID = appState.userDID
        let targetDID = profile.did.didString()
        let revision = AppStateManager.shared.settingsAccountContextRevision
        let operationID = UUID()
        chatOperationID = operationID
        isOpeningChat = true
        chatOpenError = nil
        chatOpeningTask = Task { @MainActor in
            defer {
                if chatOperationID == operationID {
                    chatOpeningTask = nil
                    chatOperationID = nil
                    isOpeningChat = false
                }
            }
            guard !Task.isCancelled, chatOperationID == operationID,
                  AppStateManager.shared.lifecycle.appState === sourceAppState,
                  appState === sourceAppState, appState.chatManager === chatManager,
                  appState.userDID == viewerDID,
                  SettingsAccountBoundary.isCurrent(viewerDID, revision: revision),
                  profile.did.didString() == targetDID, canOfferChat,
                  sceneContext === context, !context.isInvalidated,
                  context.accountDID == viewerDID else { return }
            // Read both kinds of existing conversation; nothing is created here.
            let recipient = NewConversationRecipient(profile: profile)
            let blueskyConvo = await chatManager.existingProfileConversation(
                with: targetDID, expectedViewerDID: viewerDID
            )
            let encrypted = await ExistingConversationFinder.encryptedDirect(
                with: targetDID, appState: sourceAppState
            )
            guard !Task.isCancelled, chatOperationID == operationID,
                  AppStateManager.shared.lifecycle.appState === sourceAppState,
                  appState === sourceAppState, appState.chatManager === chatManager,
                  appState.userDID == viewerDID,
                  SettingsAccountBoundary.isCurrent(viewerDID, revision: revision),
                  profile.did.didString() == targetDID, canOfferChat,
                  sceneContext === context, !context.isInvalidated,
                  context.accountDID == viewerDID else { return }
            let destination = ChatEntryRouter.destination(
                for: recipient,
                bluesky: ExistingConversationFinder.blueskyDirect(blueskyConvo),
                encrypted: encrypted
            )
            // The operation is complete before tab selection makes this profile disappear.
            chatOpeningTask = nil
            chatOperationID = nil
            isOpeningChat = false
            let navigation = context.navigationManager
            if case .newConversation(let recipient) = destination {
                navigation.pendingNewConversationRecipient = recipient
                return
            }
            navigation.updateCurrentTab(AppNavigationManager.chatTabIndex)
            navigation.tabSelection?(AppNavigationManager.chatTabIndex)
            // Tab selection can synchronously retire the source account or scene.
            guard !Task.isCancelled,
                  AppStateManager.shared.lifecycle.appState === sourceAppState,
                  SettingsAccountBoundary.isCurrent(viewerDID, revision: revision),
                  profile.did.didString() == targetDID,
                  appState.userDID == viewerDID, canOfferChat,
                  !context.isInvalidated, context.accountDID == viewerDID,
                  sceneContext === context else { return }
            switch destination {
            case .bluesky(let convoID):
                #if os(iOS)
                navigation.navigate(to: .conversation(convoID), in: AppNavigationManager.chatTabIndex)
                #elseif os(macOS)
                navigation.targetConversationId = convoID
                #endif
            case .encrypted(let conversationID):
                ExistingConversationFinder.revealIfHidden(conversationID, accountDID: viewerDID)
                #if os(iOS)
                navigation.navigate(to: .mlsConversation(conversationID), in: AppNavigationManager.chatTabIndex)
                #elseif os(macOS)
                navigation.targetMLSConversationId = conversationID
                #endif
            case .newConversation:
                break
            }
        }
    }

    // MARK: - Bio Helpers

    private struct BioCacheKey: Hashable {
    // periphery:ignore - read only through the synthesized Hashable conformance.
        let description: String
    // periphery:ignore - read only through the synthesized Hashable conformance.
        let highlightLinks: Bool
    // periphery:ignore - read only through the synthesized Hashable conformance.
        let linkStyle: String
    // periphery:ignore - read only through the synthesized Hashable conformance.
        let effectiveScheme: ColorScheme
    // periphery:ignore - read only through the synthesized Hashable conformance.
        let darkThemeMode: ThemeManager.DarkThemeMode
        let accentColor: AccentColorOption
    }

    @MainActor
    private enum BioAttributedCache {
        static var entries: [BioCacheKey: AttributedString] = [:]
        static func store(_ value: AttributedString, for key: BioCacheKey) {
            if entries.count >= 64 {
                entries.removeAll(keepingCapacity: true)
            }
            entries[key] = value
        }
    }

    private func bioAttributedString(for profile: AppBskyActorDefs.ProfileViewDetailed) -> AttributedString? {
        guard let description = profile.description, !description.isEmpty else {
            return nil
        }

        let effectiveScheme = appState.themeManager.effectiveColorScheme(for: colorScheme)
        let cacheKey = BioCacheKey(
            description: description,
            highlightLinks: appState.appSettings.highlightLinks,
            linkStyle: appState.appSettings.linkStyle,
            effectiveScheme: effectiveScheme,
            darkThemeMode: appState.themeManager.darkThemeMode,
            accentColor: appState.themeManager.currentAccentColor
        )
        if let cached = BioAttributedCache.entries[cacheKey] {
            return cached
        }

        let attributedBio = NSMutableAttributedString(string: description)

        applyDetectedLinks(in: description, to: attributedBio)
        applyDetectedHandles(in: description, to: attributedBio)

        let result = AttributedString(attributedBio).applyingPostBodyLinkAccent(
            highlightLinks: appState.appSettings.highlightLinks,
            linkStyle: appState.appSettings.linkStyle,
            accentColor: appState.themeManager.activeAccentText(for: effectiveScheme)
        )
        BioAttributedCache.store(result, for: cacheKey)
        return result
    }

    private func applyDetectedLinks(in text: String, to attributedText: NSMutableAttributedString) {
        guard let detector = Self.bioLinkDetector else {
            return
        }

        let nsText = text as NSString
        let fullRange = NSRange(location: 0, length: nsText.length)
        let trailingPunctuation: Set<Character> = [".", ",", ")", "!", "?", ";", ":"]

        detector.enumerateMatches(in: text, options: [], range: fullRange) { match, _, _ in
            guard let match, let url = match.url else { return }

            var adjustedRange = match.range
            var adjustedURL = url

            // Strip trailing punctuation that NSDataDetector over-eagerly includes.
            // e.g. "josh.uno." at end of sentence — the trailing "." is sentence
            // punctuation, not part of the domain.
            let matchedText = nsText.substring(with: match.range)
            if let lastChar = matchedText.last, trailingPunctuation.contains(lastChar) {
                // Only strip if the match has no explicit scheme (NSDataDetector
                // inferred "http://") — real URLs with schemes are intentional.
                let hasExplicitScheme = matchedText.lowercased().hasPrefix("http://")
                    || matchedText.lowercased().hasPrefix("https://")
                if !hasExplicitScheme {
                    adjustedRange.length -= 1

                    // Rebuild URL without trailing punctuation
                    let trimmedText = String(matchedText.dropLast())
                    if let scheme = adjustedURL.scheme,
                       let rebuilt = URL(string: "\(scheme)://\(trimmedText)") {
                        adjustedURL = rebuilt
                    }
                }
            }

            // Reject matches that are too short to be real domains (e.g. "a.b")
            let finalText = nsText.substring(with: adjustedRange)
            let domainPart = finalText.replacingOccurrences(of: "http://", with: "")
                .replacingOccurrences(of: "https://", with: "")
            if domainPart.count < 4 { return }

            guard !hasLinkAttribute(in: attributedText, range: adjustedRange) else { return }
            applyLinkAttributes(url: adjustedURL, range: adjustedRange, on: attributedText)
        }
    }

    private func applyDetectedHandles(in text: String, to attributedText: NSMutableAttributedString) {
        guard let regex = Self.bioHandleRegex else {
            return
        }

        let nsText = text as NSString
        let fullRange = NSRange(location: 0, length: nsText.length)

        regex.enumerateMatches(in: text, options: [], range: fullRange) { match, _, _ in
            guard let match else { return }
            guard !hasLinkAttribute(in: attributedText, range: match.range) else { return }

            let handleWithPrefix = nsText.substring(with: match.range)
            let handle = String(handleWithPrefix.dropFirst())
            guard !handle.isEmpty else { return }

            let encodedHandle = handle.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? handle
            guard let url = URL(string: "mention://\(encodedHandle)") else { return }
            applyLinkAttributes(url: url, range: match.range, on: attributedText)
        }
    }

    private func applyLinkAttributes(
        url: URL,
        range: NSRange,
        on attributedText: NSMutableAttributedString
    ) {
        attributedText.addAttribute(.link, value: url, range: range)
    }

    private func hasLinkAttribute(in attributedText: NSMutableAttributedString, range: NSRange) -> Bool {
        var hasLink = false
        attributedText.enumerateAttribute(.link, in: range, options: []) { value, _, stop in
            if value != nil {
                hasLink = true
                stop.pointee = true
            }
        }
        return hasLink
    }
    
    private var editProfileButton: some View {
        Button(action: {
            isEditingProfile = true
        }) {
            Text("Edit Profile")
        }
        .buttonStyle(.catbird(.muted, size: .md))
    }

    /// Circular chat button that sits to the left of Follow. It, the bell and the
    /// Follow / Following / Edit Profile pills all render 40pt tall.
    private var messageButton: some View {
        CatbirdIconButton(
            systemImage: "message",
            label: isOpeningChat
                ? Text("Opening chat with @\(profile.handle)", comment: "Accessibility label while opening a chat from a profile — %1$@ is the user's handle (without @).")
                : Text("Message @\(profile.handle)", comment: "Accessibility label for the button to message a user — %1$@ is the user's handle (without @)."),
            kind: .glass,
            size: .md,
            isLoading: isOpeningChat,
            action: openChat
        )
        .accessibilityHint(Text("Opens a conversation without sending a message", comment: "Accessibility hint for the profile message button."))
    }

    @ViewBuilder
    private var followButton: some View {
        let blockRelationship = BlockRelationship(viewer: profile.viewer)
        if profile.viewer?.blocking != nil || profile.viewer?.blockedBy == true || profile.viewer?.blockingByList != nil {
            if blockRelationship.canUnblockDirectly, let requestUnblock {
                Button {
                    requestUnblock()
                } label: {
                    HStack(spacing: Space.xs) {
                        Image(systemName: "person.crop.circle.badge.xmark")
                            .accessibilityHidden(true)
                        Text("Blocked")
                    }
                }
                .buttonStyle(.catbird(.outline, size: .md))
                .accessibilityHint("Tap to unblock this account")
            } else {
                CatbirdBadge("Blocked", systemImage: "person.crop.circle.badge.xmark", tone: .neutral)
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel("Blocked")
            }
        } else if localIsFollowing {
            FollowButton(state: .following, size: .regular) {
                if DestructiveActionConfirmation.shouldConfirm(
                    isEnabled: appState.appSettings.confirmBeforeActions
                ) {
                    showUnfollowConfirmation = true
                } else {
                    performUnfollow()
                }
            }
        } else {
            FollowButton(state: .notFollowing, size: .regular) {
                performFollow()
            }
        }
    }

    // MARK: - Labeler Buttons
    
    @State private var isSubscribeButtonLoading = false
    @State private var isLikeButtonLoading = false
    
    @ViewBuilder
    private var subscribeButton: some View {
        if viewModel.isSubscribedToLabeler {
            Button(action: {
                Task(priority: .userInitiated) {
                    isSubscribeButtonLoading = true
                    do {
                        try await viewModel.unsubscribeFromLabeler()
                    } catch {
                        logger.error("Error unsubscribing from labeler: \(error.localizedDescription)")
                        appState.toastManager.showError(
                            error,
                            action: String(
                                localized: "unsubscribe",
                                comment: "Action phrase when unsubscribing from a moderation labeler fails."
                            )
                        )
                    }
                    isSubscribeButtonLoading = false
                }
            }) {
                HStack(spacing: Space.xs) {
                    Image(systemName: "checkmark")
                    Text("Subscribed", comment: "Active button state indicating the viewer is subscribed to this moderation labeler.")
                        .fixedSize(horizontal: true, vertical: false)
                }
            }
            .buttonStyle(.catbird(.tonal, size: .md, isLoading: isSubscribeButtonLoading))
        } else {
            Button(action: {
                Task(priority: .userInitiated) {
                    isSubscribeButtonLoading = true
                    do {
                        try await viewModel.subscribeToLabeler()
                    } catch {
                        logger.error("Error subscribing to labeler: \(error.localizedDescription)")
                        appState.toastManager.showError(
                            error,
                            action: String(
                                localized: "subscribe",
                                comment: "Action phrase when subscribing to a moderation labeler fails."
                            )
                        )
                    }
                    isSubscribeButtonLoading = false
                }
            }) {
                HStack(spacing: Space.xs) {
                    Image(systemName: "plus")
                    Text("Subscribe", comment: "Action button verb to subscribe to a moderation labeler.")
                }
            }
            .buttonStyle(.catbird(.primary, size: .md, isLoading: isSubscribeButtonLoading))
        }
    }

    @ViewBuilder
    private var labelerLikeButton: some View {
        HStack(spacing: Space.sm) {
            CatbirdIconButton(
                systemImage: viewModel.isLabelerLiked ? "heart.fill" : "heart",
                label: viewModel.isLabelerLiked
                    ? Text("Unlike labeler", comment: "Accessibility label for button to remove a like from a moderation labeler.")
                    : Text("Like labeler", comment: "Accessibility label for button to like a moderation labeler."),
                kind: viewModel.isLabelerLiked ? .tonal : .muted,
                size: .md,
                isLoading: isLikeButtonLoading
            ) {
                Task(priority: .userInitiated) {
                    isLikeButtonLoading = true
                    do {
                        if viewModel.isLabelerLiked {
                            try await viewModel.unlikeLabeler()
                        } else {
                            try await viewModel.likeLabeler()
                        }
                    } catch {
                        logger.error("Error toggling labeler like: \(error.localizedDescription)")
                        appState.toastManager.show(
                            ToastItem(
                                message: String(localized: "Couldn’t update like. Try again.", comment: "Toast shown when liking or unliking a moderation labeler fails."),
                                icon: "exclamationmark.triangle.fill"
                            )
                        )
                    }
                    isLikeButtonLoading = false
                }
            }
            
            if viewModel.labelerLikeCount > 0, let labelerUri = viewModel.labelerDetails?.uri {
                Button {
                    path.append(NavigationDestination.postLikes(labelerUri.uriString()))
                } label: {
                    Text(viewModel.labelerLikeCount, format: .number)
                }
                .buttonStyle(.catbird(.muted, size: .md))
                .accessibilityLabel("View subscribers")
                .accessibilityHint("Opens list of users who subscribed to or liked this labeler")
            }
        }
    }
}


// MARK: - Avatar Accessibility

private struct AvatarViewerAccessibility: ViewModifier {
    let isEnabled: Bool

    func body(content: Content) -> some View {
        if isEnabled {
            content
                .accessibilityAddTraits(.isButton)
                .accessibilityLabel("View Profile Picture")
        } else {
            content
        }
    }
}

#if os(iOS)
private struct ProfileAvatarZoomSourceModifier: ViewModifier {
    let id: String
    let clipShape: MediaZoomSourceClipShape
    let coordinator: MediaZoomCoordinator

    func body(content: Content) -> some View {
        content.mediaZoomSource(id: id, clipShape: clipShape, coordinator: coordinator)
    }
}
#elseif os(macOS)
private struct MacOSProfileAvatarSheetModifier: ViewModifier {
    @Binding var isPresented: Bool
    let avatar: URI?
    let namespace: Namespace.ID

    func body(content: Content) -> some View {
        content.sheet(isPresented: $isPresented) {
            if let avatar {
                ProfileImageViewerView(avatar: avatar, isPresented: $isPresented, namespace: namespace)
            }
        }
    }
}
#endif
