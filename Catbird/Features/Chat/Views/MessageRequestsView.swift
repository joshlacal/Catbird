import CatbirdMLSCore
import OSLog
import Petrel
import SwiftUI

// MARK: - Presentation

/// Presents the Message Requests sheet from the Inbox entry points.
struct MessageRequestSheet<SheetContent: View>: ViewModifier {
  @Binding var isPresented: Bool
  var onDismiss: () -> Void
  @ViewBuilder var sheetContent: () -> SheetContent

  func body(content: Content) -> some View {
    content.sheet(isPresented: $isPresented, onDismiss: onDismiss) {
      sheetContent()
        .presentationDetents([.large])
    }
  }
}

/// Live Message Requests sheet for the signed-in account: Bluesky and
/// encrypted requests in one list. Accepting routes to the new conversation
/// and closes the sheet; declining keeps the sheet open.
struct UnifiedMessageRequestsView: View {
  @Environment(SceneNavigationContext.self) private var sceneContext
  @Environment(AppState.self) private var appState
  @Environment(\.dismiss) private var dismiss
  @State private var store: LiveMessageRequestsStore?

  var body: some View {
    Group {
      if let store, store.accountDID == appState.userDID {
        MessageRequestsScreen(
          store: store,
          onAccepted: { acceptance in routeAccepted(acceptance, accountDID: store.accountDID) },
          onClose: { dismiss() }
        )
      } else {
        ProgressView()
          .frame(maxWidth: .infinity, maxHeight: .infinity)
      }
    }
    .task(id: appState.userDID) {
      store?.invalidate()
      let session = LiveMessageRequestsStore(appState: appState)
      store = session
      await session.refresh()
    }
    .task(id: store?.senderLabelLookup) { await store?.loadSenderLabels() }
    .onDisappear { store?.invalidate() }
  }

  /// F79: an accepted request opens its conversation in the Inbox and closes
  /// the sheet, but only while the accepting account is still active.
  /// F81: encrypted conversations route through the unified AppState helper,
  /// which selects the chat tab and resolves the route fail-closed.
  private func routeAccepted(_ acceptance: MessageRequestAcceptance, accountDID: String) {
    guard appState.userDID == accountDID else { return }
    switch acceptance {
    case .bluesky(let convoID):
      sceneContext.navigationManager.targetConversationId = convoID
      selectChatTabOnMac()
    case .encrypted(let conversationID):
      appState.navigateToMLSConversation(conversationID)
      appState.stateInvalidationBus.notify(.mlsConversationListChanged)
    }
    dismiss()
  }

  private func selectChatTabOnMac() {
    #if os(macOS)
    sceneContext.navigationManager.updateCurrentTab(AppNavigationManager.chatTabIndex)
    #endif
  }
}

// MARK: - Routes

/// In-sheet destinations besides `NavigationDestination` (profiles, posts).
enum MessageRequestRoute: Hashable {
  case detail(MessageRequestItem.ID)
}

/// What a request route shows.
enum MessageRequestDestination: Equatable {
  /// A verified encrypted request, shown through `MLSRequestConversationGate`.
  case verifiedEncrypted(conversationID: String)
  /// Any other request, shown by `MessageRequestDetailView`.
  case detail(MessageRequestItem)
  /// An accepted request whose initial reply failed to send, kept open for retry.
  case acceptedReplyRetry(MessageRequestPendingReplyRetry)
  /// The request is gone (accepted, declined, or closed elsewhere).
  case handled
}

extension MessageRequestRoute {
  @MainActor
  func destination(in store: any MessageRequestsStore) -> MessageRequestDestination {
    switch self {
    case .detail(let id):
      if let retry = store.pendingReplyRetry(for: id) {
        return .acceptedReplyRetry(retry)
      }
      guard let item = store.item(withID: id) else { return .handled }
      if case .encryptedDirect(let conversationID) = item.origin, store.usesVerifiedEncryptedDetail {
        return .verifiedEncrypted(conversationID: conversationID)
      }
      return .detail(item)
    }
  }
}

// MARK: - Screen

private enum MessageRequestFilter: String, Hashable, CaseIterable {
  case all
  case encrypted
  case bluesky
}

/// The Message Requests list. One inset-grouped list with a section per
/// provider; profiles and request details push inside the sheet's own stack
/// so nothing is pushed onto the tab underneath.
struct MessageRequestsScreen: View {
  @Environment(AppState.self) private var appState
  @Environment(\.catbirdTheme) private var theme
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  let store: any MessageRequestsStore
  let onAccepted: (MessageRequestAcceptance) -> Void
  let onClose: () -> Void

  @State private var path: NavigationPath
  /// `NavigationHandler` destinations take a tab binding for "search this
  /// user's posts"; profiles pushed in the sheet must not switch app tabs.
  @State private var sheetTab = 0
  @State private var blockCandidate: MessageRequestBlock?
  @State private var legacyBlockCandidate: MessageRequestItem?
  @State private var report: MessageRequestReport?
  @State private var noteDraft: MLSDirectComposeDraft?
  @State private var showingChatSettings = false
  @State private var showingDeclineAll = false
  @State private var showingBatchDecline = false
  @State private var withdrawalCandidate: ChatBskyGroupDefs.JoinRequestConvoView?
  @State private var isUpdatingBluesky = false
  @State private var filter: MessageRequestFilter = .all
  @State private var isSelecting = false
  @State private var selectedRequestIDs: Set<MessageRequestItem.ID> = []
  @State private var isBatchDeclining = false

