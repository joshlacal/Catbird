import CatbirdMLSCore
import NukeUI
import OSLog
import Petrel
import SwiftUI

// MARK: - Contact Search List

/// Shared contact search component for both Bluesky DM and Catbird Group modes.
/// Handles AT Protocol typeahead search, "People You Follow" default list,
/// and both single-select (tap → callback) and multi-select (tap → toggle) modes.
struct ContactSearchList: View {
  enum SelectionMode {
    case single   // tap fires onSingleSelect callback
    case multi    // tap toggles in selectedDIDs, shows checkmarks
  }

  let selectionMode: SelectionMode
  let showMLSStatus: Bool
  var requiresBlueskyMessageability = true
  /// When true (Encrypted Group Smart Split), every contact remains selectable even if
  /// not yet enrolled in encrypted chat — they will be routed to a scoped invite link.
  var allowSmartSplitSelection = false

  /// Multi-select: bound set of selected DIDs
  @Binding var selectedDIDs: Set<String>
  /// Multi-select: bound ordered list for chip display
  @Binding var selectionOrder: [String]
  /// Multi-select: bound profile details for selected contacts
  @Binding var selectedProfiles: [String: MLSParticipantViewModel]
  /// Single-select: called when a contact is tapped; the row shows progress
  /// until it returns
  var onSingleSelect: (@MainActor (any ProfileDisplayable) async -> Void)?
  /// Multi-select with encryption status: called with each person's encrypted chat answer.
  var onMLSCapabilityChange: (@MainActor (String, MLSChatCapabilityStatus) -> Void)?

  @Environment(AppState.self) private var appState
  @Environment(\.catbirdTheme) private var theme
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var searchText = ""
  @State private var searchResults: [AppBskyActorDefs.ProfileViewBasic] = []
  @State private var mlsSearchResults: [MLSParticipantViewModel] = []
  @State private var followingProfiles: [AppBskyActorDefs.ProfileView] = []
  @State private var isSearching = false
  @State private var isLoadingFollows = true
  @State private var followsError: (any Error)?
  @State private var searchError: (any Error)?
  @State private var searchTask: Task<Void, Never>?
  @State private var searchGeneration = UUID()

  /// DID of the contact whose conversation is being started, if any
  @State private var startingDID: String?
  @State private var availabilityCoordinator = ContactMLSAvailabilityCoordinator()
  @State private var blueskyChatAvailability: [String: Bool] = [:]

  private let logger = Logger(subsystem: "blue.catbird", category: "ContactSearchList")
  private let searchDebounceInterval: Duration = .milliseconds(300)

  var body: some View {
    VStack(spacing: 0) {
      // Selected chips (multi-select only)
      if selectionMode == .multi && !selectedDIDs.isEmpty {
        selectedChipsView
      }

      // Plain rows straight on the page, not the grouped `List` of other form content.
      SwiftUI.List { rows }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .themedPrimaryBackground(appState.themeManager, appSettings: appState.appSettings)
    }
    .themedPrimaryBackground(appState.themeManager, appSettings: appState.appSettings)
    #if os(iOS)
    .searchable(
      text: $searchText,
      placement: .navigationBarDrawer(displayMode: .always),
      prompt: "Search by name or handle"
    )
    #else
    .searchable(
      text: $searchText,
      placement: .sidebar,
      prompt: "Search by name or handle"
    )
    #endif
    .autocorrectionDisabled()
    #if os(iOS)
    .textInputAutocapitalization(.never)
    #endif
    .onChange(of: searchText) { _, newValue in
      handleSearchTextChange(newValue)
    }
    .onChange(of: appState.userDID) { _, newDID in
      searchGeneration = UUID()
      searchTask?.cancel()
      searchResults = []
      mlsSearchResults = []
      followingProfiles = []
      followsError = nil
      isLoadingFollows = true
      availabilityCoordinator.reset(accountDID: newDID)
      blueskyChatAvailability = [:]
      Task { await loadFollowing() }
    }
    .onDisappear {
      searchTask?.cancel()
      availabilityCoordinator.cancelAll()
    }
    .task {
      await loadFollowing()
    }
  }

  // MARK: - Selected Chips

