#if os(macOS)
import CatbirdMLSCore
import OSLog
import Petrel
import PetrelCatbird
import SwiftUI

// MARK: - macOS Chat Content View

/// Full-featured macOS chat view that merges Bluesky DMs and MLS encrypted
/// conversations into a clean two-pane HSplitView inside the main detail area
/// (avoiding nested NavigationSplitView chrome conflicts).
@available(macOS 13.0, *)
struct MacOSChatContentView: View {
  @Environment(SceneNavigationContext.self) private var sceneContext
  @Environment(AppState.self) private var appState
  @Environment(\.catbirdTheme) private var theme
  #if DEBUG
  @Environment(\.isPreviewMode) private var isPreviewMode
  #endif

  var onExternalNewConversation: (() -> Void)?

  @State private var selectedConvoId: String?
  @State private var searchText = ""
  @State private var coordinator = UnifiedChatCoordinator()
  @State private var mlsSummaryCache = MLSConversationSummaryCache()
  @State private var inFlightMLSListTask: Task<Void, Never>?
  @State private var needsTrailingMLSListLoad = false
  @State private var mlsPollingTask: Task<Void, Never>?
  @State private var mlsPollCycleCount: Int = 0
  @State private var coordinatorAccountDID: String?
  @State private var showingNewMessageSheet = false
  @State private var isShowingErrorAlert = false
  @State private var lastErrorMessage: String?

  private let logger = Logger(subsystem: "blue.catbird", category: "MacOSChatTab")

  /// Per-account MLS chat enabled state
  private var mlsChatEnabledForCurrentAccount: Bool {
    appState.isMLSRuntimeAllowed
  }

  var body: some View {
    HSplitView {
      MacOSChatSidebar(
        coordinator: coordinator,
        selectedConvoId: $selectedConvoId,
        searchText: $searchText,
        onNewConversation: {
          if let onExternalNewConversation {
            onExternalNewConversation()
          } else {
            showingNewMessageSheet = true
          }
        },
        onRefresh: {
          Task { await refreshAllConversations() }
        }
      )
      .frame(minWidth: 260, idealWidth: 300, maxWidth: 380)

      MacOSChatDetailRouter(
        coordinator: coordinator,
        selectedConvoId: selectedConvoId,
        selectedTab: .constant(4)
      )
      .frame(minWidth: 360, maxWidth: .infinity, maxHeight: .infinity)
    }
    .background(theme.surface(.canvas))
    .navigationSubtitle(selectedConversationSubtitle)
    .background {
      #if DEBUG
      if !isPreviewMode {
        MLSIntroSheetHost()
      }
      #else
      MLSIntroSheetHost()
      #endif
    }
    .onAppear(perform: handleOnAppear)
    .onDisappear(perform: handleOnDisappear)
    .onReceive(NotificationCenter.default.publisher(for: .macOSRefreshActiveContent)) { notification in
      guard MacOSRefreshScope.matches(notification, sceneID: sceneContext.sceneID) else { return }
      Task { await refreshAllConversations() }
    }
    .onChange(of: appState.chatManager.acceptedConversations) { _, newValue in
      resetUnifiedListForCurrentAccountIfNeeded()
      guard coordinatorAccountDID == appState.userDID else { return }
      coordinator.blueskyConversations = newValue
    }
    .onChange(of: appState.userDID) { _, _ in
      handleAccountContextChanged()
    }
    .onChange(of: sceneContext.navigationManager.targetConversationId) { _, newValue in
      guard let convoId = newValue else { return }
      if convoId != selectedConvoId { selectedConvoId = convoId }
      sceneContext.navigationManager.targetConversationId = nil
    }
    .onChange(of: sceneContext.navigationManager.targetMLSConversationId) { _, newValue in
      guard let requestedID = newValue else { return }
      Task { @MainActor in
        guard let canonicalID = await canonicalMLSRoute(for: requestedID) else {
          logger.warning("Refusing unresolved macOS MLS route")
          sceneContext.navigationManager.targetMLSConversationId = nil
          return
        }
        if canonicalID != selectedConvoId {
          selectedConvoId = canonicalID
        }
        sceneContext.navigationManager.targetMLSConversationId = nil
      }
    }
    .onChange(of: appState.chatManager.errorState) { oldError, newError in
      handleErrorStateChange(oldError: oldError, newError: newError)
    }
    .onReceive(NotificationCenter.default.publisher(for: Notification.Name("MLSConversationLeft"))) { note in
      // See ChatTabView's identical handler: MLSConversationDetailView is hosted
      // inline here too, so its own dismiss() after a Chat-Info-sheet leave is a
      // no-op — this is what actually clears the detail pane back to empty.
      if let convoID = note.object as? String, convoID == selectedConvoId {
        selectedConvoId = nil
      }
    }
    .onReceive(NotificationCenter.default.publisher(for: Notification.Name("MLSConversationDeleted"))) { note in
      guard let convoID = note.object as? String else { return }
      if let noteDID = note.userInfo?["userDID"] as? String, noteDID != appState.userDID {
        return
      }
      mlsSummaryCache.invalidate(conversationID: convoID)
      var updatedState = coordinator.mlsState
      updatedState.conversations.removeAll { $0.conversationID == convoID }
      updatedState.participants.removeValue(forKey: convoID)
      updatedState.unreadCounts.removeValue(forKey: convoID)
      updatedState.lastMessages.removeValue(forKey: convoID)
      updatedState.memberChanges.removeValue(forKey: convoID)
      coordinator.mlsState = updatedState
      if convoID == selectedConvoId {
        selectedConvoId = nil
      }
    }
    .alert("Chat Error", isPresented: $isShowingErrorAlert) {
      Button("OK", role: .cancel) {
        appState.chatManager.errorState = nil
        lastErrorMessage = nil
      }
    } message: {
      Text(lastErrorMessage ?? String(localized: "An unknown error occurred", comment: "Fallback chat error alert message."))
    }
    .onKeyPress(.escape) {
      if selectedConvoId != nil {
        selectedConvoId = nil
        return .handled
      }
      return .ignored
    }
    .sheet(isPresented: $showingNewMessageSheet) {
      PlatformAgeProtectedContent(operation: .directMessaging) {
        NewConversationView()
      }
      .frame(minWidth: 460, minHeight: 500)
    }
  }

