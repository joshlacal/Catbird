//
//  SuggestedProfilesSheet.swift
//  Catbird
//
//  Sheet view for suggested profiles
//

import SwiftUI
import Petrel
import OSLog

/// A sheet displaying suggested profiles for the user to follow
struct SuggestedProfilesSheet: View {
    let profiles: [AppBskyActorDefs.ProfileView]
    let category: String?
    @State private var expanded: [AppBskyActorDefs.ProfileView]?
    @State private var refreshID = 0
    @State private var isLoading = true
    @State private var viewer = ""
    let onSelect: (AppBskyActorDefs.ProfileView) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(AppState.self) private var appState
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.locale) private var locale
    
    private let logger = Logger(subsystem: "blue.catbird", category: "SuggestedProfilesSheet")
    
    private var visibleProfiles: [AppBskyActorDefs.ProfileView] {
        guard viewer == appState.userDID, !appState.isAccountSwitchSuspended else { return [] }
        return DiscoverySuggestions.visiblePeople(
            expanded ?? profiles, account: viewer, policy: appState.moderationPolicy
        )
    }

    private func onRefresh() { refreshID += 1 }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    if isLoading && visibleProfiles.isEmpty {
                        loadingView
                    } else if visibleProfiles.isEmpty {
                        emptyStateView
                    } else {
                        profilesListView
                    }
                }
                .padding(.vertical, 16)
            }
            .background(Color.dynamicGroupedBackground(appState.themeManager, currentScheme: colorScheme))
            .navigationTitle("Find Friends")
            #if os(iOS)
            .toolbarTitleDisplayMode(.large)
            #endif
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        onRefresh()
                    } label: {
                        Image(systemName: "arrow.triangle.2.circlepath")
                    }
                    .accessibilityLabel("Refresh Suggestions")
                    .disabled(isLoading)
                }
                
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") {
                        dismiss()
                    }
                }
            }
        }
        .task(id: refreshID) {
            let account = appState.userDID
            guard !account.isEmpty, !appState.isAccountSwitchSuspended, let client = appState.atProtoClient else {
                isLoading = false
                return
            }
            viewer = account
            isLoading = true
            defer { if !Task.isCancelled { isLoading = false } }
            guard let result = try? await DiscoverySuggestions.people(
                client: client, surface: .init(category: category, expanded: true)
            ), !Task.isCancelled, !appState.isAccountSwitchSuspended, appState.userDID == account,
               appState.atProtoClient === client else { return }
            expanded = result
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    .catbirdPresentationBackground()
    }
    
    private var loadingView: some View {
        VStack(spacing: 12) {
            ProgressView()
                .scaleEffect(1.2)
            
            Text("Finding profiles for you…")
                .appFont(AppTextRole.subheadline)
                .foregroundColor(.secondary)
        }
        .padding(.vertical, 24)
        .frame(maxWidth: .infinity)
        .background(Color.dynamicSecondaryBackground(appState.themeManager, currentScheme: colorScheme))
    .catbirdClip(.md)
        .mainContentFrame()
        .padding(.horizontal, 16)
    }
    
    private var emptyStateView: some View {
        ContentUnavailableView {
            Label("No Suggestions Right Now", systemImage: "person.2.slash")
        } description: {
            Text("Check back later for accounts you might like.")
        } actions: {
            Button("Try Again", action: onRefresh)
                .buttonStyle(.catbird(.primary, size: .md))
        }
        .padding(.vertical, 24)
        .mainContentFrame()
        .padding(.horizontal, 16)
    }
    
    private var profilesListView: some View {
        VStack(spacing: 12) {
            ForEach(visibleProfiles, id: \.did) { profile in
                profileCard(profile: profile)
            }
        }
        .mainContentFrame()
        .padding(.horizontal, 16)
    }
    
    private func profileCard(profile: AppBskyActorDefs.ProfileView) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Button {
                onSelect(profile)
            } label: {
                HStack(alignment: .top, spacing: 14) {
                    AsyncProfileImage(
                        url: URL(string: profile.avatar?.uriString() ?? ""), size: 56,
                        did: profile.did.didString(), labels: profile.labels)
                
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(alignment: .center, spacing: 6) {
                            Text(profile.displayName ?? profile.handle.description)
                                .appFont(AppTextRole.body.weight(.semibold))
                                .foregroundColor(Color.dynamicText(appState.themeManager, style: .primary, currentScheme: colorScheme))
                                .lineLimit(1)
                                .truncationMode(.tail)

                            if let badgeKind = VerificationBadge.kind(
                                for: profile.verification,
                                did: profile.did
                            ) {
                                VerificationBadgeView(kind: badgeKind)
                                    .appFont(AppTextRole.callout)
                            }
                        }
                    
                        Text(verbatim: "@\(profile.handle)")
                            .appFont(AppTextRole.subheadline)
                            .foregroundColor(Color.dynamicText(appState.themeManager, style: .secondary, currentScheme: colorScheme))
                            .lineLimit(1)
                            .truncationMode(.middle)
                    
                        if let description = profile.description, !description.isEmpty {
                            Text(description)
                                .appFont(AppTextRole.footnote)
                                .foregroundColor(Color.dynamicText(appState.themeManager, style: .tertiary, currentScheme: colorScheme))
                                .lineLimit(2)
                                .multilineTextAlignment(.leading)
                                .padding(.top, 2)
                        }
                    
                        HStack(spacing: 12) {
                            if let viewer = profile.viewer, let knownFollowers = viewer.knownFollowers, knownFollowers.count > 0 {
                                Label {
                                    Text(
                                        "\(knownFollowers.count) mutuals",
                                        comment: "Number of mutual followers on a suggested profile card"
                                    )
                                        .appFont(AppTextRole.caption)
                                } icon: {
                                    Image(systemName: "person.2.fill")
                                        .font(.system(size: 10))
                                }
                                .foregroundColor(Color.dynamicText(appState.themeManager, style: .secondary, currentScheme: colorScheme))
                            }
                        
                            if let createdAt = profile.createdAt {
                                Label {
                                    Text(
                                        "Joined \(formatJoinDate(createdAt))",
                                        comment: "Relative join date on a suggested profile card — variable is a relative time phrase"
                                    )
                                        .appFont(AppTextRole.caption)
                                } icon: {
                                    Image(systemName: "calendar")
                                        .font(.system(size: 10))
                                }
                                .foregroundColor(Color.dynamicText(appState.themeManager, style: .secondary, currentScheme: colorScheme))
                            }
                        }
                        .padding(.top, 4)
                    }
                
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint("Open profile")
            
            // Keep Follow outside the profile-navigation button so each action has its own hit target.
            EnhancedFollowButton(profile: profile)
        }
        .padding(16)
        .frame(maxWidth: .infinity)
        .background(
            Color.dynamicSecondaryBackground(appState.themeManager, currentScheme: colorScheme)
        )
        .overlay(
      Radius.md.shape
                .stroke(Color.dynamicBorder(appState.themeManager, currentScheme: colorScheme).opacity(0.3), lineWidth: 0.5)
        )
    .catbirdClip(.md)
    }
    
    private func formatJoinDate(_ date: ATProtocolDate) -> String {
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .abbreviated
        formatter.dateTimeStyle = .named
        formatter.locale = locale
        return formatter.localizedString(for: date.toDate, relativeTo: Date())
    }
}

#if DEBUG
#Preview("Suggested Profiles Sheet") {
  AsyncPreviewDataContent { appState in
    await PreviewData.suggestedProfiles(from: appState)
  } content: { _, profiles in
    SuggestedProfilesSheet(
      profiles: profiles,
      category: nil,
      onSelect: { _ in }
    )
  }
}
#endif
