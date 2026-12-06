import SwiftUI
import Petrel

struct NuxAnnouncementView: View {
  @Environment(SceneNavigationContext.self) private var sceneContext
    let nuxID: NuxID
    let onDismiss: () -> Void
    @Environment(AppState.self) private var appState
    @Environment(\.catbirdTheme) private var theme

    init(nuxID: NuxID, onDismiss: @escaping () -> Void) {
        self.nuxID = nuxID
        self.onDismiss = onDismiss
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: Space.xl) {
                Spacer()

                // Icon / Illustration
                ZStack {
                    Circle()
                        .fill(iconGradient.opacity(0.15))
                        .frame(width: 100, height: 100)

                    Image(systemName: iconName)
                        .appFont(size: 48, weight: .regular, relativeTo: .largeTitle)
                        .foregroundStyle(iconGradient)
                }

                // Title & Description
                VStack(spacing: Space.sm) {
                    Text(title)
                        .appFont(AppTextRole.title2.weight(.bold))
                        .foregroundStyle(theme.text(.primary))
                        .multilineTextAlignment(.center)

                    Text(description)
                        .appFont(AppTextRole.body)
                        .foregroundStyle(theme.text(.secondary))
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, Space.sm)
                }

                Spacer()

                // Actions
                VStack(spacing: Space.md) {
                    Button {
                        completeAndPerformFeatureAction()
                    } label: {
                        Text(actionButtonTitle)
                    }
                    .buttonStyle(.catbird(.primary, size: .lg, fullWidth: true))

                    Button {
                        completeAndDismiss()
                    } label: {
                        Text("Got It", comment: "Button acknowledging and dismissing a feature announcement sheet.")
                    }
                    .buttonStyle(.catbird(.quiet, size: .md, fullWidth: true))
                }
            }
            .padding(Space.xl)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button {
                        completeAndDismiss()
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .catbirdSymbol(.toolbar)
                            .foregroundStyle(theme.text(.secondary))
                    }
                    .accessibilityLabel(Text("Close", comment: "Accessibility label for the button closing a feature announcement sheet."))
                }
            }
        }
        .modifier(NuxAnnouncementSheetSizingModifier())
    }

    private enum CompletionAction {
        case dismiss
        case performFeature
    }

    private var iconName: String {
        switch nuxID {
        case .draftsAnnouncement:
            return "square.and.pencil"
        case .bookmarksAnnouncement:
            return "bookmark.fill"
        case .groupChatsAnnouncement:
            return "person.3.sequence.fill"
        case .activitySubscriptions:
            return "bell.badge.fill"
        }
    }

    private var iconGradient: LinearGradient {
        LinearGradient(
            colors: [Color.accentColor, Color.accentColor.opacity(0.65)],
            startPoint: .topLeading, endPoint: .bottomTrailing)
    }

    private var title: LocalizedStringResource {
        switch nuxID {
        case .draftsAnnouncement:
            return LocalizedStringResource("Post Drafts", comment: "Feature announcement title for post drafts.")
        case .bookmarksAnnouncement:
            return LocalizedStringResource("Introducing Bookmarks", comment: "Feature announcement title for bookmarks.")
        case .groupChatsAnnouncement:
            return LocalizedStringResource("Group Chats Are Here", comment: "Feature announcement title for group chats.")
        case .activitySubscriptions:
            return LocalizedStringResource("Activity Alerts", comment: "Feature announcement title for activity alerts.")
        }
    }

    private var description: LocalizedStringResource {
        switch nuxID {
        case .draftsAnnouncement:
            return LocalizedStringResource("Save your posts as drafts to edit and publish whenever you’re ready. Find them in the composer.", comment: "Feature announcement description for post drafts.")
        case .bookmarksAnnouncement:
            return LocalizedStringResource("Save posts privately to read later. Find them anytime in Bookmarks, from the feeds menu.", comment: "Feature announcement description for bookmarks.")
        case .groupChatsAnnouncement:
            return LocalizedStringResource("Chat privately with multiple people at once. Create groups, share invite links, and stay connected.", comment: "Feature announcement description for group chats.")
        case .activitySubscriptions:
            return LocalizedStringResource("Get notified when your favorite accounts post or reply.", comment: "Feature announcement description for activity alerts.")
        }
    }

    private var actionButtonTitle: LocalizedStringResource {
        switch nuxID {
        case .draftsAnnouncement:
            return LocalizedStringResource("Try It Out", comment: "Primary action button on the post drafts feature announcement.")
        case .bookmarksAnnouncement:
            return LocalizedStringResource("View Bookmarks", comment: "Primary action button on the bookmarks feature announcement.")
        case .groupChatsAnnouncement:
            return LocalizedStringResource("Open Messages", comment: "Primary action button on the group chats feature announcement.")
        case .activitySubscriptions:
            return LocalizedStringResource("Manage Alerts", comment: "Primary action button on the activity alerts feature announcement.")
        }
    }

    private func completeAndDismiss() {
        performCompletion(action: .dismiss)
    }

    private func completeAndPerformFeatureAction() {
        performCompletion(action: .performFeature)
    }

    private func performCompletion(action: CompletionAction) {
        // Dismiss immediately even offline so a flaky network never traps the user.
        appState.nuxPresenter.markLocallyDismissed(nuxID)
        onDismiss()

        if action == .performFeature {
            navigateToFeature()
        }

        let preferencesManager = appState.preferencesManager
        let nuxRawValue = nuxID.rawValue
        Task { @MainActor in
            try? await preferencesManager.setNuxCompleted(nuxRawValue, completed: true)
        }
    }

    private func navigateToFeature() {
        switch nuxID {
        case .draftsAnnouncement:
            // Drafts live in the composer, so open it on the Home tab once this sheet has closed.
            let context = sceneContext
            context.navigationManager.updateCurrentTab(0)
            context.navigationManager.tabSelection?(0)
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 450_000_000)
                context.presentPostComposer()
            }
        case .bookmarksAnnouncement:
            sceneContext.navigationManager.updateCurrentTab(0)
            sceneContext.navigationManager.tabSelection?(0)
            sceneContext.navigationManager.navigate(to: .bookmarks, in: 0)
        case .groupChatsAnnouncement:
            // Select the Messages tab instead of pushing a second chat split view onto this stack.
            let chatTab = AppNavigationManager.chatTabIndex
            sceneContext.navigationManager.updateCurrentTab(chatTab)
            sceneContext.navigationManager.tabSelection?(chatTab)
        case .activitySubscriptions:
            sceneContext.navigationManager.updateCurrentTab(2)
            sceneContext.navigationManager.tabSelection?(2)
            sceneContext.navigationManager.navigate(to: .activitySubscriptions, in: 2)
        }
    }
}

private struct NuxAnnouncementSheetSizingModifier: ViewModifier {
    func body(content: Content) -> some View {
        #if os(macOS)
        content.frame(minWidth: 420, idealWidth: 460, minHeight: 380, idealHeight: 440)
        #else
        content
            .presentationDetents([.medium])
            .presentationDragIndicator(.visible)
        #endif
    }
}
