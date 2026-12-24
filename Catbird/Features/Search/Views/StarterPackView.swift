//
//  StarterPackView.swift
//  Catbird
//
//  Created for Bluesky social app parity (WS-H / G56).
//

import SwiftUI
import Petrel
import OSLog

/// View for displaying a starter pack's details, member profiles, suggested feeds, and posts.
struct StarterPackView: View {
  enum StarterPackTab: Int, CaseIterable, Identifiable {
    case people
    case feeds
    case posts

    var id: Int { rawValue }

    var title: String {
      switch self {
      case .people:
        return String(localized: "People", comment: "People tab in starter pack")
      case .feeds:
        return String(localized: "Feeds", comment: "Feeds tab in starter pack")
      case .posts:
        return String(localized: "Posts", comment: "Posts tab in starter pack")
      }
    }
  }

  /// When UIKit presents the screen it already owns the loaded pack, the tabs and the Posts feed.
  struct HostedSection {
    let tab: StarterPackTab
    let pack: AppBskyGraphDefs.StarterPackView
    let reload: @MainActor () -> Void
  }

    let uri: ATProtocolURI
  @State private var fetchedPack: AppBskyGraphDefs.StarterPackView?
    @State private var isLoading = true
    @State private var error: Error?
  @Binding var path: CatbirdNavigationPath
  var hostedSection: HostedSection?
  private var starterPack: AppBskyGraphDefs.StarterPackView? { hostedSection?.pack ?? fetchedPack }
    @Environment(AppState.self) private var appState
    @Environment(\.catbirdTheme) private var theme
    @Environment(SceneNavigationContext.self) private var sceneContext: SceneNavigationContext?
    @Environment(\.dismiss) private var dismiss
    
    // Tabs state
    @State private var selectedTab: StarterPackTab = .people
    
    // Profiles state & Pagination
    @State private var allProfiles: [AppBskyGraphDefs.ListItemView] = []
    @State private var cursor: String?
    @State private var isLoadingMore = false
    
    // Follow All State
    @State private var isFollowingAll = false
    @State private var followAllError: String?
    /// Follow state changed on this screen, keyed by DID; overrides the loaded viewer state.
    @State private var followOverrides: [String: Bool] = [:]
    
    // Action Sheets & Dialogs
    @State private var showingShareSheet = false
    @State private var showingEditWizard = false
    @State private var showingCreateListAlert = false
    @State private var showingCreateListSheet = false
    @State private var isCloningMembers = false
    @State private var cloneMembersMessage: String?
    @State private var showingCloneMessageAlert = false
    @State private var showingReport = false
    @State private var showingDeleteConfirmation = false
    @State private var isDeleting = false
    @State private var deleteErrorMessage: String?
    
