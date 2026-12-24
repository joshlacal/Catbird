//
//  StarterPackProfilesStep.swift
//  Catbird
//
//  Created for Bluesky social app parity (WS-H / G57).
//

import SwiftUI
import Petrel
import OSLog

struct StarterPackProfilesStep: View {
    @Binding var draft: StarterPackDraft
    @Environment(AppState.self) private var appState
    @Environment(\.catbirdTheme) private var theme
    
    @State private var searchQuery: String = ""
    @State private var searchResults: [AppBskyActorDefs.ProfileViewBasic] = []
    @State private var followingProfiles: [AppBskyActorDefs.ProfileViewBasic] = []
    @State private var isLoadingFollowing: Bool = false
    @State private var hasLoadedFollowing: Bool = false
    @State private var isSearching: Bool = false
    @State private var searchError: String?
    @State private var searchTask: Task<Void, Never>?
    
    private let logger = Logger(subsystem: "blue.catbird", category: "StarterPackProfilesStep")
    
    var body: some View {
        VStack(spacing: 0) {
            // Search Bar
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .foregroundColor(.secondary)
                
                TextField("Search people to add", text: $searchQuery)
                    .autocorrectionDisabled()
        .platformInsetGroupedListStyle()
                    .onChange(of: searchQuery) { _, newValue in
                        performSearch(query: newValue)
                    }
                
                if !searchQuery.isEmpty {
                    CatbirdIconButton(
                        systemImage: "xmark.circle.fill",
                        label: Text("Clear search", comment: "Button to clear the people search query."),
                        kind: .quiet,
                        size: .sm
                    ) {
                        searchQuery = ""
                        searchResults = []
                    }
                }
            }
            .padding(10)
            .background(Color.systemGray6)
            .catbirdClip(.md)
            .padding(.horizontal)
            .padding(.vertical, 8)
            
      if !draft.optedOutDIDs.isEmpty {
        CatbirdNotice(
          tone: .info,
          message: Text(
            "People who opted out are hidden from the public pack. Saving your edits removes them from its list.")
        )
        .padding(.horizontal, Space.screenMargin)
      }

      // Header stats
            HStack {
                Text(
                    "Selected (\(draft.profiles.count)/\(StarterPackDraft.maxProfilesCount))",
                    comment: "Header showing how many profiles are selected out of the maximum allowed. First placeholder is selected count, second is maximum count."
                )
                    .appFont(AppTextRole.headline)
                
                Spacer()
                
                if draft.profiles.count < StarterPackDraft.minProfilesCount {
                    Text(
                        "Add at least \(StarterPackDraft.minProfilesCount)",
                        comment: "Helper label showing the minimum number of profiles required in a starter pack."
                    )
                        .appFont(AppTextRole.caption)
                        .foregroundColor(.orange)
                } else if draft.profiles.count == StarterPackDraft.maxProfilesCount {
                    Text("Maximum reached")
                        .appFont(AppTextRole.caption)
                        .foregroundColor(.secondary)
                }
            }
            .padding(.horizontal)
            .padding(.vertical, 4)
            
            // Content
            if !searchQuery.isEmpty {
                searchResultsList
            } else {
                selectedProfilesList
            }
        }
        .task(id: appState.userDID) {
            await preloadFollowingIfNeeded()
        }
    }
    
    // MARK: - Search Results
    
    private var searchResultsList: some View {
        List {
            if isSearching {
                HStack {
                    Spacer()
                    ProgressView()
                    Spacer()
                }
                .listRowBackground(Color.clear)
            } else if searchResults.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "person.crop.circle.badge.questionmark")
                        .appFont(size: 36)
                        .foregroundColor(.secondary)
                    Text("No profiles found")
                        .appFont(AppTextRole.subheadline)
                        .foregroundColor(.secondary)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 20)
                .listRowBackground(Color.clear)
            } else {
                Section(header: Text("Search Results")) {
                    ForEach(searchResults, id: \.did) { profile in
                        searchResultRow(profile: profile)
                    }
                }
            }
        }
        .platformInsetGroupedListStyle()
    }
    
    private func searchResultRow(profile: AppBskyActorDefs.ProfileViewBasic) -> some View {
        let isSelected = draft.profiles.contains(where: { $0.did == profile.did })
        let isSelf = profile.did.didString() == appState.userDID
        let canAdd = draft.profiles.count < StarterPackDraft.maxProfilesCount
        
        return HStack(spacing: 12) {
            AsyncProfileImage(
        url: URL(string: profile.avatar?.uriString() ?? ""),
        displayName: profile.displayName, handle: profile.handle.description,
        size: 40, did: profile.did.didString(), labels: profile.labels)
            
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: profile.displayName ?? "@\(profile.handle)")
                    .appFont(AppTextRole.subheadline)
                    .fontWeight(.semibold)
                    .lineLimit(1)
                
                Text(verbatim: "@\(profile.handle)")
                    .appFont(AppTextRole.caption)
                    .foregroundColor(.secondary)
                    .lineLimit(1)
            }
            
            Spacer()
            
            if isSelf {
                Text("You", comment: "Badge indicating the search result row belongs to the current signed-in user.")
                    .appFont(AppTextRole.caption)
                    .foregroundColor(.secondary)
      } else if draft.optedOutDIDs.contains(profile.did) {
        CatbirdBadge("Opted Out", systemImage: "person.crop.circle.badge.minus", tone: .warning)
            } else if isSelected {
                CatbirdIconButton(
                    systemImage: "checkmark",
                    label: Text("Remove \(profile.displayName ?? profile.handle.description)", comment: "Accessibility label on button to remove a profile from the starter pack. Placeholder is the person's name or handle."),
                    kind: .tonal,
                    size: .sm
                ) {
                    draft.removeProfile(did: profile.did)
                }
            } else {
                CatbirdIconButton(
                    systemImage: "plus",
                    label: Text("Add \(profile.displayName ?? profile.handle.description)", comment: "Accessibility label on button to add a profile to the starter pack. Placeholder is the person's name or handle."),
                    kind: canAdd ? .primary : .muted,
                    size: .sm
                ) {
                    _ = draft.addProfile(profile)
                }
                .disabled(!canAdd)
            }
        }
        .padding(.vertical, 4)
    }
    
    // MARK: - Selected & Following Profiles
    
    private var selectedProfilesList: some View {
        List {
            if !draft.profiles.isEmpty {
                Section(
                    header: Text("Selected People"),
                    footer: Text("Swipe or tap ✕ to remove an account.", comment: "Hint below the selected people in a starter pack: swipe a row or tap its ✕ button to remove that person.")
                ) {
                    ForEach(draft.profiles, id: \.did) { profile in
                        HStack(spacing: Space.md) {
                            AsyncProfileImage(
                url: URL(string: profile.avatar?.uriString() ?? ""),
                displayName: profile.displayName, handle: profile.handle.description,
                size: AvatarSize.md, did: profile.did.didString(), labels: profile.labels)
                            
                            VStack(alignment: .leading, spacing: Space.hairline) {
                                Text(verbatim: profile.displayName ?? "@\(profile.handle)")
                                    .appFont(AppTextRole.subheadline.weight(.semibold))
                                    .lineLimit(1)
                                
                                Text(verbatim: "@\(profile.handle)")
                                    .appFont(AppTextRole.caption)
                                    .foregroundStyle(theme.text(.secondary))
                                    .lineLimit(1)
                            }
                            
                            Spacer()
                            
                            CatbirdIconButton(
                                systemImage: "xmark",
                                label: Text("Remove \(profile.displayName ?? profile.handle.description)", comment: "Accessibility label on button to remove a profile from the starter pack. Placeholder is the person's name or handle."),
                                kind: .muted,
                                size: .sm
                            ) {
                                draft.removeProfile(did: profile.did)
                            }
                        }
                        .padding(.vertical, Space.xs)
                    }
                    .onDelete { indexSet in
                        draft.profiles.remove(atOffsets: indexSet)
                    }
                }
            } else if followingProfiles.isEmpty && !isLoadingFollowing {
                VStack(spacing: Space.md) {
                    Image(systemName: "person.3")
                        .appFont(size: 40)
                        .foregroundStyle(theme.text(.secondary))
                    Text("No People Added Yet")
                        .appFont(AppTextRole.headline)
                    Text("Search above to add people to this starter pack.")
                        .appFont(AppTextRole.subheadline)
                        .foregroundStyle(theme.text(.secondary))
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, Space.xxl)
                .listRowBackground(Color.clear)
            }

            if isLoadingFollowing && followingProfiles.isEmpty {
                Section(header: Text("People You Follow")) {
                    HStack(spacing: Space.sm) {
                        ProgressView()
                        Text("Loading people you follow…")
                            .appFont(AppTextRole.subheadline)
                            .foregroundStyle(theme.text(.secondary))
                    }
                    .padding(.vertical, Space.sm)
                }
            } else if !followingProfiles.isEmpty {
                Section(header: Text("People You Follow")) {
                    ForEach(followingProfiles, id: \.did) { profile in
                        searchResultRow(profile: profile)
                    }
                }
            }
        }
        .platformInsetGroupedListStyle()
    }

    @MainActor
    private func preloadFollowingIfNeeded() async {
        guard !hasLoadedFollowing, !isLoadingFollowing,
              !appState.userDID.isEmpty,
              let client = appState.atProtoClient,
              let actor = try? ATIdentifier(string: appState.userDID) else { return }

        isLoadingFollowing = true
        defer { isLoadingFollowing = false }

        do {
            let params = AppBskyGraphGetFollows.Parameters(actor: actor, limit: 50, cursor: nil)
            let (code, output) = try await client.app.bsky.graph.getFollows(input: params)
            guard (200..<300).contains(code), let follows = output?.follows else { return }
            let selfDID = appState.userDID
            followingProfiles = follows
                .filter { $0.did.didString() != selfDID }
                .map { profile in
                    AppBskyActorDefs.ProfileViewBasic(
                        did: profile.did,
                        handle: profile.handle,
                        displayName: profile.displayName,
                        pronouns: profile.pronouns,
                        avatar: profile.avatar,
                        associated: profile.associated,
                        viewer: profile.viewer,
                        labels: profile.labels,
                        createdAt: profile.createdAt,
                        verification: profile.verification,
                        status: profile.status,
                        debug: profile.debug
                    )
                }
            hasLoadedFollowing = true
        } catch {
            logger.debug("Couldn't preload following list for starter pack picker: \(error.localizedDescription)")
        }
    }
    
    // MARK: - Search Execution
    
    private func performSearch(query: String) {
        searchTask?.cancel()
        
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            searchResults = []
            isSearching = false
            return
        }
        
        searchTask = Task {
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            
            guard let client = appState.atProtoClient else { return }
            
            await MainActor.run {
                isSearching = true
            }
            
            do {
                let params = AppBskyActorSearchActorsTypeahead.Parameters(q: trimmed, limit: 20)
                let (code, response) = try await client.app.bsky.actor.searchActorsTypeahead(input: params)
                
                guard !Task.isCancelled else { return }
                
                await MainActor.run {
                    if code >= 200 && code < 300, let actors = response?.actors {
                        self.searchResults = actors
                    } else {
                        self.searchResults = []
                    }
                    self.isSearching = false
                }
            } catch {
                guard !Task.isCancelled else { return }
                logger.error("Error searching actors: \(error.localizedDescription)")
                await MainActor.run {
                    self.isSearching = false
                    self.searchResults = []
                }
            }
        }
    }
}