  // MARK: - Event Handlers

  @MainActor
  private func refreshAllConversations() async {
    await appState.chatManager.loadConversations(refresh: true)
    coordinator.blueskyConversations = appState.chatManager.acceptedConversations
    if mlsChatEnabledForCurrentAccount {
      await appState.reloadMLSConversations()
      await loadMLSConversations()
    }
  }

  private func handleOnAppear() {
    resetUnifiedListForCurrentAccountIfNeeded()

    // Bluesky DMs
    Task {
      if appState.chatManager.acceptedConversations.isEmpty && !appState.chatManager.loadingConversations {
        await appState.chatManager.loadConversations(refresh: true)
      }
    }
    appState.chatManager.startConversationsPolling()
    coordinator.blueskyConversations = appState.chatManager.acceptedConversations

    if let convoId = sceneContext.navigationManager.targetConversationId {
      selectedConvoId = convoId
      sceneContext.navigationManager.targetConversationId = nil
    }

    // MLS
    coordinator.mlsEnabled = mlsChatEnabledForCurrentAccount
    if mlsChatEnabledForCurrentAccount {
      Task { await loadMLSConversations() }
      startMLSPolling()
    }

    if let requestedID = sceneContext.navigationManager.targetMLSConversationId {
      Task { @MainActor in
        guard let canonicalID = await canonicalMLSRoute(for: requestedID) else {
          sceneContext.navigationManager.targetMLSConversationId = nil
          return
        }
        selectedConvoId = canonicalID
        sceneContext.navigationManager.targetMLSConversationId = nil
      }
    }
  }

  private func handleOnDisappear() {
    stopMLSPolling()
  }