  @ViewBuilder
  private var selectedChipsView: some View {
    VStack(alignment: .leading, spacing: 0) {
      HStack {
        Text(
          "Selected (\(selectedDIDs.count))",
          comment: "Count of selected contacts in group member picker (%lld = selected count)"
        )
        .appFont(AppTextRole.subheadline)
        .foregroundStyle(theme.text(.secondary))
        Spacer()
        Button("Clear") {
          Motion.withAnimation(Motion.enter, reduceMotion: reduceMotion) {
            selectedDIDs.removeAll()
            selectionOrder.removeAll()
            selectedProfiles.removeAll()
          }
        }
        .buttonStyle(.catbird(.quiet, size: .sm))
      }
      .padding(.leading, Space.screenMargin)

      ScrollView(.horizontal, showsIndicators: false) {
        HStack(spacing: Space.sm) {
          ForEach(selectionOrder, id: \.self) { did in
            if let profile = selectedProfiles[did] {
              ParticipantChip(participant: profile) {
                Motion.withAnimation(Motion.enter, reduceMotion: reduceMotion) {
                  selectedDIDs.remove(did)
                  selectionOrder.removeAll { $0 == did }
                  selectedProfiles.removeValue(forKey: did)
                }
              }
            }
          }
        }
        .padding(.horizontal, Space.screenMargin)
        .padding(.bottom, Space.sm)
      }
      CatbirdHairline()
    }
  }

  // MARK: - List Sections

  @ViewBuilder
  private var rows: some View {
    if !isLookedUp(searchText) {
      followingSection
    } else if let searchError {
      SearchErrorView(error: searchError) { handleSearchTextChange(searchText) }
        .listRowSeparator(.hidden)
        .listRowBackground(Color.clear)
    } else if hasMatches {
      // Matches stay until the next ones arrive, so the rows don't blink with every letter.
      searchResultsSection
    } else if isSearching {
      searchingRow
    } else {
      ContentUnavailableView.search(text: searchText)
        .listRowSeparator(.hidden)
        .listRowBackground(Color.clear)
    }
  }

  @ViewBuilder
  private var searchingRow: some View {
    HStack {
      Spacer()
      ProgressView("Searching…")
      Spacer()
    }
    .listRowSeparator(.hidden)
    .listRowBackground(Color.clear)
  }

  @ViewBuilder
  private var searchResultsSection: some View {
    Section("Search Results") {
      switch selectionMode {
      case .single:
        ForEach(searchResults, id: \.did) { profile in
          ChatProfileRowView(
            profile: profile,
            isStartingConversation: startingDID == profile.did.didString(),
            requiresBlueskyMessageability: requiresBlueskyMessageability,
            onSelect: { startConversation(with: profile) }
          )
          .disabled(startingDID != nil)
          .listRowBackground(Color.clear)
        }
      case .multi:
        ForEach(mlsSearchResults, id: \.id) { participant in
          participantRow(
            participant,
            blueskyAvailable: blueskyChatAvailability[participant.id] ?? true
          )
          .listRowBackground(Color.clear)
        }
      }
    }
  }

  @ViewBuilder
  private var followingSection: some View {
    if !followingProfiles.isEmpty {
      Section("People You Follow") {
        switch selectionMode {
        case .single:
          ForEach(followingProfiles, id: \.did) { profile in
            ChatProfileRowView(
              profile: profile,
              isStartingConversation: startingDID == profile.did.didString(),
              requiresBlueskyMessageability: requiresBlueskyMessageability,
              onSelect: { startConversation(with: profile) }
            )
            .disabled(startingDID != nil)
            .listRowBackground(Color.clear)
          }
        case .multi:
          ForEach(followingProfiles, id: \.did) { profile in
            let did = profile.did.didString()
            let participant = MLSParticipantViewModel(
              id: did,
              handle: profile.handle.description,
              displayName: profile.displayName,
              avatarURL: profile.avatar.flatMap { URL(string: $0.uriString()) }
            )
            participantRow(
              participant,
              blueskyAvailable: blueskyAddable(
                chatSetting: profile.associated?.chat?.allowIncoming,
                followedBy: profile.viewer?.followedBy != nil
              )
            )
            .listRowBackground(Color.clear)
          }
        }
      }
    } else if isLoadingFollows {
      HStack {
        Spacer()
        ProgressView("Loading…")
        Spacer()
      }
      .listRowSeparator(.hidden)
      .listRowBackground(Color.clear)
    } else if let followsError {
      ErrorStateView(
        error: followsError,
        title: String(localized: "Couldn’t Load Following"),
        style: .overlay,
        retryAction: { Task { await loadFollowing() } }
      )
      .listRowSeparator(.hidden)
      .listRowBackground(Color.clear)
    } else {
      CatbirdEmptyState(
        "No Follows", message: "You aren’t following anyone yet. Search for someone by name or handle."
      )
      .listRowSeparator(.hidden)
      .listRowBackground(Color.clear)
    }
  }