  init(
    store: any MessageRequestsStore,
    initialRoutes: [MessageRequestRoute] = [],
    onAccepted: @escaping (MessageRequestAcceptance) -> Void,
    onClose: @escaping () -> Void
  ) {
    self.store = store
    self.onAccepted = onAccepted
    self.onClose = onClose
    _path = State(initialValue: NavigationPath(initialRoutes))
  }

  var body: some View {
    NavigationStack(path: $path) {
      content
        .navigationTitle("Message Requests")
        .toolbarTitleDisplayMode(.inline)
        .toolbar { toolbarContent }
        .refreshable { await store.refresh() }
        .navigationDestination(for: MessageRequestRoute.self) { route in
          destination(for: route)
        }
        .navigationDestination(for: NavigationDestination.self) { destination in
          NavigationHandler.viewForDestination(
            destination,
            path: CatbirdNavigationPath.bridging(to: $path),
            appState: appState,
            selectedTab: $sheetTab
          )
        }
    }
    .modifier(MessageRequestsSheetFrame())
    .alert("Message Requests", isPresented: errorBinding) {
      Button("OK", role: .cancel) {}
    } message: {
      if let errorMessage = store.errorMessage {
        Text(errorMessage)
      } else {
        Text("Something went wrong. Please try again.")
      }
    }
    .confirmationDialog(
      blockCandidate.map {
        String(
          localized: "Block \($0.item.title)?",
          comment: "Confirmation dialog title to block a request sender (%@ = sender name)"
        )
      } ?? String(
        localized: "Block",
        comment: "Fallback block confirmation dialog title"
      ),
      isPresented: blockDialogBinding,
      titleVisibility: .visible,
      presenting: blockCandidate
    ) { request in
      Button("Block and Remove Request", role: .destructive) {
        Task { await block(request) }
      }
      Button("Cancel", role: .cancel) {}
    } message: { request in
      if request.item.source == .encrypted {
        Text("Your Bluesky block is published first. The request closes only after the server confirms it.")
      } else {
        Text("They won’t be able to message you, and this request will be removed.")
      }
    }
    .confirmationDialog("Decline All Bluesky Requests?", isPresented: $showingDeclineAll, titleVisibility: .visible) {
      Button("Decline All", role: .destructive) {
        Task { await store.declineAllBluesky() }
      }
      Button("Cancel", role: .cancel) {}
    } message: {
      Text("This declines incoming Bluesky requests. Your outgoing join requests and encrypted chats stay unchanged.")
    }
    .confirmationDialog(
      String(
        localized: "Decline \(selectedPendingItems.count) Selected Requests?",
        comment: "Confirmation dialog title for batch-declining selected requests (%lld = count)"
      ),
      isPresented: $showingBatchDecline,
      titleVisibility: .visible
    ) {
      Button(
        String(
          localized: "Decline \(selectedPendingItems.count) Requests",
          comment: "Destructive confirm button for batch-declining selected message requests (%lld = count)"
        ),
        role: .destructive
      ) {
        Task { await batchDeclineSelected() }
      }
      Button("Cancel", role: .cancel) {}
    } message: {
      Text("Selected Bluesky and encrypted message requests will be declined and removed.")
    }
    .confirmationDialog(
      "Withdraw Join Request?",
      isPresented: Binding(get: { withdrawalCandidate != nil }, set: { if !$0 { withdrawalCandidate = nil } }),
      titleVisibility: .visible,
      presenting: withdrawalCandidate
    ) { request in
      Button("Withdraw Request", role: .destructive) {
        Task {
          isUpdatingBluesky = true
          defer { isUpdatingBluesky = false }
          await store.withdrawJoinRequest(convoID: request.convoId)
        }
      }
      Button("Cancel", role: .cancel) {}
    } message: { request in
      Text("You’ll need to request to join “\(request.name)” again if you change your mind.")
    }
    .sheet(item: $legacyBlockCandidate) { item in
      if let sender = item.sender {
        BlockChatSenderSheet(
          senderDid: sender.did,
          senderHandle: sender.handle,
          senderDisplayName: sender.displayName,
          requestId: item.conversationID,
          onBlocked: { Task { await store.refresh() } }
        )
      }
    }
    .sheet(item: $report) { report in
      reportSheet(report)
    }
    .sheet(item: $noteDraft, onDismiss: { Task { await store.refresh() } }) { draft in
      MLSDirectComposeView(draft: draft) { conversationID in
        onAccepted(.encrypted(conversationID: conversationID))
      }
    }
    .sheet(isPresented: $showingChatSettings) {
      ChatSettingsView()
    }
  }

  // MARK: Content

  @ViewBuilder
  private var content: some View {
    if !store.hasLoaded && store.isEmpty {
      ProgressView("Loading requests…")
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    } else if store.isEmpty {
      VStack(spacing: 0) {
        if !activePendingReplyRetries.isEmpty {
          pendingReplyRetryBanners
        }
        MessageRequestsEmptyState(onOpenSettings: { showingChatSettings = true })
      }
    } else {
      requestList
    }
  }

  private var activePendingReplyRetries: [MessageRequestPendingReplyRetry] {
    guard store.accountDID == appState.userDID else { return [] }
    return store.pendingReplyRetries.filter { $0.accountDID == appState.userDID }
  }

  private var allPendingRequests: [MessageRequestItem] {
    store.blueskyRequests + store.encryptedRequests
  }

  private var filteredBlueskyRequests: [MessageRequestItem] {
    filter == .encrypted ? [] : store.blueskyRequests
  }