  @MainActor
  private func resetUnifiedListForCurrentAccountIfNeeded() {
    let currentUserDID = appState.userDID
    guard coordinatorAccountDID != currentUserDID else { return }

    coordinatorAccountDID = currentUserDID
    selectedConvoId = nil
    searchText = ""
    coordinator.reset()
    coordinator.mlsEnabled = mlsChatEnabledForCurrentAccount
    coordinator.blueskyConversations = appState.chatManager.acceptedConversations
  }

  private func handleAccountContextChanged() {
    stopMLSPolling()
    Task { @MainActor in
      resetUnifiedListForCurrentAccountIfNeeded()
      await appState.chatManager.loadConversations(refresh: true)
      if mlsChatEnabledForCurrentAccount {
        await appState.reloadMLSConversations()
        await loadMLSConversations()
        startMLSPolling()
      }
    }
  }

  private func handleErrorStateChange(oldError: ChatManager.ChatError?, newError: ChatManager.ChatError?) {
    if let error = newError, !isShowingErrorAlert {
      let errorMessage = error.localizedDescription
      if lastErrorMessage != errorMessage {
        lastErrorMessage = errorMessage
        isShowingErrorAlert = true
      }
    } else if newError == nil {
      isShowingErrorAlert = false
      lastErrorMessage = nil
    }
  }

  // MARK: - MLS Data Loading

  @MainActor
  private func loadMLSConversations() async {
    if let existingTask = inFlightMLSListTask {
      needsTrailingMLSListLoad = true
      await existingTask.value
      return
    }
    let task = Task { @MainActor in
      repeat {
        needsTrailingMLSListLoad = false
        await performLoadMLSConversations()
      } while needsTrailingMLSListLoad && !Task.isCancelled
    }
    inFlightMLSListTask = task
    await task.value
    inFlightMLSListTask = nil
  }