    var body: some View {
        Group {
      if isLoading && hostedSection == nil {
                loadingView
            } else if let error = error {
                errorView(error)
            } else if let pack = starterPack {
                packContentView(pack)
            } else {
                notFoundView
            }
        }
        .navigationTitle("Starter Pack")
        .modifier(StarterPackInlineTitleModifier())
        .toolbar {
            if let pack = starterPack {
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        showingShareSheet = true
                    } label: {
                        Image(systemName: "square.and.arrow.up")
                    }
                    .accessibilityLabel("Share Starter Pack")
                    .accessibilityHint("Share link, copy URL, or show QR code")
                }

                ToolbarItem(placement: .primaryAction) {
                    Menu {
                        if CopilotAvailability.isAvailable,
                           !appState.userDID.isEmpty,
                           appState.ageAccess.allows(.generalContent) {
                            Button {
                                let name = starterPackName(pack)
                                let description: String? = {
                                    if let record = pack.record.decoded(AppBskyGraphStarterpack.self) {
                                        return record.description
                                    }
                                    return nil
                                }()
                                let preview = AskCatbirdContextPreview(
                                    avatarURL: pack.creator.finalAvatarURL(),
                                    subtitle: "by @\(pack.creator.handle.description)",
                                    excerpt: description,
                                    countLabel: pack.list?.listItemCount.flatMap { count in
                                        count > 0 ? String(localized: "\(count) people", comment: "Member count in Ask Catbird starter pack header.") : nil
                                    }
                                )
                                sceneContext?.presentCopilot(
                                    context: .starterPack(
                                        uri: pack.uri.uriString(),
                                        name: name,
                                        creatorHandle: pack.creator.handle.description
                                    ),
                                    contextPreview: preview
                                )
                            } label: {
                                Label("Ask Catbird", systemImage: "sparkles")
                            }

                            Divider()
                        }
                        if pack.list?.uri != nil {
                            Button {
                                showingCreateListAlert = true
                            } label: {
                                Label("Create List from Starter Pack", systemImage: "list.bullet.rectangle")
                            }
                        }
                        
                        if isOwner(pack) {
                            if pack.list?.uri != nil {
                                Divider()
                            }
                            Button {
                                showingEditWizard = true
                            } label: {
                                Label("Edit Starter Pack", systemImage: "pencil")
                            }
                            Button(role: .destructive) {
                                showingDeleteConfirmation = true
                            } label: {
                                Label("Delete Starter Pack", systemImage: "trash")
                            }
                            .disabled(isDeleting)
                        } else {
                            if pack.list?.uri != nil {
                                Divider()
                            }
                            Button(role: .destructive) {
                                showingReport = true
                            } label: {
                                Label("Report Starter Pack", systemImage: "flag")
                            }
                        }
                    } label: {
                        Image(systemName: "ellipsis")
                            .accessibilityLabel("More Options")
                    }
                }
            }
        }
        .alert("Create List from Starter Pack", isPresented: $showingCreateListAlert) {
            Button("Create List") {
                showingCreateListSheet = true
            }
            Button("Cancel", role: .cancel) {}
        } message: {
      Text(
        "This will create a new independent curated list containing the visible members of this starter pack. You can edit the list name and description before saving."
      )
        }
        .confirmationDialog(
            "Delete this starter pack?",
            isPresented: $showingDeleteConfirmation,
            titleVisibility: .visible
        ) {
            Button("Delete Starter Pack", role: .destructive) {
                Task { await deleteStarterPack() }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("People who already joined keep following the accounts they followed. This can’t be undone.")
        }
        .alert("Couldn’t Delete Starter Pack", isPresented: Binding(
            get: { deleteErrorMessage != nil },
            set: { if !$0 { deleteErrorMessage = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(deleteErrorMessage ?? "")
        }
        .sheet(isPresented: $showingReport) {
            if let pack = starterPack, let client = appState.atProtoClient {
                let reportingService = ReportingService(client: client)
                ReportFormView(
                    reportingService: reportingService,
                    subject: reportingService.createRecordSubject(uri: pack.uri, cid: pack.cid),
                    contentDescription: String(
                        localized: "Starter pack “\(starterPackName(pack))”",
                        comment: "Description of the starter pack being reported — variable is the starter pack name"
                    )
                )
            }
        }
        .alert("List Created", isPresented: $showingCloneMessageAlert) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(cloneMembersMessage ?? "")
        }
        .sheet(isPresented: $showingShareSheet) {
            if let pack = starterPack {
                StarterPackShareView(starterPack: pack)
            }
        }
        .sheet(isPresented: $showingEditWizard) {
            if let pack = starterPack {
                StarterPackWizardView(mode: .edit(existingPack: pack)) { _ in
          if let hostedSection {
            hostedSection.reload()
          } else {
            Task { await fetchStarterPack() }
          }
                }
            }
        }
        .sheet(isPresented: $showingCreateListSheet) {
            if let pack = starterPack {
                let packName: String = {
                    if let starterpack = pack.record.decoded(AppBskyGraphStarterpack.self) {
                        return starterpack.name
                    }
                    return String(localized: "Copied List", comment: "Fallback name when creating a list from a starter pack")
                }()
                let packDescription: String = {
                    if let starterpack = pack.record.decoded(AppBskyGraphStarterpack.self) {
                        return starterpack.description ?? ""
                    }
                    return ""
                }()
                
                CreateListView(
                    initialName: packName,
                    initialDescription: packDescription,
                    initialPurpose: .appbskygraphdefscuratelist,
                    isPresentedAsSheet: true
                ) { createdList in
                    await handleListCreated(createdList, from: pack)
                }
            }
        }
    .task(id: hostedSection?.pack.cid) {
      if let hostedSection {
        isLoading = true
        if let client = appState.atProtoClient, let listURI = hostedSection.pack.list?.uri {
          await loadProfileList(client: client, listUri: listURI, cursor: nil)
        }
        isLoading = false
      } else {
        await fetchStarterPack()
      }
    }
    }
    
    // MARK: - List Cloning Helper
    
    private func handleListCreated(_ createdList: AppBskyGraphDefs.ListView, from pack: AppBskyGraphDefs.StarterPackView) async {
        let userDID = appState.userDID
        guard let sourceListUri = pack.list?.uri,
              let client = appState.atProtoClient,
              !userDID.isEmpty else {
            path.append(NavigationDestination.list(createdList.uri))
            return
        }
        
        isCloningMembers = true
        defer { isCloningMembers = false }
        
        do {
            logger.info("Copying members from starter pack backing list \(sourceListUri.uriString()) to curated list \(createdList.uri.uriString())")
            let copiedCount = try await StarterPackService.shared.copyMembersToCuratedList(
                client: client,
                sourceListUri: sourceListUri,
                targetListUri: createdList.uri,
                accountDID: userDID
            )
            logger.info("Successfully copied \(copiedCount) members")
        } catch {
            logger.error("Failed to copy members to list: \(error.localizedDescription)")
            cloneMembersMessage = String(
                localized: "Your list was created, but some people couldn’t be copied to it. You can add them from the list’s Manage Members screen.",
                comment: "Alert message when copying starter pack members to a new list partially fails"
            )
            showingCloneMessageAlert = true
        }
        
        path.append(NavigationDestination.list(createdList.uri))
    }
    // MARK: - Loading & Error States
    
    private var loadingView: some View {
        VStack(spacing: 24) {
            ProgressView()
                .controlSize(.large)
            
            Text("Loading starter pack…")
                .foregroundColor(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
    
    private func errorView(_ error: Error) -> some View {
        VStack(spacing: 16) {
            Image(systemName: "exclamationmark.triangle")
                .appFont(size: 48)
                .foregroundColor(.orange)
            
            Text("Couldn’t Load Starter Pack")
                .appFont(AppTextRole.headline)
            
            Text(
                UserFacingError.message(
                    for: error,
                    action: String(localized: "load this starter pack", comment: "Action phrase when loading a starter pack fails")
                ) ?? String(localized: "Try again.", comment: "Generic retry prompt")
            )
                .appFont(AppTextRole.subheadline)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal)
            
            Button {
                Task {
                    isLoading = true
                    self.error = nil
                    await fetchStarterPack()
                }
            } label: {
                Text("Try Again")
            }
            .buttonStyle(.catbird(.primary, size: .md))
            .padding(.top, 8)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
    
    private var notFoundView: some View {
        VStack(spacing: 16) {
            Image(systemName: "questionmark.circle")
                .appFont(size: 48)
                .foregroundColor(.secondary)
            
            Text("Starter Pack Not Found")
                .appFont(AppTextRole.headline)
            
            Text("This starter pack might have been deleted or is unavailable.")
                .appFont(AppTextRole.subheadline)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal)
            
            Button {
                if path.isEmpty {
                    dismiss()
                } else {
                    path.removeLast()
                }
            } label: {
                Text("Go Back")
            }
            .buttonStyle(.catbird(.primary, size: .md))
            .padding(.top, 8)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
    
    // MARK: - Main Content View
    
    @ViewBuilder
    private func packContentView(_ pack: AppBskyGraphDefs.StarterPackView) -> some View {
    let activeTab = hostedSection?.tab ?? selectedTab
    if activeTab == .posts {
            // FeedView owns its own scroll view, so show a compact bar + tab picker above it.
            VStack(spacing: Space.sm) {
                headerView(pack)
                    .padding(.top, Space.sm)
                tabPicker(pack)
                postsTabContent(pack)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        } else {
            // Scroll the entire header smoothly with the list and pin only the compact tab picker.
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0, pinnedViews: [.sectionHeaders]) {
                    packHeaderSection(pack)

                    Section {
            switch activeTab {
                        case .people:
              peopleTabRows()
                        case .feeds:
                            feedsTabRows(pack)
                        case .posts:
                            EmptyView()
                        }
                    } header: {
            if hostedSection == nil {
              VStack(spacing: 0) {
                tabPicker(pack)
                  .padding(.vertical, Space.sm)
                CatbirdHairline()
              }
              .background(theme.surface(.canvas))
            }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func packHeaderSection(_ pack: AppBskyGraphDefs.StarterPackView) -> some View {
        VStack(alignment: .leading, spacing: Space.md) {
            headerView(pack)
            
            if let starterpack = pack.record.decoded(AppBskyGraphStarterpack.self),
               let description = starterpack.description,
               !description.isEmpty {
                Text(description)
                    .appFont(AppTextRole.subheadline)
                    .foregroundStyle(theme.text(.primary))
                    .padding(.horizontal, Space.screenMargin)
            }
            
            statsView(pack)
            
            followAllButton(pack)

      if let list = pack.list,
        let target = ReferenceListOptOutTarget(
          viewer: appState.userDID, creator: pack.creator.did.didString(),
          list: list.uri, purpose: list.purpose, indexedRecord: list.viewer?.referenceListOptOut
        )
      {
        ReferenceListOptOutButton(target: target) {
          if let client = appState.atProtoClient {
            await loadProfileList(client: client, listUri: list.uri, cursor: nil)
          }
        }
        .id(target.list.uriString() + target.viewer)
        .padding(.horizontal, Space.screenMargin)
      }
            
            if let error = followAllError {
                CatbirdNotice(
                    tone: .error,
                    message: Text(error),
                    actionTitle: Text("Dismiss"),
                    action: { followAllError = nil }
                )
                .padding(.horizontal, Space.screenMargin)
            }
        }
        .padding(.top, Space.sm)
        .padding(.bottom, Space.xs)
    }
    
    // MARK: - Header & Stats
    
    private func headerView(_ pack: AppBskyGraphDefs.StarterPackView) -> some View {
        HStack(spacing: Space.md) {
            Button {
                path.append(NavigationDestination.profile(pack.creator.did.didString()))
            } label: {
                AsyncProfileImage(
                    url: URL(string: pack.creator.avatar?.uriString() ?? ""), size: AvatarSize.lg,
                    did: pack.creator.did.didString(), labels: pack.creator.labels)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("View @\(pack.creator.handle.description)")
            .padding(.leading, Space.screenMargin)
            
            VStack(alignment: .leading, spacing: Space.xs) {
                if let starterpack = pack.record.decoded(AppBskyGraphStarterpack.self) {
                    Text(starterpack.name)
                        .appFont(AppTextRole.title3.weight(.bold))
                        .foregroundStyle(theme.text(.primary))
                        .lineLimit(2)
                } else {
                    Text("Starter Pack", comment: "Fallback title for a starter pack detail screen")
                        .appFont(AppTextRole.title3.weight(.bold))
                        .foregroundStyle(theme.text(.primary))
                }
                
                Button {
                    path.append(NavigationDestination.profile(pack.creator.did.didString()))
                } label: {
                    Text(
                        "Created by @\(pack.creator.handle.description)",
                        comment: "Starter pack creator attribution — variable is the creator's handle"
                    )
                    .appFont(AppTextRole.subheadline)
                    .foregroundStyle(theme.accentText)
                    .lineLimit(1)
                }
                .buttonStyle(.plain)
                .accessibilityHint("Opens creator's profile")
            }
            
            Spacer(minLength: Space.sm)
        }
        .padding(.trailing, Space.screenMargin)
    }
    
    private func statsView(_ pack: AppBskyGraphDefs.StarterPackView) -> some View {
        HStack(spacing: 20) {
            VStack {
                let profileCount = pack.list?.listItemCount ?? allProfiles.count
                Text(profileCount, format: .number)
                    .appFont(AppTextRole.headline)
                
                Text("Profiles", comment: "Label under member count statistic in starter pack header")
                    .appFont(AppTextRole.caption)
                    .foregroundColor(.secondary)
            }
            
            VStack {
                Text(pack.feeds?.count ?? 0, format: .number)
                    .appFont(AppTextRole.headline)
                
                Text("Feeds", comment: "Label under feed count statistic in starter pack header")
                    .appFont(AppTextRole.caption)
                    .foregroundColor(.secondary)
            }
            
            if let joinedWeekCount = pack.joinedWeekCount {
                VStack {
                    Text(joinedWeekCount, format: .number)
                        .appFont(AppTextRole.headline)
                    
                    Text("Joined this week", comment: "Label under weekly joins statistic in starter pack header")
                        .appFont(AppTextRole.caption)
                        .foregroundColor(.secondary)
                }
            }
            
            if let joinedAllTimeCount = pack.joinedAllTimeCount {
                VStack {
                    Text(joinedAllTimeCount, format: .number)
                        .appFont(AppTextRole.headline)
                    
                    Text("All-time joins", comment: "Label under all-time joins statistic in starter pack header")
                        .appFont(AppTextRole.caption)
                        .foregroundColor(.secondary)
                }
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
        .padding(.horizontal, 12)
        .background(Color.systemGray6)
    .catbirdClip(.md)
        .padding(.horizontal)
    }
    
    // MARK: - Follow All Button
    
    private func isOwner(_ pack: AppBskyGraphDefs.StarterPackView) -> Bool {
        let userDID = appState.userDID
        guard !userDID.isEmpty else { return false }
        return pack.creator.did.didString() == userDID
    }
    
    private func starterPackName(_ pack: AppBskyGraphDefs.StarterPackView) -> String {
        if let starterpack = pack.record.decoded(AppBskyGraphStarterpack.self) {
            return starterpack.name
        }
        return String(localized: "Starter Pack", comment: "Fallback starter pack name")
    }
    
    private func isFollowed(_ subject: AppBskyActorDefs.ProfileView) -> Bool {
        followOverrides[subject.did.didString()] ?? (subject.viewer?.following != nil)
    }
    
    /// Whether Follow All would follow this member, taking follows changed on this screen into account.
    private func isEligibleForFollowAll(_ item: AppBskyGraphDefs.ListItemView, currentDID: String) -> Bool {
    guard item.subjectOptedOut != true else { return false }
        let subject = item.subject
        let did = subject.did.didString()
        if did == currentDID || isFollowed(subject) { return false }
        guard let viewer = subject.viewer else { return true }
        if viewer.muted == true || viewer.mutedByList != nil { return false }
        if viewer.blocking != nil || viewer.blockingByList != nil || viewer.blockedBy == true { return false }
        return true
    }
    
    private var eligibleMembersCount: Int {
        let currentDID = appState.userDID
        guard !currentDID.isEmpty else { return 0 }
        return allProfiles.filter { isEligibleForFollowAll($0, currentDID: currentDID) }.count
    }
    
    @ViewBuilder
    private func followAllButton(_ pack: AppBskyGraphDefs.StarterPackView) -> some View {
        if !isOwner(pack) {
            let count = eligibleMembersCount
            let allFollowed = count == 0 && !allProfiles.isEmpty
            
            Button {
                Task {
                    await followAllAction(pack)
                }
            } label: {
                HStack(spacing: 8) {
                    if isFollowingAll {
                        ProgressView()
                            .progressViewStyle(.circular)
                            .tint(.white)
                        Text("Following…")
                            .fontWeight(.semibold)
                    } else if allFollowed {
                        Image(systemName: "checkmark")
                            .fontWeight(.bold)
                        Text("All Followed")
                            .fontWeight(.semibold)
                    } else {
                        Image(systemName: "person.badge.plus")
                        if count > 0 {
                            Text(
                                "Follow All (\(count))",
                                comment: "Button to follow all unfollowed accounts in a starter pack — variable is the number of accounts"
                            )
                                .fontWeight(.semibold)
                        } else {
                            Text("Follow All", comment: "Button to follow all accounts in a starter pack")
                                .fontWeight(.semibold)
                        }
                    }
                }
            }
            .buttonStyle(.catbird(allFollowed ? .tonal : .primary, size: .md, fullWidth: true, isLoading: isFollowingAll))
            .disabled(isFollowingAll || allFollowed)
            .padding(.horizontal)
        }
    }
    
    private func followAllAction(_ pack: AppBskyGraphDefs.StarterPackView) async {
        let currentDID = appState.userDID
        guard let client = appState.atProtoClient,
              !currentDID.isEmpty else { return }
        isFollowingAll = true
        followAllError = nil
        defer { isFollowingAll = false }
        
        do {
            var membersToFollow = allProfiles
            if let listUri = pack.list?.uri {
                if cursor != nil || (pack.list?.listItemCount ?? 0) > allProfiles.count || allProfiles.isEmpty {
                    let fullList = try await StarterPackService.shared.fetchAllMembers(client: client, listUri: listUri)
                    membersToFollow = fullList
                }
            }
            let eligible = membersToFollow.filter { isEligibleForFollowAll($0, currentDID: currentDID) }
            
            guard !eligible.isEmpty else { return }
            
            try await StarterPackService.shared.bulkFollow(
                client: client,
                dids: eligible.map { $0.subject.did },
                via: ComAtprotoRepoStrongRef(uri: pack.uri, cid: pack.cid),
                accountDID: currentDID
            )
            
            for item in eligible {
                followOverrides[item.subject.did.didString()] = true
            }
            
            await appState.refreshSocialGraph()
        } catch {
            followAllError = UserFacingError.message(
                for: error,
                action: String(localized: "follow everyone", comment: "Action phrase when following all starter pack members fails")
            ) ?? String(
                localized: "Couldn’t follow everyone. Try again.",
                comment: "Error message when following all starter pack members fails"
            )
            logger.error("Failed to follow all: \(error.localizedDescription)")
        }
    }
    
    // MARK: - Tab Selector & Tabs
    
    private func availableTabs(_ pack: AppBskyGraphDefs.StarterPackView) -> [StarterPackTab] {
        if pack.list?.uri != nil {
            return [.people, .feeds, .posts]
        } else {
            return [.people, .feeds]
        }
    }
    
    private func tabPicker(_ pack: AppBskyGraphDefs.StarterPackView) -> some View {
        let tabs = availableTabs(pack)
        return Picker("Tabs", selection: $selectedTab) {
            ForEach(tabs) { tab in
                switch tab {
                case .people:
                    let count = pack.list?.listItemCount ?? allProfiles.count
                    Text(
                        "People (\(count))",
                        comment: "Starter pack tab title showing number of member profiles"
                    ).tag(tab)
                case .feeds:
                    let count = pack.feeds?.count ?? 0
                    Text(
                        "Feeds (\(count))",
                        comment: "Starter pack tab title showing number of feeds"
                    ).tag(tab)
                case .posts:
                    Text("Posts", comment: "Starter pack tab title for member posts").tag(tab)
                }
            }
        }
        .pickerStyle(.segmented)
        .padding(.horizontal)
    }
    
    // MARK: - People Tab Content
    
    @ViewBuilder
  private func peopleTabRows() -> some View {
    if isLoading {
      loadingView
    } else if allProfiles.isEmpty && !isLoadingMore {
            VStack(spacing: Space.md) {
                Image(systemName: "person.2.slash")
                    .appFont(AppTextRole.title1)
                    .foregroundStyle(theme.text(.secondary))
                Text("No Profiles")
                    .appFont(AppTextRole.headline)
                    .foregroundStyle(theme.text(.secondary))
            }
            .frame(maxWidth: .infinity)
            .padding(.top, Space.x4l)
        } else {
            ForEach(Array(allProfiles.enumerated()), id: \.element.uri) { index, item in
                memberRow(item: item, index: index)
            }
            
            if isLoadingMore {
                HStack {
                    Spacer()
                    ProgressView()
                    Spacer()
                }
                .padding(Space.lg)
            }
        }
    }
    
    private func memberRow(item: AppBskyGraphDefs.ListItemView, index: Int) -> some View {
        let subject = item.subject
        let didString = subject.did.didString()
        let isFollowing = isFollowed(subject)
        let isSelf = didString == appState.userDID
        
        return VStack(spacing: 0) {
            HStack(spacing: 12) {
                Button {
                    path.append(NavigationDestination.profile(didString))
                } label: {
                    HStack(spacing: 12) {
                        AsyncProfileImage(
                            url: URL(string: subject.avatar?.uriString() ?? ""), size: 44,
                            did: didString, labels: subject.labels)
                        
                        VStack(alignment: .leading, spacing: 4) {
                            Text(subject.displayName ?? "@\(subject.handle)")
                                .appFont(AppTextRole.headline)
                                .foregroundColor(.primary)
                                .lineLimit(1)
                            
                            Text(verbatim: "@\(subject.handle)")
                                .appFont(AppTextRole.subheadline)
                                .foregroundColor(.secondary)
                                .lineLimit(1)
                            
              if item.subjectOptedOut == true {
                CatbirdBadge("Opted Out", systemImage: "person.crop.circle.badge.minus", tone: .warning)
              }
                            if let description = subject.description, !description.isEmpty {
                                Text(description)
                                    .appFont(AppTextRole.caption)
                                    .foregroundColor(.secondary)
                                    .lineLimit(2)
                            }
                        }
                    }
                }
                .buttonStyle(.plain)
                
                Spacer()
                
        if !isSelf && item.subjectOptedOut != true {
                    FollowButton(state: isFollowing ? .following : .notFollowing, size: .compact) {
                        Task {
                            await toggleMemberFollow(did: didString, isFollowing: isFollowing)
                        }
                    }
                }
            }
            .padding(.horizontal)
            .padding(.vertical, 10)
            
            if index < allProfiles.count - 1 {
                Divider()
                    .padding(.leading, 68)
            }
        }
        .onAppear {
            if index == allProfiles.count - 3 {
                Task {
                    await loadMoreProfiles()
                }
            }
        }
    }
    
    private func toggleMemberFollow(did: String, isFollowing: Bool) async {
        do {
            if isFollowing {
                if try await appState.unfollow(did: did) {
                    followOverrides[did] = false
                }
            } else {
                if try await appState.follow(did: did) {
                    followOverrides[did] = true
                }
            }
        } catch {
            logger.error("Error toggling follow for \(did): \(error.localizedDescription)")
            appState.toastManager.showError(
                error,
                action: isFollowing
                    ? String(
                        localized: "unfollow this account",
                        comment: "Action phrase when unfollowing an account fails."
                    )
                    : String(
                        localized: "follow this account",
                        comment: "Action phrase when following an account fails."
                    )
            )
        }
    }
    
    // MARK: - Deletion
    
    private func deleteStarterPack() async {
        guard let pack = starterPack, let client = appState.atProtoClient else { return }
        isDeleting = true
        defer { isDeleting = false }
        do {
            try await StarterPackService.shared.deleteStarterPack(
                client: client,
                starterPack: pack,
                accountDID: appState.userDID
            )
            appState.toastManager.show(
                ToastItem(
                    message: String(localized: "Starter pack deleted", comment: "Toast message shown after deleting a starter pack"),
                    icon: "trash"
                )
            )
            if !path.isEmpty {
                path.removeLast()
            }
        } catch {
            logger.error("Failed to delete starter pack: \(error.localizedDescription)")
            deleteErrorMessage = UserFacingError.message(
                for: error,
                action: String(localized: "delete this starter pack", comment: "Action phrase when deleting a starter pack fails")
            ) ?? String(localized: "Try again.", comment: "Generic retry prompt")
        }
    }
    
    // MARK: - Feeds Tab Content
    
    @ViewBuilder
    private func feedsTabRows(_ pack: AppBskyGraphDefs.StarterPackView) -> some View {
        if let feeds = pack.feeds, !feeds.isEmpty {
            ForEach(feeds, id: \.uri) { feed in
                feedRow(feed: feed, isLast: feed.uri == feeds.last?.uri)
            }
        } else {
            VStack(spacing: Space.md) {
                Image(systemName: "rectangle.grid.1x2")
                    .appFont(AppTextRole.title1)
                    .foregroundStyle(theme.text(.secondary))
                Text("No Suggested Feeds")
                    .appFont(AppTextRole.headline)
                    .foregroundStyle(theme.text(.secondary))
            }
            .frame(maxWidth: .infinity)
            .padding(.top, Space.x4l)
        }
    }
    
    private func feedRow(feed: AppBskyFeedDefs.GeneratorView, isLast: Bool) -> some View {
        Button {
            appState.feedGeneratorInfoCache.store(feed)
            path.append(NavigationDestination.feed(feed.uri))
        } label: {
            VStack(spacing: 0) {
                HStack(spacing: 12) {
                    if let avatar = feed.avatar {
                        AsyncImage(url: URL(string: avatar.uriString())) { image in
                            image
                                .resizable()
                                .aspectRatio(contentMode: .fill)
                        } placeholder: {
                            Color.gray.opacity(0.2)
                        }
                        .frame(width: 44, height: 44)
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                    } else {
                        RoundedRectangle(cornerRadius: 8)
                            .fill(Color.gray.opacity(0.2))
                            .frame(width: 44, height: 44)
                            .overlay(
                                Image(systemName: "rectangle.grid.1x2")
                                    .foregroundColor(.gray)
                            )
                    }
                    
                    VStack(alignment: .leading, spacing: 4) {
                        Text(feed.displayName)
                            .appFont(AppTextRole.headline)
                            .foregroundColor(.primary)
                        
                        Text(
                            "By @\(feed.creator.handle.description)",
                            comment: "Feed creator attribution in starter pack — variable is the creator's handle"
                        )
                            .appFont(AppTextRole.subheadline)
                            .foregroundColor(.secondary)
                        
                        if let description = feed.description, !description.isEmpty {
                            Text(description)
                                .appFont(AppTextRole.caption)
                                .foregroundColor(.secondary)
                                .lineLimit(2)
                        }
                    }
                    
                    Spacer()
                    
                    Image(systemName: "chevron.forward")
                        .appFont(AppTextRole.caption)
                        .foregroundColor(.secondary)
                }
                .padding(.horizontal)
                .padding(.vertical, 10)
                
                if !isLast {
                    Divider()
                        .padding(.leading, 68)
                }
            }
        }
        .buttonStyle(.plain)
    }
    
    // MARK: - Posts Tab Content
    
    @ViewBuilder
    private func postsTabContent(_ pack: AppBskyGraphDefs.StarterPackView) -> some View {
        if let listUri = pack.list?.uri {
            FeedView(
                fetch: .list(listUri),
                path: $path,
                selectedTab: .constant(0)
            )
        } else {
            VStack(spacing: 12) {
                Image(systemName: "bubble.left.and.bubble.right")
                    .font(.system(size: 36))
                    .foregroundColor(.secondary)
                Text("No Backing List")
                    .appFont(AppTextRole.headline)
                    .foregroundColor(.secondary)
                Text("Posts cannot be loaded because this starter pack has no backing member list.")
                    .appFont(AppTextRole.subheadline)
                    .foregroundColor(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
    
    // MARK: - Network Fetching
    
    private func fetchStarterPack() async {
        guard let client = appState.atProtoClient else {
            error = NSError(
                domain: "StarterPackView",
                code: 0,
                userInfo: [
                    NSLocalizedDescriptionKey: String(
                        localized: "Not logged in",
                        comment: "Error when attempting to load a starter pack without an active session"
                    )
                ]
            )
            isLoading = false
            return
        }
        
        isLoading = true
        error = nil
        allProfiles = []
        cursor = nil
        
        do {
            let input = AppBskyGraphGetStarterPack.Parameters(starterPack: uri)
            let response = try await client.app.bsky.graph.getStarterPack(input: input)
            
            if let packData = response.data {
        self.fetchedPack = packData.starterPack
                
                if let listUri = packData.starterPack.list?.uri {
                    await loadProfileList(client: client, listUri: listUri, cursor: nil)
                }
            } else {
                self.error = NSError(
                    domain: "StarterPackView",
                    code: 0,
                    userInfo: [
                        NSLocalizedDescriptionKey: String(
                            localized: "No data returned",
                            comment: "Error when the server returns an empty starter pack response"
                        )
                    ]
                )
            }
        } catch {
            self.error = error
        }
        
        isLoading = false
    }
    
    private func loadProfileList(client: ATProtoClient, listUri: ATProtocolURI, cursor: String?) async {
        if cursor == nil {
            allProfiles = []
            self.cursor = nil
        }
        
        do {
            let input = AppBskyGraphGetList.Parameters(
                list: listUri,
                limit: 30,
                cursor: cursor
            )
            let (responseCode, data) = try await client.app.bsky.graph.getList(input: input)
            
            if (200...299).contains(responseCode), let data = data {
                if cursor == nil {
                    allProfiles = data.items
                } else {
                    allProfiles.append(contentsOf: data.items)
                }
                self.cursor = data.cursor
            }
        } catch {
            logger.error("Error loading profile list: \(error.localizedDescription)")
        }
    }
    
    private func loadMoreProfiles() async {
        guard let pack = starterPack,
              let listUri = pack.list?.uri,
              let currentCursor = cursor,
              !isLoadingMore,
              let client = appState.atProtoClient else {
            return
        }
        
        isLoadingMore = true
        await loadProfileList(client: client, listUri: listUri, cursor: currentCursor)
        isLoadingMore = false
    }
}

private struct StarterPackInlineTitleModifier: ViewModifier {
    func body(content: Content) -> some View {
        #if os(iOS)
        content.toolbarTitleDisplayMode(.inline)
        #else
        content
        #endif
    }
}

#if DEBUG
#Preview("StarterPackView") {
    @Previewable @State var path = CatbirdNavigationPath()
  NavigationStack(path: $path) {
    StarterPackView(
      uri: #atURI("at://did:plc:z72i7hdynmk6r22z27h6tvur/app.bsky.graph.starterpack/example"),
      path: $path
    )
  }
  .previewWithAuthenticatedState()
}
#endif