  private var filteredEncryptedRequests: [MessageRequestItem] {
    filter == .bluesky ? [] : store.encryptedRequests
  }

  private var visiblePendingRequests: [MessageRequestItem] {
    filteredBlueskyRequests + filteredEncryptedRequests
  }

  private var selectedPendingItems: [MessageRequestItem] {
    allPendingRequests.filter { selectedRequestIDs.contains($0.id) }
  }

  private var allVisibleSelected: Bool {
    !visiblePendingRequests.isEmpty && visiblePendingRequests.allSatisfy { selectedRequestIDs.contains($0.id) }
  }

  private var requestList: some View {
    VStack(spacing: 0) {
      if !activePendingReplyRetries.isEmpty {
        pendingReplyRetryBanners
      }
      if !allPendingRequests.isEmpty {
        filterStrip
        CatbirdHairline()
      }

      List {
        ForEach(
          MessageRequestPresentation.sections(
            bluesky: filteredBlueskyRequests,
            encrypted: filteredEncryptedRequests
          )
        ) { section in
          Section {
            ForEach(section.items) { item in
              row(for: item)
            }
          } header: {
            MessageRequestsSectionHeader(source: section.source, count: section.items.count)
          } footer: {
            if section.source == .encrypted {
              Text("Encrypted requests are end-to-end encrypted. Only the people in the chat can read them.")
            }
          }
        }
        if filter != .encrypted && !store.outgoingJoinRequests.isEmpty {
          Section("Sent Group Requests") {
            ForEach(store.outgoingJoinRequests, id: \.convoId) { request in
              VStack(alignment: .leading, spacing: Space.xs) {
                Text(verbatim: request.name)
                  .appFont(AppTextRole.body.weight(.semibold))
                Text("Waiting for approval from @\(request.owner.handle.description)")
                  .appFont(AppTextRole.subheadline)
                  .foregroundStyle(.secondary)
                Button("Withdraw Request", role: .destructive) { withdrawalCandidate = request }
                  .buttonStyle(.borderless)
                  .frame(minHeight: ControlHeight.minHitTarget)
                  .disabled(isUpdatingBluesky || store.isLoading)
                  .accessibilityIdentifier("messageRequests.withdraw.\(request.convoId)")
              }
            }
          }
        }
        if filter != .bluesky {
          invitationNoteSections
        }
      }
      .modifier(MessageRequestsListStyle())
      .catbirdAnimation(Motion.enter, value: store.blueskyRequests.map(\.id))
      .catbirdAnimation(Motion.enter, value: store.encryptedRequests.map(\.id))
      .accessibilityIdentifier("messageRequests.list")
    }
    .safeAreaInset(edge: .bottom) {
      if isSelecting {
        batchTriageBar
      }
    }
    .onChange(of: allPendingRequests.map(\.id)) { _, validIDs in
      let validSet = Set(validIDs)
      selectedRequestIDs = selectedRequestIDs.intersection(validSet)
      if validSet.isEmpty && isSelecting {
        isSelecting = false
      }
    }
  }

  private var filterStrip: some View {
    let totalCount = allPendingRequests.count
    let encryptedCount = store.encryptedRequests.count
    let blueskyCount = store.blueskyRequests.count

    return ScrollView(.horizontal, showsIndicators: false) {
      HStack(spacing: Space.sm) {
        CatbirdChip(
          title: Text(
            "All \(totalCount)",
            comment: "Filter chip showing all message requests (%lld = count)"
          ).monospacedDigit(),
          isSelected: filter == .all
        ) {
          filter = .all
        }
        .accessibilityIdentifier("messageRequests.filter.all")

        CatbirdChip(
          title: Text(
            "Encrypted \(encryptedCount)",
            comment: "Filter chip showing encrypted message requests (%lld = count)"
          ).monospacedDigit(),
          systemImage: "lock.fill",
          isSelected: filter == .encrypted
        ) {
          filter = .encrypted
        }
        .accessibilityIdentifier("messageRequests.filter.encrypted")

        CatbirdChip(
          title: Text(
            "Bluesky \(blueskyCount)",
            comment: "Filter chip showing Bluesky message requests (%lld = count)"
          ).monospacedDigit(),
          isSelected: filter == .bluesky
        ) {
          filter = .bluesky
        }
        .accessibilityIdentifier("messageRequests.filter.bluesky")
      }
      .padding(.horizontal, Space.lg)
      .padding(.vertical, Space.sm)
    }
    .background(theme.surface(.canvas))
  }

  private var batchTriageBar: some View {
    VStack(spacing: Space.sm) {
      HStack(spacing: Space.md) {
        Button(allVisibleSelected ? "Deselect All" : "Select All") {
          toggleSelectAllVisible()
        }
        .appFont(AppTextRole.subheadline.weight(.semibold))
        .buttonStyle(.borderless)
        .catbirdMinHitTarget()
        .disabled(isBatchDeclining || visiblePendingRequests.isEmpty)
        .accessibilityIdentifier("messageRequests.selectAll")

        Spacer(minLength: Space.xs)

        Text(
          "\(selectedPendingItems.count) selected",
          comment: "Count of selected message requests in batch triage mode (%lld = count)"
        )
        .appFont(AppTextRole.footnote)
        .monospacedDigit()
        .foregroundStyle(theme.text(.secondary))
      }

      Button(role: .destructive) {
        showingBatchDecline = true
      } label: {
        Text(
          "Decline Selected (\(selectedPendingItems.count))",
          comment: "Batch decline button label with selected count (%lld = count)"
        )
        .monospacedDigit()
      }
      .buttonStyle(.catbird(.destructive, size: .md, fullWidth: true, isLoading: isBatchDeclining))
      .disabled(selectedPendingItems.isEmpty || isBatchDeclining)
      .accessibilityIdentifier("messageRequests.batchDecline")
    }
    .padding(.horizontal, Space.lg)
    .padding(.vertical, Space.md)
    .background(theme.surface(.elevated))
    .overlay(alignment: .top) {
      CatbirdHairline()
    }
  }