  @ViewBuilder
  private func participantRow(
    _ participant: MLSParticipantViewModel,
    blueskyAvailable: Bool
  ) -> some View {
    let rowState = availabilityCoordinator.rowState(for: participant.id)
    let isChecking = rowState == .checking
    if showMLSStatus && allowSmartSplitSelection {
      let isCapable = rowState == .resolved(.capable)
      let subtitle: String = isChecking
        ? String(localized: "Checking…", comment: "Short subtitle while checking encrypted chat status in Smart Split picker")
        : String(localized: "Invite via link", comment: "Subtitle for contacts who will receive a scoped encrypted group invite link")
      ParticipantRow(
        participant: participant,
        isSelected: selectedDIDs.contains(participant.id),
        isMLSAvailable: isCapable,
        showsEncryptionBadge: isCapable,
        unavailableLabel: subtitle
      ) {
        toggleParticipant(participant)
      }
      .task(id: "\(appState.userDID):\(participant.id)") {
        if availabilityCoordinator.availability[participant.id] == nil {
          requestMLSAvailabilityCheck(for: [participant.id], prioritize: true)
        }
      }
    } else if showMLSStatus && (isChecking || rowState == .resolved(.unknown)) {
      checkingOrUnknownParticipantRow(participant, isChecking: isChecking)
    } else {
      let isAvailable = showMLSStatus ? rowState == .resolved(.capable) : blueskyAvailable
      ParticipantRow(
        participant: participant,
        isSelected: selectedDIDs.contains(participant.id),
        isMLSAvailable: isAvailable,
        showsEncryptionBadge: showMLSStatus,
        unavailableLabel: showMLSStatus
          ? String(localized: "Encrypted chat not available yet", comment: "Subtitle when a contact does not support encrypted chat yet")
          : String(localized: "Can’t be added", comment: "Subtitle when a contact cannot be added to a Bluesky group")
      ) {
        if isAvailable { toggleParticipant(participant) }
      }
      .disabled(!isAvailable)
      .opacity(isAvailable ? 1.0 : 0.6)
    }
  }