  @MainActor
  private func performLoadMLSConversations() async {
    resetUnifiedListForCurrentAccountIfNeeded()

    guard mlsChatEnabledForCurrentAccount else {
      coordinator.mlsEnabled = false
      return
    }
    coordinator.mlsEnabled = true

    let userDID = appState.userDID
    guard let mlsCoordinator = await appState.getOrOpenMLSCoordinator() else {
      var idleState = coordinator.mlsState
      idleState.isLoading = false
      coordinator.mlsState = idleState
      return
    }

    do {
      let rows = try await mlsCoordinator.listConversations(limit: 100)
      let defaults = UserDefaults(suiteName: MLSAppGroupStorage.appGroupIdentifier) ?? .standard
      let deletedForMe = MLSDeletedForMe(accountDID: userDID, defaults: defaults)

      var rawUpdatedAtMsByConvoID: [String: Int64] = [:]
      rawUpdatedAtMsByConvoID.reserveCapacity(rows.count)
      var rawLastSeqByConvoID: [String: Int64] = [:]
      rawLastSeqByConvoID.reserveCapacity(rows.count)

      let loadedConversations: [MLSConversationModel] = rows.map { row in
        rawUpdatedAtMsByConvoID[row.conversationId] = row.updatedAtMs
        rawLastSeqByConvoID[row.conversationId] = row.lastSeq
        let muteKey = "mls.mutedUntil.\(userDID.lowercased()).\(row.conversationId)"
        let mutedSeconds = defaults.double(forKey: muteKey)
        let mutedUntil = mutedSeconds > 0 ? Date(timeIntervalSince1970: mutedSeconds) : nil
        let base = MLSConversationModel(row: row, currentUserDID: userDID)
        return MLSConversationModel(
          conversationID: base.conversationID,
          currentUserDID: base.currentUserDID,
          groupID: base.groupID,
          epoch: base.epoch,
          generation: base.generation,
          sequencerDID: base.sequencerDID,
          spaceURI: base.spaceURI,
          joinMethod: base.joinMethod,
          joinEpoch: base.joinEpoch,
          title: base.title,
          description: base.description,
          createdAt: base.createdAt,
          updatedAt: base.updatedAt,
          lastMessageAt: base.lastMessageAt,
          unreadCount: base.unreadCount,
          mutedUntil: mutedUntil
        )
      }

      let identityRecords = loadedConversations.map {
        MLSConversationIdentityBoundary.Record(
          conversationID: $0.conversationID,
          groupID: $0.groupID.hexEncodedString()
        )
      }
      let canonicalRecords = try MLSConversationIdentityBoundary.canonicalize(identityRecords)
      let canonicalIDs = Set(canonicalRecords.map(\.conversationID))
      let acceptedConversations = loadedConversations.filter {
        canonicalIDs.contains($0.conversationID) && $0.requestState != .pendingInbound
      }

      if let lastEvent = mlsCoordinator.lastChangeEvent {
        switch lastEvent {
        case .messagesUpdated(let changedID), .groupMetadataUpdated(let changedID):
          mlsSummaryCache.invalidate(conversationID: changedID)
        default:
          break
        }
      }

      let hydrated = await mlsSummaryCache.hydrate(
        acceptedConversations: acceptedConversations,
        rawUpdatedAtMsByConvoID: rawUpdatedAtMsByConvoID,
        rawLastSeqByConvoID: rawLastSeqByConvoID,
        userDID: userDID,
        deletedForMe: deletedForMe,
        listMessages: { convoID, beforeSeq, limit in
          try await mlsCoordinator.listMessages(conversationId: convoID, beforeSeq: beforeSeq, limit: limit)
        },
        listMembers: { convoID in
          try await mlsCoordinator.listMembers(conversationId: convoID)
        }
      )

      guard coordinatorAccountDID == userDID else {
        logger.debug("Discarding MLS list load for stale account \(userDID)")
        return
      }

      var allDIDs = Set<String>()
      for (_, members) in hydrated.membersByConvoID {
        for member in members { allDIDs.insert(member.did) }
      }
      let cachedProfiles = await appState.mlsProfileEnricher.getCachedProfiles(for: Array(allDIDs))
      // Cached names go stale when someone renames on Bluesky, so refetch old entries too.
      let staleDIDs = await appState.mlsProfileEnricher.didsNeedingRefresh(Array(allDIDs))

      var participants: [String: [MLSParticipantViewModel]] = [:]
      participants.reserveCapacity(hydrated.membersByConvoID.count)
      var needsNetworkEnrichment = !staleDIDs.isEmpty
      for (convoID, members) in hydrated.membersByConvoID {
        participants[convoID] = members.map { member in
          let canonicalDID = MLSProfileEnricher.canonicalDID(member.did)
          let cachedProfile = cachedProfiles[canonicalDID]
          if cachedProfile == nil {
            needsNetworkEnrichment = true
          }
          return MLSParticipantViewModel(
            id: member.did,
            handle: cachedProfile?.handle ?? member.handle ?? member.did.split(separator: ":").last.map(String.init) ?? member.did,
            displayName: cachedProfile?.displayName ?? member.displayName,
            avatarURL: cachedProfile?.avatarURL
          )
        }
      }

      // Single state assignment to avoid flicker
      var newState = MLSConversationListState()
      newState.conversations = hydrated.conversations
      newState.participants = participants
      newState.unreadCounts = hydrated.unreadCounts
      newState.lastMessages = hydrated.lastMessages
      newState.latestActivity = hydrated.latestActivity
      newState.isLoading = false
      coordinator.mlsState = newState

      // Only deselect if the active selection is an MLS conversation that no longer
      // exists; never clear an active Bluesky DM during an MLS refresh/poll.
      if let selectedConvoId,
         !coordinator.blueskyConversations.contains(where: { $0.id == selectedConvoId }),
         UnifiedConversation.idLooksLikeMLSConversation(selectedConvoId),
         !canonicalIDs.contains(selectedConvoId) {
        self.selectedConvoId = nil
      }

      // Background: enrich with network profiles
      if needsNetworkEnrichment {
        let membersSnapshot = hydrated.membersByConvoID
        Task {
          await enrichMLSParticipantsFromNetwork(
            membersByConvoID: membersSnapshot,
            userDID: userDID
          )
        }
      }
    } catch {
      logger.error("Failed to load MLS conversations: \(error)")
    }
  }