  private func row(for item: MessageRequestItem) -> some View {
    RequestRow(
      item: item,
      inFlight: store.inFlight[item.id],
      isSelecting: isSelecting,
      isSelected: selectedRequestIDs.contains(item.id),
      onToggleSelect: { toggleSelection(for: item.id) },
      onOpenProfile: { did in path.append(NavigationDestination.profile(did)) },
      onOpenDetail: { path.append(MessageRequestRoute.detail(item.id)) },
      onAccept: { Task { await accept(item) } },
      onDecline: { Task { _ = await store.decline(item) } },
      onBlock: { requestBlock(item, fromDetail: false) },
      onReport: { Task { await requestReport(item) } }
    )
  }

  @ViewBuilder
  private var invitationNoteSections: some View {
    if !store.groupInvitationNotes.isEmpty {
      Section("Group invitation notes") {
        ForEach(store.groupInvitationNotes) { batch in
          NavigationLink {
            MLSGroupInvitationNotesView(batch: batch) { onClose() }
          } label: {
            VStack(alignment: .leading, spacing: Space.xs) {
              Text(
                "Review notes for \(batch.recipients.count) invitees",
                comment: "Row title for pending group invitation notes (%lld = invitee count)"
              )
              .appFont(AppTextRole.callout)
              Text(verbatim: batch.text)
                .appFont(AppTextRole.footnote)
                .foregroundStyle(.secondary)
                .lineLimit(2)
            }
          }
        }
      }
    }
    if !store.savedInvitationNotes.isEmpty {
      Section("Saved invitation notes") {
        ForEach(store.savedInvitationNotes) { draft in
          Button { noteDraft = draft } label: {
            VStack(alignment: .leading, spacing: Space.xs) {
              Group {
                if draft.noteAttempted == true {
                  Label("Check note delivery", systemImage: "square.and.pencil")
                } else {
                  Label("Unsent invitation note", systemImage: "square.and.pencil")
                }
              }
              .appFont(AppTextRole.callout)
              Group {
                if draft.text.isEmpty {
                  Text("Write a separate encrypted note")
                } else {
                  Text(verbatim: draft.text)
                }
              }
              .appFont(AppTextRole.footnote)
              .foregroundStyle(.secondary)
              .lineLimit(2)
            }
          }
        }
      }
    }
  }

  // MARK: Destinations

  @ViewBuilder
  private func destination(for route: MessageRequestRoute) -> some View {
    switch route.destination(in: store) {
    case .verifiedEncrypted(let conversationID):
      MLSRequestConversationGate(conversationID: conversationID, onAccepted: { convoID in
        onAccepted(.encrypted(conversationID: convoID))
      }) {
        MLSRequestOrdinaryConversation(conversationID: conversationID)
      }
    case .detail(let item):
      MessageRequestDetailView(
        item: item,
        inFlight: store.inFlight[item.id],
        onOpenProfile: { did in path.append(NavigationDestination.profile(did)) },
        onAccept: { Task { await accept(item) } },
        onDecline: {
          Task {
            if await store.decline(item), !path.isEmpty { path.removeLast() }
          }
        },
        onBlock: { requestBlock(item, fromDetail: true) },
        onReport: { Task { await requestReport(item) } },
        onAcceptAndReply: { replyText in
          Task { await acceptAndReply(item, text: replyText) }
        }
      )
    case .acceptedReplyRetry(let retry):
      MessageRequestDetailView(
        item: retry.item,
        inFlight: store.inFlight[retry.item.id],
        onOpenProfile: { did in path.append(NavigationDestination.profile(did)) },
        onAccept: {},
        onDecline: {},
        onBlock: {},
        onReport: {},
        pendingReplyRetry: retry,
        onRetryReply: { replyText in
          Task { await retryAcceptedReply(for: retry.acceptance, text: replyText) }
        },
        onOpenAcceptedChat: {
          openAcceptedChatAfterReplyFailure(retry)
        }
      )
    case .handled:
      ContentUnavailableView(
        "Request Handled",
        systemImage: "tray",
        description: Text("This request was accepted, declined, or closed.")
      )
    }
  }

  // MARK: Toolbar