  @ViewBuilder
  private func checkingOrUnknownParticipantRow(
    _ participant: MLSParticipantViewModel,
    isChecking: Bool
  ) -> some View {
    Button {
      retryMLSAvailabilityCheck(for: participant.id)
    } label: {
      HStack(spacing: Space.md) {
        AsyncProfileImage(
          url: participant.avatarURL, displayName: participant.displayName, handle: participant.handle,
          size: AvatarSize.md, did: participant.id)
        VStack(alignment: .leading, spacing: Space.xs) {
          if let displayName = participant.displayName {
            Text(verbatim: displayName)
              .appFont(AppTextRole.callout)
              .foregroundStyle(.primary)
              .lineLimit(1)
          }
          Text(verbatim: "@\(participant.handle)")
            .appFont(AppTextRole.caption)
            .foregroundStyle(.secondary)
            .lineLimit(1)
          Group {
            if isChecking {
              Text("Checking encrypted chat…")
            } else {
              Text("Couldn’t check encrypted chat")
            }
          }
          .appFont(AppTextRole.caption)
          .foregroundStyle(.secondary)
        }
        Spacer()
        if isChecking {
          ProgressView()
        } else {
          Label("Retry", systemImage: "arrow.clockwise")
            .appFont(AppTextRole.caption)
        }
      }
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .disabled(isChecking)
    .accessibilityHint(
      isChecking
        ? Text(verbatim: "")
        : Text("Checks whether this person can use encrypted chat")
    )
    .task(id: "\(appState.userDID):\(participant.id)") {
      if availabilityCoordinator.availability[participant.id] == nil {
        requestMLSAvailabilityCheck(for: [participant.id], prioritize: true)
      }
    }
  }

  // MARK: - Single-Select Helpers

  /// Starts one conversation at a time; the tapped row shows progress and the
  /// list unlocks again if starting fails.
  private func startConversation(with profile: any ProfileDisplayable) {
    guard startingDID == nil, let onSingleSelect else { return }
    let did = profile.did.didString()
    startingDID = did
    Task { @MainActor in
      await onSingleSelect(profile)
      if startingDID == did { startingDID = nil }
    }
  }

  // MARK: - Multi-Select Helpers

  private func toggleParticipant(_ participant: MLSParticipantViewModel) {
    Motion.withAnimation(Motion.enter, reduceMotion: reduceMotion) {
      if selectedDIDs.contains(participant.id) {
        selectedDIDs.remove(participant.id)
        selectionOrder.removeAll { $0 == participant.id }
        selectedProfiles.removeValue(forKey: participant.id)
      } else {
        selectedDIDs.insert(participant.id)
        selectionOrder.append(participant.id)
        selectedProfiles[participant.id] = participant
      }
    }
  }

  /// Local heuristic mirroring ChatProfileRowView's 1:1 messageability check:
  /// users whose chat settings exclude the current user can't be added to a
  /// Bluesky group either (the server would reject them at creation).
  private func blueskyAddable(chatSetting: String?, followedBy: Bool) -> Bool {
    switch chatSetting ?? "all" {
    case "none":
      return false
    case "following":
      return followedBy
    default:
      return true
    }
  }

  // MARK: - Search Logic

  /// One letter is not enough to look for someone.
  private func isLookedUp(_ text: String) -> Bool {
    text.count >= 2
  }

  private var hasMatches: Bool {
    switch selectionMode {
    case .single: !searchResults.isEmpty
    case .multi: !mlsSearchResults.isEmpty
    }
  }

  private func handleSearchTextChange(_ newValue: String) {
    let generation = UUID()
    searchGeneration = generation
    searchTask?.cancel()
    if searchError != nil {
      // What is still held answers an earlier search, not the one that failed.
      searchResults = []
      mlsSearchResults = []
      searchError = nil
    }
    if isLookedUp(newValue) {
      isSearching = true
      searchTask = Task {
        do {
          try await Task.sleep(for: searchDebounceInterval)
          await performSearch(query: newValue, generation: generation)
        } catch {
          // Cancelled
        }
      }
    } else {
      isSearching = false
      searchResults = []
      mlsSearchResults = []
    }
  }

  @MainActor
  private func isCurrentSearch(query: String, generation: UUID, accountDID: String) -> Bool {
    !Task.isCancelled && searchGeneration == generation && searchText == query && appState.userDID == accountDID
  }

  @MainActor
  private func performSearch(query: String, generation: UUID) async {
    let accountDID = appState.userDID
    guard isCurrentSearch(query: query, generation: generation, accountDID: accountDID) else { return }
    isSearching = true
    defer {
      if searchGeneration == generation && appState.userDID == accountDID { isSearching = false }
    }

    do {
      guard let client = appState.atProtoClient else { throw Petrel.NetworkError.authenticationRequired }
      let rawTerm = query.trimmingCharacters(in: .whitespacesAndNewlines)
      let term = rawTerm.hasPrefix("@") ? String(rawTerm.dropFirst()) : rawTerm
      let isExactCandidate = term.contains(".") || term.hasPrefix("did:")

      async let typeaheadTask: Result<(Int, AppBskyActorSearchActorsTypeahead.Output?), Error> = {
        do {
          let params = AppBskyActorSearchActorsTypeahead.Parameters(q: term, limit: 20)
          let res = try await client.app.bsky.actor.searchActorsTypeahead(input: params)
          return .success(res)
        } catch {
          return .failure(error)
        }
      }()

      async let exactProfileTask: AppBskyActorDefs.ProfileViewDetailed? = {
        guard isExactCandidate else { return nil }
        do {
          let (code, profile) = try await client.app.bsky.actor.getProfile(
            input: .init(actor: try ATIdentifier(string: term))
          )
          return (200..<300).contains(code) ? profile : nil
        } catch {
          return nil
        }
      }()

      let typeaheadResult = await typeaheadTask
      let exactProfile = await exactProfileTask
      guard isCurrentSearch(query: query, generation: generation, accountDID: accountDID) else { return }

      var actors: [AppBskyActorDefs.ProfileViewBasic] = []
      var typeaheadCode: Int?
      var typeaheadError: Error?

      switch typeaheadResult {
      case .success(let (code, response)):
        typeaheadCode = code
        actors = response?.actors ?? []
      case .failure(let error):
        typeaheadError = error
      }

      if let exact = exactProfile {
        let exactDid = exact.did.didString()
        actors.removeAll { $0.did.didString() == exactDid }
        let basic = AppBskyActorDefs.ProfileViewBasic(
          did: exact.did,
          handle: exact.handle,
          displayName: exact.displayName,
          avatar: exact.avatar,
          associated: exact.associated,
          viewer: exact.viewer,
          labels: exact.labels,
          createdAt: exact.createdAt
        )
        actors.insert(basic, at: 0)
      }

      if actors.isEmpty {
        if let typeaheadError {
          logger.error("Contact search failed: \(typeaheadError.localizedDescription)")
          searchError = typeaheadError
          return
        }
        if let typeaheadCode, !(200..<300).contains(typeaheadCode) {
          logger.error("Contact search failed: HTTP \(typeaheadCode)")
          searchError = Petrel.NetworkError.responseError(statusCode: typeaheadCode)
          return
        }
      }

      searchResults = actors

      if !showMLSStatus {
        let targetDids = actors.filter { $0.viewer == nil }.map(\.did)
        let relationships = (try? await fetchFollowedBy(client: client, targets: targetDids)) ?? [:]
        guard isCurrentSearch(query: query, generation: generation, accountDID: accountDID) else { return }

        for actor in actors {
          let didString = actor.did.description
          let followedBy: Bool
          if let viewer = actor.viewer {
            followedBy = viewer.followedBy != nil
          } else if let didObj = try? DID(didString: didString), let rel = relationships[didObj] {
            followedBy = rel
          } else {
            followedBy = false
          }
          blueskyChatAvailability[didString] = blueskyAddable(
            chatSetting: actor.associated?.chat?.allowIncoming,
            followedBy: followedBy
          )
        }
      }

      mlsSearchResults = actors.map { actor in
        MLSParticipantViewModel(
          id: actor.did.description,
          handle: actor.handle.description,
          displayName: actor.displayName,
          avatarURL: actor.avatar.flatMap { URL(string: $0.uriString()) }
        )
      }

      for participant in mlsSearchResults where selectedDIDs.contains(participant.id) {
        selectedProfiles[participant.id] = participant
      }

      // Progressive rendering: unblock UI immediately so results render instantly!
      if searchGeneration == generation && appState.userDID == accountDID {
        isSearching = false
      }

      if showMLSStatus {
        requestMLSAvailabilityCheck(
          for: actors.map { $0.did.description },
          prioritize: true
        )
      }
    } catch {
      guard isCurrentSearch(query: query, generation: generation, accountDID: accountDID) else { return }
      logger.error("Contact search failed: \(error.localizedDescription)")
      searchError = error
    }
  }

  @MainActor
  private func fetchFollowedBy(client: ATProtoClient, targets: [DID]) async throws -> [DID: Bool] {
    guard !targets.isEmpty else { return [:] }
    let actor = try DID(didString: await client.getDid())
    let parameters = AppBskyGraphGetRelationships.Parameters(
      actor: .did(actor),
      others: targets.map { .did($0) }
    )
    let (code, response) = try await client.app.bsky.graph.getRelationships(input: parameters)
    guard (200...299).contains(code), let response else { return [:] }

    var followedBy: [DID: Bool] = [:]
    for relationship in response.relationships {
      if case .appBskyGraphDefsRelationship(let info) = relationship {
        followedBy[info.did] = info.followedBy != nil
      }
    }
    return followedBy
  }

  @MainActor
  private func loadFollowing() async {
    let accountDID = appState.userDID
    isLoadingFollows = true
    followsError = nil

    do {
      guard let client = appState.atProtoClient else { throw Petrel.NetworkError.authenticationRequired }
      let currentUserDid = try await client.getDid()
      guard !Task.isCancelled, appState.userDID == accountDID else { return }
      let params = AppBskyGraphGetFollows.Parameters(
        actor: try ATIdentifier(string: currentUserDid),
        limit: 50
      )
      let (code, response) = try await client.app.bsky.graph.getFollows(input: params)
      guard !Task.isCancelled, appState.userDID == accountDID else { return }
      guard (200..<300).contains(code), let response else {
        throw Petrel.NetworkError.responseError(statusCode: code)
      }
      followingProfiles = response.follows
      isLoadingFollows = false

      if showMLSStatus {
        requestMLSAvailabilityCheck(
          for: followingProfiles.map { $0.did.didString() },
          prioritize: false
        )
      }
    } catch {
      guard !Task.isCancelled, appState.userDID == accountDID else { return }
      logger.error("Error loading following: \(error.localizedDescription)")
      followsError = error
      isLoadingFollows = false
    }
  }

  // MARK: - MLS Opt-In Check

  @MainActor
  private func requestMLSAvailabilityCheck(for dids: [String], prioritize: Bool) {
    guard showMLSStatus else { return }
    availabilityCoordinator.onStatusChange = onMLSCapabilityChange
    availabilityCoordinator.requestCheck(
      for: dids,
      accountDID: appState.userDID,
      prioritize: prioritize
    )
  }

  @MainActor
  private func retryMLSAvailabilityCheck(for did: String) {
    guard showMLSStatus else { return }
    availabilityCoordinator.onStatusChange = onMLSCapabilityChange
    availabilityCoordinator.retry(did: did, accountDID: appState.userDID)
  }
}