  private func enrichMLSParticipantsFromNetwork(membersByConvoID: [String: [MLSMemberModel]], userDID: String) async {
    guard coordinatorAccountDID == userDID else { return }

    var allDIDs = Set<String>()
    for (_, members) in membersByConvoID {
      for member in members { allDIDs.insert(member.did) }
    }

    guard let client = appState.atProtoClient else { return }
    let profilesByDID = await appState.mlsProfileEnricher.ensureProfiles(
      for: Array(allDIDs), using: client, currentUserDID: userDID
    )
    guard !profilesByDID.isEmpty else { return }
    guard coordinatorAccountDID == userDID else { return }

    var enrichedParticipants: [String: [MLSParticipantViewModel]] = [:]
    for (convoID, members) in membersByConvoID {
      enrichedParticipants[convoID] = members.map { member in
        let canonicalDID = MLSProfileEnricher.canonicalDID(member.did)
        let profile = profilesByDID[canonicalDID] ?? profilesByDID[member.did]
        return MLSParticipantViewModel(
          id: member.did,
          handle: profile?.handle ?? member.handle ?? member.did.split(separator: ":").last.map(String.init) ?? member.did,
          displayName: profile?.displayName ?? member.displayName,
          avatarURL: profile?.avatarURL
        )
      }
    }

    let existingParticipants = coordinator.mlsState.participants
    let changed = enrichedParticipants.contains { key, val in
      guard let existing = existingParticipants[key] else { return true }
      return existing != val
    }
    if changed {
      var updatedState = coordinator.mlsState
      updatedState.participants = enrichedParticipants
      coordinator.mlsState = updatedState
    }
  }

  @MainActor
  private func canonicalMLSRoute(for requestedID: String) async -> String? {
    if MLSConversationIdentityBoundary.isCanonicalStableID(requestedID) {
      return requestedID
    }
    guard let mlsCoordinator = await appState.getOrOpenMLSCoordinator(),
          let rows = try? await mlsCoordinator.listConversations(limit: 100) else {
      return nil
    }
    let records = rows.map {
      MLSConversationIdentityBoundary.Record(
        conversationID: $0.conversationId,
        groupID: $0.groupId.hexEncodedString()
      )
    }
    return try? MLSConversationIdentityBoundary.resolve(requestedID, in: records)
  }

  // MARK: - MLS Polling

  private func startMLSPolling() {
    mlsPollingTask?.cancel()
    mlsPollingTask = Task {
      await appState.stateInvalidationBus.withMLSConversationListChanges { changes in
        await withTaskGroup(of: Void.self) { group in
          group.addTask {
            for await _ in changes {
              guard !Task.isCancelled else { break }
              await self.loadMLSConversations()
            }
          }
          group.addTask {
            while !Task.isCancelled {
              try? await Task.sleep(for: .seconds(120))
              guard !Task.isCancelled else { break }
              await self.appState.reloadMLSConversations()
              await self.loadMLSConversations()
            }
          }
        }
      }
    }
  }

  private func stopMLSPolling() {
    mlsPollingTask?.cancel()
    mlsPollingTask = nil
  }

  // MARK: - Window Subtitle

  private var selectedConversationSubtitle: String {
    guard let convoId = selectedConvoId,
          let item = coordinator.conversations.first(where: { $0.id == convoId }) else {
      return ""
    }
    switch item {
    case .bluesky(let convo):
      let otherMembers = convo.members.filter { $0.did.description != appState.userDID }
      return otherMembers.first?.displayName.macOSNonEmpty ?? otherMembers.first?.handle.description ?? ""
    case .mls(let convo, let participants, _, _, _, _):
      if let title = convo.title.macOSNonEmpty { return title }
      let others = participants.filter { $0.id != appState.userDID }
      return Array(others.prefix(2).map { $0.displayName.macOSNonEmpty ?? $0.handle }).joined(separator: ", ")
    }
  }
}
#endif