  @ToolbarContentBuilder
  private var toolbarContent: some ToolbarContent {
    ToolbarItem(placement: .cancellationAction) {
      Button("Close") { onClose() }
        .keyboardShortcut(.cancelAction)
    }
    ToolbarItemGroup(placement: .primaryAction) {
      if !allPendingRequests.isEmpty {
        Button(isSelecting ? "Done" : "Select") {
          Motion.withAnimation(.instant, reduceMotion: reduceMotion) {
            isSelecting.toggle()
            if !isSelecting {
              selectedRequestIDs.removeAll()
            }
          }
        }
        .appFont(AppTextRole.subheadline.weight(.semibold))
        .disabled(isBatchDeclining)
        .accessibilityIdentifier("messageRequests.selectToggle")
      }

      Menu {
        Button {
          Task { await store.refresh() }
        } label: {
          Label("Refresh", systemImage: "arrow.clockwise")
        }
        .disabled(store.isLoading)
        .keyboardShortcut("r", modifiers: .command)
        if store.hasUnreadBlueskyRequests {
          Button {
            Task {
              isUpdatingBluesky = true
              defer { isUpdatingBluesky = false }
              await store.markBlueskyRequestsRead()
            }
          } label: {
            Label("Mark Bluesky Requests as Read", systemImage: "envelope.open")
          }
          .disabled(isUpdatingBluesky || store.isLoading)
        }
        if !store.blueskyRequests.isEmpty {
          Button(role: .destructive) {
            showingDeclineAll = true
          } label: {
            Label("Decline All Bluesky Requests…", systemImage: "xmark.circle")
          }
        }
        Button {
          showingChatSettings = true
        } label: {
          Label("Chat Privacy Settings", systemImage: "gearshape")
        }
      } label: {
        Label("More", systemImage: "ellipsis")
      }
      .accessibilityIdentifier("messageRequests.toolbarMenu")
    }
  }

  // MARK: Actions

  private func accept(_ item: MessageRequestItem) async {
    guard let acceptance = await store.accept(item) else { return }
    onAccepted(acceptance)
  }

  private func acceptAndReply(_ item: MessageRequestItem, text: String) async {
    let result = await store.acceptAndReply(item, text: text)
    handleAcceptAndReplyResult(result)
  }

  private func retryAcceptedReply(for acceptance: MessageRequestAcceptance, text: String) async {
    let result = await store.retryAcceptedReply(for: acceptance, text: text)
    handleAcceptAndReplyResult(result)
  }

  private func handleAcceptAndReplyResult(_ result: MessageRequestAcceptAndReplyResult) {
    switch result {
    case .accepted(let acceptance):
      guard store.accountDID == appState.userDID else { return }
      onAccepted(acceptance)
    case .acceptedReplyFailed, .acceptFailed, .cancelled:
      break
    }
  }

  private func openAcceptedChatAfterReplyFailure(_ retry: MessageRequestPendingReplyRetry) {
    guard retry.accountDID == appState.userDID, store.accountDID == appState.userDID else { return }
    store.clearPendingReplyRetry(for: retry.acceptance)
    onAccepted(retry.acceptance)
  }

  private var pendingReplyRetryBanners: some View {
    VStack(spacing: Space.sm) {
      ForEach(activePendingReplyRetries) { retry in
        pendingReplyRetryBanner(retry)
      }
    }
    .padding(.horizontal, Space.lg)
    .padding(.top, Space.md)
    .padding(.bottom, Space.sm)
  }

  private func pendingReplyRetryBanner(_ retry: MessageRequestPendingReplyRetry) -> some View {
    CatbirdNotice(
      tone: .warning,
      title: Text(
        "Reply to \(retry.item.title) not sent",
        comment: "Banner title when an accepted message request has an unsent initial reply (%@ = sender or chat name)"
      ),
      message: Text(retry.failureMessage),
      actionTitle: Text(
        "Retry Reply",
        comment: "Action button to return to the accepted request and retry sending the reply"
      ),
      action: {
        path.append(MessageRequestRoute.detail(retry.item.id))
      }
    )
    .accessibilityIdentifier("messageRequests.pendingReplyRetryBanner.\(retry.item.id)")
  }

  private func toggleSelection(for id: MessageRequestItem.ID) {
    if selectedRequestIDs.contains(id) {
      selectedRequestIDs.remove(id)
    } else {
      selectedRequestIDs.insert(id)
    }
  }

  private func toggleSelectAllVisible() {
    if allVisibleSelected {
      for item in visiblePendingRequests {
        selectedRequestIDs.remove(item.id)
      }
    } else {
      for item in visiblePendingRequests {
        selectedRequestIDs.insert(item.id)
      }
    }
  }

  private func batchDeclineSelected() async {
    let items = selectedPendingItems
    guard !items.isEmpty, !isBatchDeclining else { return }
    isBatchDeclining = true
    defer { isBatchDeclining = false }
    await store.decline(items)
    selectedRequestIDs.removeAll()
    if allPendingRequests.isEmpty {
      isSelecting = false
    }
  }

  private func requestBlock(_ item: MessageRequestItem, fromDetail: Bool) {
    guard item.canModerateSender else { return }
    if case .encryptedLegacy = item.origin {
      legacyBlockCandidate = item
    } else {
      blockCandidate = MessageRequestBlock(item: item, fromDetail: fromDetail)
    }
  }

  private func block(_ request: MessageRequestBlock) async {
    guard await store.blockAndClose(request.item) else { return }
    if request.fromDetail, !path.isEmpty { path.removeLast() }
  }

  private func requestReport(_ item: MessageRequestItem) async {
    guard let sender = item.sender, item.canModerateSender else { return }
    switch item.origin {
    case .bluesky:
      if let conversation = store.blueskyConversation(for: item) {
        report = .bluesky(conversation)
      }
    case .encryptedDirect(let conversationID), .encryptedLegacy(let conversationID):
      if let client = await store.mlsReportClient() {
        report = .encrypted(
          conversationID: conversationID,
          reportedDID: sender.did,
          reportedName: sender.name ?? item.title,
          client: client)
      } else {
        store.errorMessage = String(
          localized: "Reporting is unavailable right now. Please try again.",
          comment: "Error message when the encrypted chat report service is unavailable"
        )
      }
    }
  }

  @ViewBuilder
  private func reportSheet(_ report: MessageRequestReport) -> some View {
    switch report {
    case .bluesky(let conversation):
      ReportConversationView(conversation: conversation, onConversationLeft: {
        Task { await store.refresh() }
      })
    case .encrypted(let conversationID, let reportedDID, let reportedName, let client):
      MLSReportSpamSheet(
        conversationId: conversationID,
        reportedDid: reportedDID,
        reportedDisplayName: reportedName,
        apiClient: client, onConversationLeft: { Task { await store.refresh() } }
      )
    }
  }

  // MARK: Bindings

  private var errorBinding: Binding<Bool> {
    Binding(
      get: { store.errorMessage != nil },
      set: { if !$0 { store.errorMessage = nil } }
    )
  }

  private var blockDialogBinding: Binding<Bool> {
    Binding(
      get: { blockCandidate != nil },
      set: { if !$0 { blockCandidate = nil } }
    )
  }
}

/// A pending block confirmation. A block confirmed from the detail screen
/// pops back to the list once the request is gone.
struct MessageRequestBlock {
  let item: MessageRequestItem
  let fromDetail: Bool
}

/// Which report flow a row's "Report…" opens.
enum MessageRequestReport: Identifiable {
  case bluesky(ChatBskyConvoDefs.ConvoView)
  case encrypted(conversationID: String, reportedDID: String, reportedName: String, client: MLSAPIClient)

  var id: String {
    switch self {
    case .bluesky(let conversation): "bsky:\(conversation.id)"
    case .encrypted(let conversationID, _, _, _): "mls:\(conversationID)"
    }
  }
}

extension MessageRequestItem {
  /// The conversation identifier the request's provider uses.
  var conversationID: String {
    switch origin {
    case .bluesky(let id), .encryptedDirect(let id), .encryptedLegacy(let id): id
    }
  }
}

/// The platform's ordinary encrypted conversation, shown by
/// `MLSRequestConversationGate` once a request is accepted.
struct MLSRequestOrdinaryConversation: View {
  let conversationID: String

  var body: some View {
    #if os(iOS)
      MLSConversationRepresentable(conversationId: conversationID)
        .ignoresSafeArea(.keyboard)
    #elseif os(macOS)
    MacOSMLSOrdinaryConversationView(conversationId: conversationID)
    #endif
  }
}

// MARK: - Section Header

struct MessageRequestsSectionHeader: View {
  let source: MessageRequestSource
  let count: Int

  var body: some View {
    HStack(spacing: Space.xs) {
      if source == .encrypted {
        Image(systemName: "lock.fill")
          .imageScale(.small)
          .accessibilityHidden(true)
      }
      Text(source.title)
      Text(count, format: .number)
        .foregroundStyle(.secondary)
        .accessibilityLabel(
          Text(
            "\(count) requests",
            comment: "Accessibility label for request count in section header (%lld = request count)"
          )
        )
    }
    .accessibilityElement(children: .combine)
    .accessibilityAddTraits(.isHeader)
  }
}

// MARK: - Empty State

struct MessageRequestsEmptyState: View {
  let onOpenSettings: () -> Void

  var body: some View {
    CatbirdEmptyState(
      "Nothing Waiting Here",
      message: "When someone you don’t follow messages you, their request will wait here for you to accept or decline.",
      mood: .neutral
    ) {
      Button("Who Can Message You", action: onOpenSettings)
        .buttonStyle(.catbird(.tonal, size: .md))
    }
    .accessibilityIdentifier("messageRequests.empty")
  }
}

// MARK: - Sheet Frame

/// macOS sheets size to their content and a `List` has no intrinsic height,
/// so the sheet needs an explicit size there. iOS uses the large detent.
private struct MessageRequestsSheetFrame: ViewModifier {
  func body(content: Content) -> some View {
    #if os(macOS)
    content.frame(minWidth: 520, idealWidth: 620, minHeight: 560, idealHeight: 720)
    #else
    content
    #endif
  }
}

// MARK: - List Style

private struct MessageRequestsListStyle: ViewModifier {
  func body(content: Content) -> some View {
    #if os(iOS)
    content.listStyle(.insetGrouped)
    #else
    content.listStyle(.inset)
    #endif
  }
}

// MARK: - Request Detail

/// Detail view of one request: the full message, who is in the chat (each
/// opens their profile), and a floating Decline/Accept bar with inline accept-and-reply.
struct MessageRequestDetailView: View {
  let item: MessageRequestItem
  let inFlight: MessageRequestDecision?
  let onOpenProfile: (String) -> Void
  let onAccept: () -> Void
  let onDecline: () -> Void
  let onBlock: () -> Void
  let onReport: () -> Void
  var onAcceptAndReply: ((String) -> Void)?
  var pendingReplyRetry: MessageRequestPendingReplyRetry?
  var onRetryReply: ((String) -> Void)?
  var onOpenAcceptedChat: (() -> Void)?

  @Environment(\.catbirdTheme) private var theme
  @State private var replyText = ""

  private var trimmedReplyText: String {
    replyText.trimmingCharacters(in: .whitespacesAndNewlines)
  }

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: Space.xxl) {
        header
        if let retry = pendingReplyRetry {
          acceptedReplyFailedNotice(retry)
        }
        if let warning = item.moderationWarning {
          MessageRequestModerationNotice(warning: warning)
            .accessibilityIdentifier("messageRequests.detail.moderationNotice")
        }
        messageCard
        if item.participants.count > 1 || item.isGroup {
          participantsSection
        }
        if item.canModerateSender && pendingReplyRetry == nil {
          safetySection
        }
      }
      .padding(.horizontal, Space.xl)
      .padding(.vertical, Space.xl)
      .frame(maxWidth: .infinity, alignment: .leading)
      .catbirdMeasure(.wide)
    }
    .background(theme.surface(.canvas))
    .safeAreaInset(edge: .bottom) {
      if pendingReplyRetry != nil {
        acceptedReplyRetryBar
      } else {
        RequestDecisionBar(inFlight: inFlight, onAccept: onAccept, onDecline: onDecline) {
          if onAcceptAndReply != nil {
            inlineAcceptAndReplyBar
          } else {
            Text("Accepting moves this chat to your inbox so you can reply.")
              .appFont(AppTextRole.caption)
              .foregroundStyle(.secondary)
              .multilineTextAlignment(.center)
          }
        }
      }
    }
    .onAppear {
      restoreUnsentReplyIfNeeded()
    }
    .onChange(of: pendingReplyRetry?.unsentText) { _, _ in
      restoreUnsentReplyIfNeeded()
    }
    .navigationTitle(
      item.isGroup
        ? String(localized: "Group Invitation", comment: "Navigation title for a group chat invitation detail screen")
        : String(localized: "Message Request", comment: "Navigation title for a direct message request detail screen")
    )
    .toolbarTitleDisplayMode(.inline)
    .accessibilityIdentifier("messageRequests.detailView")
  }

  private var header: some View {
    VStack(spacing: Space.md) {
      RequestAvatar(item: item, size: AvatarSize.xl)
      VStack(spacing: Space.xs) {
        HStack(spacing: Space.xs) {
          Text(item.title)
            .appFont(AppTextRole.headline)
            .multilineTextAlignment(.center)
          if let badge = item.sender?.badge {
            VerificationBadgeView(kind: badge)
              .appFont(AppTextRole.caption)
          }
        }
        HStack(spacing: Space.sm) {
          if let handle = item.sender?.secondaryHandle {
            Text(verbatim: handle)
              .appFont(AppTextRole.footnote)
              .foregroundStyle(.secondary)
          }
          if item.source == .encrypted {
            Label("Encrypted", systemImage: "lock.fill")
              .appFont(AppTextRole.caption.weight(.semibold))
              .foregroundStyle(theme.semantic(.encryptionShield))
          }
        }
        if let context = item.context {
          Text(context)
            .appFont(AppTextRole.caption)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
        }
      }
      if let sender = item.sender, sender.canOpenProfile {
        Button("View Profile") { onOpenProfile(sender.did) }
          .buttonStyle(.catbird(.tonal, size: .sm))
          .accessibilityIdentifier("messageRequests.detail.viewProfile")
      }
    }
    .frame(maxWidth: .infinity)
  }

  private var messageCard: some View {
    VStack(alignment: .leading, spacing: Space.sm) {
      if case .message = item.preview, let groupTitle = item.groupTitle {
        Label(groupTitle, systemImage: "person.3")
          .appFont(AppTextRole.callout)
          .fontWeight(.semibold)
      }
      switch item.preview {
      case .message(let text):
        Text(verbatim: text)
          .appFont(AppTextRole.body)
          .textSelection(.enabled)
          .catbirdMeasure(.prose, alignment: .leading)
          .accessibilityIdentifier("messageRequests.detail.message")
      case .description(let text):
        Text(text)
          .appFont(AppTextRole.body)
          .foregroundStyle(.secondary)
          .catbirdMeasure(.prose, alignment: .leading)
      }
      if let date = item.date {
        Text(date.formatted(date: .abbreviated, time: .shortened))
          .appFont(AppTextRole.caption)
          .monospacedDigit()
          .foregroundStyle(.secondary)
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(Space.lg)
    .background(theme.surface(.card), in: Radius.lg.shape)
  }

  private var participantsSection: some View {
    VStack(alignment: .leading, spacing: Space.sm) {
      Group {
        if let memberCount = item.memberCount {
          Text(
            "In this chat · \(memberCount)",
            comment: "Section header showing participant count in a message request (%lld = member count)"
          )
        } else {
          Text("In this chat", comment: "Section header for participants in a message request")
        }
      }
      .appFont(AppTextRole.footnote)
      .fontWeight(.semibold)
      .foregroundStyle(.secondary)
      VStack(spacing: 0) {
        ForEach(item.participants) { participant in
          participantRow(participant)
          if participant.id != item.participants.last?.id {
            Divider()
              .padding(.leading, AvatarSize.md + Space.md)
          }
        }
      }
    }
  }

  @ViewBuilder
  private func participantRow(_ participant: RequestParticipant) -> some View {
    let label = HStack(spacing: Space.md) {
      AsyncProfileImage(
        url: participant.avatarURL,
        displayName: participant.name,
        size: AvatarSize.md,
        did: participant.did
      )
      VStack(alignment: .leading, spacing: Space.hairline) {
        Group {
          if let name = participant.name {
            Text(name)
          } else {
            Text(
              "Encrypted chat member",
              comment: "Fallback display name when an encrypted chat member's profile is unknown"
            )
          }
        }
        .appFont(AppTextRole.callout)
        .foregroundStyle(.primary)
        .lineLimit(1)
        if let handle = participant.secondaryHandle {
          Text(verbatim: handle)
            .appFont(AppTextRole.footnote)
            .foregroundStyle(.secondary)
            .lineLimit(1)
        }
      }
      Spacer(minLength: 0)
      if participant.canOpenProfile {
        Image(systemName: "chevron.forward")
          .appFont(AppTextRole.footnote).fontWeight(.semibold)
          .foregroundStyle(.tertiary)
      }
    }
    .padding(.vertical, Space.sm)
    .contentShape(Rectangle())

    if participant.canOpenProfile {
      Button { onOpenProfile(participant.did) } label: { label }
        .buttonStyle(.plain)
        .accessibilityHint("Opens profile")
    } else {
      label
    }
  }

  private var safetySection: some View {
    HStack(spacing: Space.md) {
      Button(action: onReport) {
        Label("Report", systemImage: "exclamationmark.bubble")
          .catbirdMinHitTarget()
      }
      Button(role: .destructive, action: onBlock) {
        Label("Block", systemImage: "hand.raised")
          .catbirdMinHitTarget()
      }
    }
    .buttonStyle(.borderless)
    .appFont(AppTextRole.footnote)
    .disabled(inFlight != nil)
    .frame(maxWidth: .infinity)
  }
}

extension MessageRequestDetailView {
  fileprivate var inlineAcceptAndReplyBar: some View {
    HStack(spacing: Space.sm) {
      TextField(
        String(
          localized: "Accept and reply…",
          comment: "Placeholder for inline accept-and-reply input on a message request"
        ),
        text: $replyText,
        axis: .vertical
      )
      .appFont(AppTextRole.body)
      .lineLimit(1...3)
      .disabled(inFlight != nil)
      .submitLabel(.send)
      .onSubmit {
        submitAcceptAndReply()
      }
      .accessibilityIdentifier("messageRequests.detail.replyField")

      Button {
        submitAcceptAndReply()
      } label: {
        Image(systemName: "arrow.up")
          .accessibilityHidden(true)
      }
      .buttonStyle(.catbird(.primary, size: .sm))
      .disabled(trimmedReplyText.isEmpty || inFlight != nil)
      .accessibilityLabel(
        Text("Accept and send reply", comment: "VoiceOver label for inline accept-and-reply send button")
      )
      .accessibilityIdentifier("messageRequests.detail.sendReply")
    }
    .padding(.leading, Space.md)
    .padding(.trailing, Space.xs)
    .padding(.vertical, Space.xs)
    .background(theme.surface(.elevated), in: Radius.md.shape)
    .overlay {
      Radius.md.shape.strokeBorder(theme.border(.subtle), lineWidth: 1)
    }
  }

  fileprivate func submitAcceptAndReply() {
    let text = trimmedReplyText
    guard !text.isEmpty, inFlight == nil, let onAcceptAndReply else { return }
    onAcceptAndReply(text)
  }

  fileprivate func acceptedReplyFailedNotice(_ retry: MessageRequestPendingReplyRetry) -> some View {
    CatbirdNotice(
      tone: .warning,
      title: Text(
        "Request accepted, reply not sent",
        comment: "Banner title on request detail when acceptance succeeded but the initial reply failed"
      ),
      message: Text(retry.failureMessage)
    )
    .accessibilityIdentifier("messageRequests.detail.replyFailedNotice")
  }

  fileprivate var acceptedReplyRetryBar: some View {
    VStack(spacing: Space.sm) {
      HStack(spacing: Space.sm) {
        TextField(
          String(
            localized: "Retry reply…",
            comment: "Placeholder for retrying an unsent initial reply on an accepted message request"
          ),
          text: $replyText,
          axis: .vertical
        )
        .appFont(AppTextRole.body)
        .lineLimit(1...3)
        .disabled(inFlight != nil)
        .submitLabel(.send)
        .onSubmit {
          submitRetryReply()
        }
        .accessibilityIdentifier("messageRequests.detail.replyField")

        Button {
          submitRetryReply()
        } label: {
          Text("Retry", comment: "Button to retry sending a failed initial reply")
        }
        .buttonStyle(.catbird(.primary, size: .sm, isLoading: inFlight != nil))
        .disabled(trimmedReplyText.isEmpty || inFlight != nil)
        .accessibilityLabel(
          Text("Retry sending reply", comment: "VoiceOver label for retrying a failed initial reply")
        )
        .accessibilityIdentifier("messageRequests.detail.retryReply")
      }
      .padding(.leading, Space.md)
      .padding(.trailing, Space.xs)
      .padding(.vertical, Space.xs)
      .background(theme.surface(.elevated), in: Radius.md.shape)
      .overlay {
        Radius.md.shape.strokeBorder(theme.border(.subtle), lineWidth: 1)
      }

      if let onOpenAcceptedChat {
        Button {
          onOpenAcceptedChat()
        } label: {
          Text("Open Chat", comment: "Button to open the accepted conversation without resending the failed reply")
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(.catbird(.tonal, size: .md, fullWidth: true))
        .disabled(inFlight != nil)
        .accessibilityIdentifier("messageRequests.detail.openAcceptedChat")
      }
    }
    .padding(.horizontal, Space.xl)
    .padding(.top, Space.md)
    .padding(.bottom, Space.sm)
    .background(theme.surface(.elevated))
    .overlay(alignment: .top) {
      CatbirdHairline()
    }
  }

  fileprivate func submitRetryReply() {
    let text = trimmedReplyText
    guard !text.isEmpty, inFlight == nil, let onRetryReply else { return }
    onRetryReply(text)
  }

  fileprivate func restoreUnsentReplyIfNeeded() {
    guard trimmedReplyText.isEmpty, let unsent = pendingReplyRetry?.unsentText else { return }
    replyText = unsent
  }
}
