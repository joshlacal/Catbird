//
//  ShareToChatActivity.swift
//  Catbird
//
//  Created for sharing posts to Bluesky chat conversations
//

#if os(iOS)
  import UIKit
  import SwiftUI
  import Petrel
  import OSLog
  import Observation
  import CatbirdMLSCore

  /// Custom UIActivity for sharing posts to chat
  class ShareToChatActivity: UIActivity {

    private let post: AppBskyFeedDefs.PostView
    private let appState: AppState
    private let sceneContext: SceneNavigationContext

    init(post: AppBskyFeedDefs.PostView, appState: AppState, sceneContext: SceneNavigationContext) {
      self.post = post
      self.appState = appState
      self.sceneContext = sceneContext
      super.init()
    }

    override var activityType: UIActivity.ActivityType? {
      return UIActivity.ActivityType("blue.catbird.share-to-chat")
    }

    override var activityTitle: String? {
      return String(localized: "Send to Chat", comment: "Share sheet activity title to send a post via chat")
    }

    override var activityImage: UIImage? {
      return UIImage(systemName: "bubble.left.and.bubble.right")
    }

    override class var activityCategory: UIActivity.Category {
      return .action
    }

    override func canPerform(withActivityItems activityItems: [Any]) -> Bool {
      // UIActivity's synchronous availability callback is not actor-isolated.
      // Reject unexpected background queries before reading live scene state.
      guard Thread.isMainThread else { return false }
      return MainActor.assumeIsolated {
        self.appState.isAuthenticated
          && !self.sceneContext.isInvalidated
          && self.sceneContext.accountDID == self.appState.userDID
      }
    }

    override func perform() {
      activityDidFinish(true)
    }

    override var activityViewController: UIViewController? {
      let chatSelectionView = ModernChatSelectionView(post: post, appState: appState, sceneContext: sceneContext) {
        [weak self] in
        self?.activityDidFinish(true)
      }
      .applyAppStateEnvironment(appState)
      .environment(sceneContext)

      let hostingController = UIHostingController(rootView: chatSelectionView)
      hostingController.modalPresentationStyle = .pageSheet

      if let sheet = hostingController.sheetPresentationController {
        sheet.detents = [.medium(), .large()]
        sheet.prefersGrabberVisible = true
        sheet.preferredCornerRadius = 20
      }

      return hostingController
    }
  }

  /// Custom UIActivity for sharing posts to MLS secure chats
  class ShareToMLSChatActivity: UIActivity {

    private let post: AppBskyFeedDefs.PostView
    private let appState: AppState
    private let sceneContext: SceneNavigationContext

    init(post: AppBskyFeedDefs.PostView, appState: AppState, sceneContext: SceneNavigationContext) {
      self.post = post
      self.appState = appState
      self.sceneContext = sceneContext
      super.init()
    }

    override var activityType: UIActivity.ActivityType? {
      return UIActivity.ActivityType("blue.catbird.share-to-mls-chat")
    }

    override var activityTitle: String? {
      return String(localized: "Share to Secure Chat", comment: "Share sheet activity title to share a post to an end-to-end encrypted MLS chat")
    }

    override var activityImage: UIImage? {
      return UIImage(systemName: "lock.shield")
    }

    override class var activityCategory: UIActivity.Category {
      return .action
    }

    override func canPerform(withActivityItems activityItems: [Any]) -> Bool {
      // UIActivity's synchronous availability callback is not actor-isolated.
      // Reject unexpected background queries before reading live scene state.
      guard Thread.isMainThread else { return false }
      return MainActor.assumeIsolated {
        self.appState.isAuthenticated
          && !self.sceneContext.isInvalidated
          && self.sceneContext.accountDID == self.appState.userDID
      }
    }

    override func perform() {
      activityDidFinish(true)
    }

    override var activityViewController: UIViewController? {
      let mlsChatSelectionView = MLSChatSelectionView(post: post, appState: appState, sceneContext: sceneContext) {
        [weak self] in
        self?.activityDidFinish(true)
      }
      .applyAppStateEnvironment(appState)
      .environment(sceneContext)

      let hostingController = UIHostingController(rootView: mlsChatSelectionView)
      hostingController.modalPresentationStyle = .pageSheet

      if let sheet = hostingController.sheetPresentationController {
        sheet.detents = [.medium(), .large()]
        sheet.prefersGrabberVisible = true
        sheet.preferredCornerRadius = 20
      }

      return hostingController
    }
  }

  /// Wrapper for sharing post data
  class ShareablePost: NSObject, UIActivityItemSource {
    let post: AppBskyFeedDefs.PostView

    init(post: AppBskyFeedDefs.PostView) {
      self.post = post
      super.init()
    }

    func activityViewControllerPlaceholderItem(_ activityViewController: UIActivityViewController) -> Any {
      ActionButtonViewModel.shareURL(for: post) ?? URL(string: "https://bsky.app")!
    }

    func activityViewController(
      _ activityViewController: UIActivityViewController,
      itemForActivityType activityType: UIActivity.ActivityType?
    ) -> Any? {
      if activityType?.rawValue == "blue.catbird.share-to-chat" { return post }
      return ActionButtonViewModel.shareURL(for: post)
    }
  }

  struct NativePostShareSheet: UIViewControllerRepresentable {
    let post: AppBskyFeedDefs.PostView
    let appState: AppState
    let sceneContext: SceneNavigationContext

    func makeUIViewController(context: Context) -> UIActivityViewController {
      UIActivityViewController(
        activityItems: [ShareablePost(post: post)],
        applicationActivities: [
          ShareToMLSChatActivity(post: post, appState: appState, sceneContext: sceneContext),
          ShareToChatActivity(post: post, appState: appState, sceneContext: sceneContext),
        ]
      )
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) { }
  }

  enum ShareRecipientError: LocalizedError {
    case unavailable, lookupFailed, accountChanged

    var errorDescription: String? {
      switch self {
      case .unavailable:
        String(localized: "This person can’t receive a Bluesky message from this account.", comment: "Error when the selected recipient cannot receive Bluesky chat messages")
      case .lookupFailed:
        String(localized: "Couldn’t load this chat. Please try again.", comment: "Error when resolving or creating a Bluesky chat conversation fails")
      case .accountChanged:
        String(localized: "Your account changed. Open sharing again from the account you want to use.", comment: "Error when the active account switches while sharing a post to chat")
      }
    }

    static func message(for error: Error) -> String {
      if let error = error as? ATProtoError<ChatBskyConvoGetConvoForMembers.Error> {
        switch error.error {
        case .accountSuspended, .blockedActor, .blockedSubject, .messagesDisabled, .notFollowedBySender:
          return ShareRecipientError.unavailable.localizedDescription
        case .recipientNotFound:
          return String(localized: "This account could not be found. Try another recipient.", comment: "Error when the chat recipient account does not exist")
        }
      }
      if let error = error as? ShareRecipientError { return error.localizedDescription }
      return ShareRecipientError.lookupFailed.localizedDescription
    }
  }

  /// Owns request identity separately from SwiftUI rendering. A cancelled or
  /// replaced request may finish, but it cannot publish recipients or navigate.
  @MainActor
  @Observable
  final class ShareRecipientSelectionModel {
    let accountDID: String
    let originSceneID: UUID
    private let isOriginValid: () -> Bool
    private let search: (String) async throws -> [AppBskyActorDefs.ProfileViewBasic]
    private let resolve: (String) async throws -> String
    private var searchGeneration = 0
    private var selectionGeneration = 0
    private var cancelled = false

    private(set) var searchResults: [AppBskyActorDefs.ProfileViewBasic] = []
    private(set) var isSearching = false
    private(set) var isSelecting = false
    private(set) var errorMessage: String?

    init(
      accountDID: String,
      originSceneID: UUID,
      isOriginValid: @escaping () -> Bool,
      search: @escaping (String) async throws -> [AppBskyActorDefs.ProfileViewBasic],
      resolve: @escaping (String) async throws -> String
    ) {
      self.accountDID = accountDID
      self.originSceneID = originSceneID
      self.isOriginValid = isOriginValid
      self.search = search
      self.resolve = resolve
    }

    var isCurrent: Bool { !cancelled && isOriginValid() }

    func cancel() {
      cancelled = true
      searchGeneration += 1
      selectionGeneration += 1
      searchResults = []
      isSearching = false
      isSelecting = false
    }

    func searchRecipients(_ text: String, debounce: Duration = .milliseconds(250)) async {
      searchGeneration += 1
      let generation = searchGeneration
      let query = text.trimmingCharacters(in: .whitespacesAndNewlines)
      searchResults = []
      errorMessage = nil
      isSearching = false
      guard isCurrent, query.count >= 2 else { return }
      isSearching = true
      defer { if generation == searchGeneration { isSearching = false } }
      do {
        try await Task.sleep(for: debounce)
        guard isCurrent, !Task.isCancelled, generation == searchGeneration else { return }
        let results = try await search(query)
        guard isCurrent, !Task.isCancelled, generation == searchGeneration else { return }
        searchResults = results.filter { $0.did.didString() != self.accountDID }
      } catch {
        guard isCurrent, !Task.isCancelled, generation == searchGeneration,
              !(error is CancellationError) else { return }
        errorMessage = String(localized: "Couldn’t search for people. Please try again.", comment: "Error when searching for chat recipients fails")
      }
    }

    func select(recipientDID: String) async -> String? {
      guard isCurrent, !isSelecting, recipientDID != accountDID else { return nil }
      selectionGeneration += 1
      let generation = selectionGeneration
      isSelecting = true
      errorMessage = nil
      defer { if generation == selectionGeneration { isSelecting = false } }
      do {
        let convoId = try await resolve(recipientDID)
        guard isCurrent, !Task.isCancelled, generation == selectionGeneration else { return nil }
        return convoId
      } catch {
        guard isCurrent, !Task.isCancelled, generation == selectionGeneration,
              !(error is CancellationError) else { return nil }
        errorMessage = ShareRecipientError.message(for: error)
        return nil
      }
    }

    static func canMessage(_ profile: AppBskyActorDefs.ProfileViewBasic) -> Bool {
      guard profile.viewer?.blockedBy != true, profile.viewer?.blocking == nil,
            profile.viewer?.blockingByList == nil else { return false }
      switch profile.associated?.chat?.allowIncoming {
      case "all": return true
      case "following", nil: return profile.viewer?.followedBy != nil
      default: return false
      }
    }

    private static func cache(_ conversation: ChatBskyConvoDefs.ConvoView, in appState: AppState) {
      // Called synchronously only after the exact-auth response and active-account
      // guards. Keep recipient metadata ready for the destination's preview.
      let manager = appState.chatManager
      if let index = manager.conversations.firstIndex(where: { $0.id == conversation.id }) {
        manager.conversations[index] = conversation
      } else {
        manager.conversations.insert(conversation, at: 0)
      }
      manager.updateConversationsByStatus()
    }

    static func live(appState: AppState, sceneContext: SceneNavigationContext) -> ShareRecipientSelectionModel {
      let accountDID = appState.userDID
      let client = appState.atProtoClient
      // Capture this context, not a proxy for whichever window becomes active.
      let isOriginValid = {
        !sceneContext.isInvalidated && sceneContext.accountDID == accountDID
      }
      return ShareRecipientSelectionModel(
        accountDID: accountDID,
        originSceneID: sceneContext.sceneID,
        isOriginValid: isOriginValid,
        search: { query in
          guard let client, isOriginValid() else { throw ShareRecipientError.accountChanged }
          let continuity = await client.authContinuitySnapshot()
          guard continuity.did == accountDID else { throw ShareRecipientError.accountChanged }
          let result = try await client.performGeneratedRequestWithExactAuthContinuity(matching: continuity) {
            try await client.app.bsky.actor.searchActorsTypeahead(input: .init(q: query, limit: 10))
          }
          guard case .performed(let response) = result else { throw ShareRecipientError.accountChanged }
          guard (200...299).contains(response.responseCode), let data = response.data else {
            throw ShareRecipientError.lookupFailed
          }
          return data.actors
        },
        resolve: { recipientDID in
          guard let client, isOriginValid() else { throw ShareRecipientError.accountChanged }
          let continuity = await client.authContinuitySnapshot()
          guard continuity.did == accountDID else { throw ShareRecipientError.accountChanged }
          let members = try [DID(didString: accountDID), DID(didString: recipientDID)]
          let availability = try await client.performGeneratedRequestWithExactAuthContinuity(matching: continuity) {
            try await client.chat.bsky.convo.getConvoAvailability(input: .init(members: members))
          }
          try Task.checkCancellation()
          guard isOriginValid(),
                case .performed(let response) = availability else { throw ShareRecipientError.accountChanged }
          guard (200...299).contains(response.responseCode), let data = response.data else {
            throw ShareRecipientError.lookupFailed
          }
          guard data.canChat else { throw ShareRecipientError.unavailable }
          if let convo = data.convo {
            guard !convo.isLockedForSending else { throw ShareRecipientError.unavailable }
            cache(convo, in: appState)
            return convo.id
          }
          let creation = try await client.performGeneratedRequestWithExactAuthContinuity(matching: continuity) {
            try await client.chat.bsky.convo.getConvoForMembers(input: .init(members: members))
          }
          try Task.checkCancellation()
          guard isOriginValid(),
                case .performed(let created) = creation else { throw ShareRecipientError.accountChanged }
          guard (200...299).contains(created.responseCode), let convo = created.data?.convo else {
            throw ShareRecipientError.lookupFailed
          }
          guard !convo.isLockedForSending else { throw ShareRecipientError.unavailable }
          cache(convo, in: appState)
          return convo.id
        }
      )
    }
  }

  // MARK: - Modern iOS 18 Chat Selection View

  @available(iOS 18.0, *)
  struct ModernChatSelectionView: View {
    let post: AppBskyFeedDefs.PostView
    let appState: AppState
    let sceneContext: SceneNavigationContext
    let onDismiss: () -> Void

    @State private var searchText = ""
    @State private var model: ShareRecipientSelectionModel
    @State private var selectionTask: Task<Void, Never>?
    @State private var mlsConversations: [MLSConversationModel] = []
    @State private var mlsParticipants: [String: [MLSParticipantViewModel]] = [:]
    let onSelectConversation: ((String) -> Void)?
    let conversations: [ChatBskyConvoDefs.ConvoView]?
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.catbirdTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @Environment(\.catbirdAccessibilityPolicy) private var accessibilityPolicy

    private var effectiveReduceMotion: Bool {
      accessibilityPolicy.effectiveReduceMotion(systemReduceMotion: systemReduceMotion)
    }

    private enum ShareTarget: Identifiable {
      case bluesky(ChatBskyConvoDefs.ConvoView)
      case mls(MLSConversationModel, participants: [MLSParticipantViewModel])

      var id: String {
        switch self {
        case .bluesky(let convo): return "bsky:\(convo.id)"
        case .mls(let convo, _): return "mls:\(convo.conversationID)"
        }
      }

      var isEncrypted: Bool {
        if case .mls = self { return true }
        return false
      }

      var lastActivityDate: Date {
        switch self {
        case .bluesky(let convo):
          return UnifiedConversation.bluesky(convo).lastActivityDate
        case .mls(let convo, _):
          return convo.lastMessageAt ?? convo.updatedAt
        }
      }

      func displayTitle(currentUserDID: String) -> String {
        switch self {
        case .bluesky(let convo):
          return convo.displayTitle(currentUserDID: currentUserDID)
        case .mls(let convo, let participants):
          if let title = convo.title?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty {
            return title
          }
          let others = participants.filter { !MLSCredentialBinding.isSameAccount($0.id, as: currentUserDID) }
          let active = others.isEmpty ? participants : others
          let names = active.prefix(2).map { $0.displayName?.isEmpty == false ? ($0.displayName ?? $0.handle) : "@\($0.handle)" }
          guard !names.isEmpty else {
            return String(localized: "Encrypted Chat", comment: "Fallback title for an unnamed encrypted chat in Share to Chat")
          }
          if active.count > 2 {
            return "\(names.joined(separator: ", ")) +\(active.count - 2)"
          }
          return names.joined(separator: ", ")
        }
      }

      func matchesSearch(_ query: String, currentUserDID: String) -> Bool {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return true }
        switch self {
        case .bluesky(let convo):
          return convo.matchesShareSearch(trimmed, currentUserDID: currentUserDID)
        case .mls(let convo, let participants):
          let normalized = trimmed.hasPrefix("@") ? String(trimmed.dropFirst()) : trimmed
          guard !normalized.isEmpty else { return true }
          if let title = convo.title, title.localizedCaseInsensitiveContains(normalized) {
            return true
          }
          let others = participants.filter { !MLSCredentialBinding.isSameAccount($0.id, as: currentUserDID) }
          let active = others.isEmpty ? participants : others
          return active.contains { participant in
            (participant.displayName?.localizedCaseInsensitiveContains(normalized) ?? false)
              || participant.handle.localizedCaseInsensitiveContains(normalized)
          }
        }
      }
    }

    init(
      post: AppBskyFeedDefs.PostView,
      appState: AppState,
      sceneContext: SceneNavigationContext,
      model: ShareRecipientSelectionModel? = nil,
      conversations: [ChatBskyConvoDefs.ConvoView]? = nil,
      onSelectConversation: ((String) -> Void)? = nil,
      onDismiss: @escaping () -> Void
    ) {
      self.post = post
      self.appState = appState
      self.sceneContext = sceneContext
      self.onDismiss = onDismiss
      self.onSelectConversation = onSelectConversation
      self.conversations = conversations
      self._model = State(initialValue: model ?? .live(appState: appState, sceneContext: sceneContext))
    }

    var body: some View {
      NavigationStack {
        ZStack {
          // Background
          Color.primaryBackground(themeManager: appState.themeManager, currentScheme: colorScheme)
            .ignoresSafeArea()

          VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
              if let profile = appState.currentUserProfile {
                Text("Sharing as @\(profile.handle.description)", comment: "Header showing which account is sharing a post to chat — variable is the user's handle.")
                  .font(.subheadline.weight(.semibold))
              } else {
                Text("Sharing from your account", comment: "Header showing the current account is sharing a post to chat")
                  .font(.subheadline.weight(.semibold))
              }
              Text("Choose a chat, then review the post and press Send.")
                .font(.footnote)
                .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal)
            .padding(.top, 8)

            // Modern search bar
            searchBar
              .padding(.horizontal)
              .padding(.top, 8)

            if model.isSearching {
              ProgressView("Searching…").padding()
            }
            if let message = model.errorMessage {
              Text(message)
                .font(.callout)
                .foregroundStyle(.red)
                .padding()
                .accessibilityIdentifier("shareRecipientError")
            }

            // Recipients list
            recipientsList
              .disabled(model.isSelecting)
          }
        }
        .navigationTitle("Send to Chat")
        #if os(iOS)
          .toolbarTitleDisplayMode(.inline)
        #endif
        .toolbar {
          ToolbarItem(placement: .cancellationAction) {
            Button("Cancel", systemImage: "xmark") {
              model.cancel()
              selectionTask?.cancel()
              onDismiss()
            }
          }
        }
        .catbirdAnimation(Motion.instant, value: searchText)
        .overlay {
          if model.isSelecting {
            ZStack {
              Color.black.opacity(0.2).ignoresSafeArea()
              ProgressView("Starting chat…")
                .padding(20)
                .background(.regularMaterial, in: .rect(cornerRadius: 16))
            }
          }
        }
      }
      .task {
        await loadEncryptedConversationsIfNeeded()
      }
      .task(id: searchText) {
        guard isValidOrigin else { return }
        await model.searchRecipients(searchText)
      }
      .onChange(of: sceneContext.isInvalidated) { _, isInvalidated in
        if isInvalidated {
          model.cancel()
          selectionTask?.cancel()
          onDismiss()
        }
      }
      .onDisappear {
        model.cancel()
        selectionTask?.cancel()
      }
    }

    // MARK: - View Components

    private var searchBar: some View {
      HStack(spacing: 12) {
        Image(systemName: "magnifyingglass")
          .foregroundStyle(.secondary)
          .fontWeight(.medium)

        TextField("Search people or conversations", text: $searchText)
          .textFieldStyle(.plain)
          .autocorrectionDisabled(true)

        if !searchText.isEmpty {
          Button {
            Motion.withAnimation(Motion.instant, reduceMotion: effectiveReduceMotion) {
              searchText = ""
            }
          } label: {
            Image(systemName: "xmark.circle.fill")
              .foregroundStyle(.secondary)
              .imageScale(.medium)
          }
          .transition(.scale.combined(with: .opacity))
        }
      }
      .padding(.horizontal, 16)
      .padding(.vertical, 12)
      .background(.regularMaterial, in: .rect(cornerRadius: 16))
    }

    private var recipientsList: some View {
      ScrollView {
        LazyVStack(spacing: 0) {
          if searchText.isEmpty && !recentTargets.isEmpty {
            sectionHeader(LocalizedStringResource("RECENT", comment: "Uppercase section header for recent chat conversations"))
            ScrollView(.horizontal, showsIndicators: false) {
              HStack(spacing: Space.lg) {
                ForEach(recentTargets) { target in
                  recentTargetChip(target)
                }
              }
              .padding(.horizontal)
              .padding(.bottom, Space.md)
            }
          }

          // Search results
          if !searchText.isEmpty && !model.searchResults.isEmpty {
            ForEach(model.searchResults, id: \.did) { profile in
              ModernRecipientRow(
                title: profile.displayName ?? profile.handle.description,
                subtitle: ShareRecipientSelectionModel.canMessage(profile)
                  ? "@\(profile.handle)"
                  : String(localized: "Not available for messages", comment: "Subtitle when a search result cannot receive Bluesky chat messages"),
                avatarURL: profile.avatar?.uriString(),
                isSelected: false,
                showDivider: profile.did != model.searchResults.last?.did,
                isEnabled: ShareRecipientSelectionModel.canMessage(profile)
              ) {
                shareToNewConversation(with: profile)
              }
            }
          }

          // Existing conversations (Bluesky + Encrypted)
          if searchText.isEmpty || (!searchText.isEmpty && !filteredTargets.isEmpty) {
            if !searchText.isEmpty && !model.searchResults.isEmpty {
              sectionHeader(LocalizedStringResource("CONVERSATIONS", comment: "Uppercase section header for existing chat conversations"))
            }

            ForEach(filteredTargets) { target in
              shareTargetRow(target, isLast: target.id == filteredTargets.last?.id)
            }
          }

          // Empty state
          if !model.isSearching && model.errorMessage == nil && filteredTargets.isEmpty && model.searchResults.isEmpty {
            emptyState
          }
        }
        .catbirdAnimation(Motion.enter, value: model.searchResults)
        .catbirdAnimation(Motion.enter, value: filteredTargets.map(\.id))
      }
      .scrollDismissesKeyboard(.interactively)
    }

    private func sectionHeader(_ title: LocalizedStringResource) -> some View {
      HStack {
        Text(title)
          .font(.footnote.weight(.semibold))
          .foregroundStyle(.secondary)
        Spacer()
      }
      .padding(.horizontal)
      .padding(.vertical, 12)
      .background(.background)
    }

    @ViewBuilder
    private var emptyState: some View {
      let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
      if query.isEmpty {
        ContentUnavailableView {
          Label("Search for People", systemImage: "person.crop.circle.badge.plus")
        } description: {
          Text("Search for someone to send this post to.")
        }
        .padding(.vertical, 60)
      } else if query.count < 2 {
        ContentUnavailableView {
          Label("Search for People", systemImage: "magnifyingglass")
        } description: {
          Text("Keep typing to search.")
        }
        .padding(.vertical, 60)
      } else {
        ContentUnavailableView {
          Label("No Results", systemImage: "magnifyingglass")
        } description: {
          Text("No matches for “\(query)”")
        }
        .padding(.vertical, 60)
      }
    }

    @ViewBuilder
    private func shareTargetRow(_ target: ShareTarget, isLast: Bool) -> some View {
      switch target {
      case .bluesky(let conversation):
        conversationRow(conversation, showDivider: !isLast)
      case .mls(let conversation, let participants):
        mlsConversationRow(conversation, participants: participants, showDivider: !isLast)
      }
    }

    @ViewBuilder
    private func conversationRow(_ conversation: ChatBskyConvoDefs.ConvoView, showDivider: Bool) -> some View {
      let userDID = appState.userDID
      let isLocked = conversation.isLockedForSending
      let participants: [MLSParticipantViewModel]? =
        conversation.isGroupConversation
        ? conversation.displayMembersExcludingCurrentUser(currentUserDID: userDID).map { member in
            MLSParticipantViewModel(
              id: member.did.didString(),
              handle: member.handle.description,
              displayName: member.displayName,
              avatarURL: member.finalAvatarURL()
            )
          }
        : nil

      ModernRecipientRow(
        title: conversation.displayTitle(currentUserDID: userDID),
        subtitle: isLocked
          ? String(localized: "Locked", comment: "Subtitle when a chat conversation is locked for sending")
          : (conversation.displaySubtitle(currentUserDID: userDID) ?? ""),
        avatarURL: conversation.directDisplayMember(currentUserDID: userDID)?
          .avatar?.uriString(),
        isSelected: false,
        showDivider: showDivider,
        groupParticipants: participants,
        isEnabled: !isLocked
      ) {
        shareToConversation(conversation)
      }
    }

    @ViewBuilder
    private func mlsConversationRow(
      _ conversation: MLSConversationModel,
      participants: [MLSParticipantViewModel],
      showDivider: Bool
    ) -> some View {
      let userDID = appState.userDID
      let target = ShareTarget.mls(conversation, participants: participants)
      let others = participants.filter { !MLSCredentialBinding.isSameAccount($0.id, as: userDID) }
      let subtitle: String = {
        if others.count == 1, let peer = others.first {
          return "@\(peer.handle)"
        }
        return String(localized: "Encrypted chat", comment: "Subtitle for an encrypted conversation in Share to Chat")
      }()
      let directAvatarURL = others.count == 1 ? others.first?.avatarURL?.absoluteString : nil

      ModernRecipientRow(
        title: target.displayTitle(currentUserDID: userDID),
        subtitle: subtitle,
        avatarURL: directAvatarURL,
        isSelected: false,
        showDivider: showDivider,
        groupParticipants: others.count == 1 ? nil : (others.isEmpty ? participants : others),
        isEnabled: true,
        isEncrypted: true
      ) {
        shareToMLSConversation(conversation)
      }
    }

    // MARK: - Helper Methods

    private var allTargets: [ShareTarget] {
      let bsky = (conversations ?? appState.chatManager.acceptedConversations).map {
        ShareTarget.bluesky($0)
      }
      guard conversations == nil, !mlsConversations.isEmpty else {
        return bsky
      }
      let mls = mlsConversations.map { convo in
        ShareTarget.mls(convo, participants: mlsParticipants[convo.conversationID] ?? [])
      }
      .sorted { $0.lastActivityDate > $1.lastActivityDate }

      var merged: [ShareTarget] = []
      merged.reserveCapacity(bsky.count + mls.count)
      var mlsIndex = mls.startIndex
      for item in bsky {
        while mlsIndex < mls.endIndex, mls[mlsIndex].lastActivityDate > item.lastActivityDate {
          merged.append(mls[mlsIndex])
          mlsIndex += 1
        }
        merged.append(item)
      }
      merged.append(contentsOf: mls[mlsIndex...])
      return merged
    }

    private var filteredTargets: [ShareTarget] {
      allTargets.filter { $0.matchesSearch(searchText, currentUserDID: appState.userDID) }
    }

    private var recentTargets: [ShareTarget] {
      Array(allTargets.prefix(8))
    }

    @ViewBuilder
    private func recentTargetChip(_ target: ShareTarget) -> some View {
      switch target {
      case .bluesky(let conversation):
        recentChip(conversation)
      case .mls(let conversation, let participants):
        recentMLSChip(conversation, participants: participants)
      }
    }

    @ViewBuilder
    private func recentMLSChip(
      _ conversation: MLSConversationModel,
      participants: [MLSParticipantViewModel]
    ) -> some View {
      let userDID = appState.userDID
      let others = participants.filter { !MLSCredentialBinding.isSameAccount($0.id, as: userDID) }
      let title = ShareTarget.mls(conversation, participants: participants).displayTitle(currentUserDID: userDID)
      Button {
        shareToMLSConversation(conversation)
      } label: {
        VStack(spacing: Space.xs) {
          ZStack(alignment: .bottomTrailing) {
            if others.count == 1, let peer = others.first {
              CatbirdAvatar(
                url: peer.avatarURL,
                displayName: peer.displayName,
                handle: peer.handle,
                size: AvatarSize.xl,
                did: peer.id
              )
            } else {
              MLSGroupAvatarView(
                participants: others.isEmpty ? participants : others,
                size: AvatarSize.xl,
                groupAvatarData: conversation.avatarImageData,
                currentUserDID: userDID
              )
            }
            Image(systemName: "lock.circle.fill")
              .symbolRenderingMode(.palette)
              .foregroundStyle(theme.onAccent, theme.semantic(.encryptionShield))
              .appFont(AppTextRole.subheadline)
              .accessibilityHidden(true)
          }
          Text(title)
            .appFont(AppTextRole.caption2)
            .lineLimit(1)
            .frame(width: Space.x6l)
        }
      }
      .buttonStyle(.plain)
      .accessibilityLabel(
        Text("\(title), encrypted chat", comment: "Accessibility label for encrypted conversation chip in Share to Chat")
      )
    }

    @MainActor
    private func loadEncryptedConversationsIfNeeded() async {
      guard conversations == nil,
            isValidOrigin,
            appState.isMLSRuntimeAllowed,
            let coordinator = await appState.getOrOpenMLSCoordinator() else {
        return
      }
      let userDID = appState.userDID
      do {
        let rows = try await coordinator.listConversations(limit: 100)
        guard !Task.isCancelled, isValidOrigin, appState.userDID == userDID else { return }
        let defaults = UserDefaults(suiteName: MLSAppGroupStorage.appGroupIdentifier) ?? .standard
        let deletedForMe = MLSDeletedForMe(accountDID: userDID, defaults: defaults)
        let loaded = rows
          .map { MLSConversationModel(row: $0, currentUserDID: userDID) }
          .filter {
            MLSConversationIdentityBoundary.isCanonicalStableID($0.conversationID)
              && !deletedForMe.isHidden($0.conversationID, latestMessageAt: $0.lastMessageAt)
          }

        var membersByConvo: [String: [String]] = [:]
        var allDIDs = Set<String>()
        for convo in loaded {
          if let members = try? await coordinator.listMembers(conversationId: convo.conversationID) {
            membersByConvo[convo.conversationID] = members
            for did in members { allDIDs.insert(did) }
          }
        }
        guard !Task.isCancelled, isValidOrigin, appState.userDID == userDID else { return }
        let profiles = await appState.mlsProfileEnricher.getCachedProfiles(for: Array(allDIDs))
        var resolvedParticipants: [String: [MLSParticipantViewModel]] = [:]
        for (convoID, dids) in membersByConvo {
          resolvedParticipants[convoID] = dids.map { did in
            let canonical = MLSProfileEnricher.canonicalDID(did)
            let profile = profiles[canonical] ?? profiles[did]
            return MLSParticipantViewModel(
              id: did,
              handle: profile?.handle ?? did.split(separator: ":").last.map(String.init) ?? did,
              displayName: profile?.displayName,
              avatarURL: profile?.avatarURL
            )
          }
        }
        mlsConversations = loaded
        mlsParticipants = resolvedParticipants
      } catch {
        // Non-fatal: Bluesky conversations remain available.
      }
    }

    @ViewBuilder
    private func recentChip(_ conversation: ChatBskyConvoDefs.ConvoView) -> some View {
      let userDID = appState.userDID
      Button {
        shareToConversation(conversation)
      } label: {
        VStack(spacing: 6) {
          if conversation.isGroupConversation {
            MLSGroupAvatarView(
              participants: conversation
                .displayMembersExcludingCurrentUser(currentUserDID: userDID)
                .map { member in
                  MLSParticipantViewModel(
                    id: member.did.didString(),
                    handle: member.handle.description,
                    displayName: member.displayName,
                    avatarURL: member.finalAvatarURL()
                  )
                },
              size: 56
            )
          } else {
            ChatProfileAvatarView(
              profile: conversation.directDisplayMember(currentUserDID: userDID),
              size: 56
            )
          }
          Text(conversation.displayTitle(currentUserDID: userDID))
            .font(.caption2)
            .lineLimit(1)
            .frame(width: 64)
        }
      }
      .buttonStyle(.plain)
      .disabled(conversation.isLockedForSending)
      .opacity(conversation.isLockedForSending ? 0.5 : 1.0)
    }

    private var isValidOrigin: Bool {
      !sceneContext.isInvalidated
        && sceneContext.accountDID == appState.userDID
        && model.accountDID == sceneContext.accountDID
        && model.originSceneID == sceneContext.sceneID
        && model.isCurrent
    }

    private func shareToConversation(_ conversation: ChatBskyConvoDefs.ConvoView) {
      guard isValidOrigin, !model.isSelecting, !conversation.isLockedForSending,
            conversation.members.contains(where: { $0.did.didString() == model.accountDID }) else { return }
      finishSelection(convoId: conversation.id, isMLS: false)
    }

    private func shareToMLSConversation(_ conversation: MLSConversationModel) {
      guard isValidOrigin, !model.isSelecting else { return }
      finishSelection(convoId: conversation.conversationID, isMLS: true)
    }

    private func shareToNewConversation(with profile: AppBskyActorDefs.ProfileViewBasic) {
      guard isValidOrigin, !model.isSelecting, ShareRecipientSelectionModel.canMessage(profile) else { return }
      selectionTask?.cancel()
      selectionTask = Task {
        guard let convoId = await model.select(recipientDID: profile.did.didString()) else { return }
        finishSelection(convoId: convoId, isMLS: false)
      }
    }

    private func finishSelection(convoId: String, isMLS: Bool) {
      guard isValidOrigin else { return }
      if let onSelectConversation {
        onSelectConversation(convoId)
      } else {
        let navigation = sceneContext.navigationManager
        navigation.updateCurrentTab(AppNavigationManager.chatTabIndex)
        navigation.tabSelection?(AppNavigationManager.chatTabIndex)
        // A tab-selection callback can synchronously invalidate its context.
        guard isValidOrigin else { return }
        PendingChatShareStore.shared.stage(PendingChatShare(
          originSceneID: sceneContext.sceneID,
          accountDID: model.accountDID,
          convoId: convoId,
          postRef: ComAtprotoRepoStrongRef(uri: post.uri, cid: post.cid),
          previewEmbed: PendingChatShare.makePreviewEmbed(from: post),
          mlsPostEmbed: isMLS ? PendingChatShare.makeMLSPostEmbed(from: post) : nil
        ))
        if isMLS {
          ExistingConversationFinder.revealIfHidden(convoId, accountDID: model.accountDID)
          navigation.navigate(to: .mlsConversation(convoId), in: AppNavigationManager.chatTabIndex)
        } else {
          navigation.navigate(to: .conversation(convoId), in: AppNavigationManager.chatTabIndex)
        }
      }
      model.cancel()
      onDismiss()
    }
  }

  // MARK: - Modern Recipient Row

  @available(iOS 18.0, *)
  struct ModernRecipientRow: View {
    let title: String
    let subtitle: String
    let avatarURL: String?
    let isSelected: Bool
    let showDivider: Bool
    var groupParticipants: [MLSParticipantViewModel]?
    var isEnabled: Bool = true
    var isEncrypted: Bool = false
    let action: () -> Void

    @Environment(\.catbirdTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @Environment(\.catbirdAccessibilityPolicy) private var accessibilityPolicy
    @State private var isPressed = false

    private var effectiveReduceMotion: Bool {
      accessibilityPolicy.effectiveReduceMotion(systemReduceMotion: systemReduceMotion)
    }

    var body: some View {
      Button(action: action) {
        HStack(spacing: 14) {
          // Avatar
          Group {
            if let groupParticipants, !groupParticipants.isEmpty {
              MLSGroupAvatarView(participants: groupParticipants, size: 48)
            } else if let avatarURL = avatarURL,
              let url = URL(string: avatarURL)
            {
              AsyncImage(url: url) { image in
                image
                  .resizable()
                  .scaledToFill()
              } placeholder: {
                Circle()
                  .fill(.quaternary)
              }
              .frame(width: 48, height: 48)
              .clipShape(Circle())
            } else {
              Circle()
                .fill(.quaternary)
                .overlay {
                  Text(title.prefix(1))
                    .font(.headline)
                    .foregroundStyle(.secondary)
                }
                .frame(width: 48, height: 48)
            }
          }
          .frame(width: 48, height: 48)

          VStack(alignment: .leading, spacing: Space.xs) {
            HStack(spacing: Space.xs) {
              Text(title)
                .appFont(AppTextRole.body.weight(.medium))
                .foregroundStyle(theme.text(.primary))
                .lineLimit(1)

              if isEncrypted {
                Image(systemName: "lock.fill")
                  .appFont(AppTextRole.caption2)
                  .foregroundStyle(theme.semantic(.encryptionShield))
                  .accessibilityLabel(Text("Encrypted", comment: "Accessibility label for encrypted chat lock badge"))
              }
            }

            Text(subtitle)
              .appFont(AppTextRole.callout)
              .foregroundStyle(theme.text(.secondary))
              .lineLimit(1)
          }

          Spacer()

          if isSelected {
            Image(systemName: "checkmark.circle.fill")
              .foregroundStyle(.accent)
              .imageScale(.large)
              .transition(.scale.combined(with: .opacity))
          }
        }
        .padding(.horizontal)
        .padding(.vertical, 12)
        .contentShape(Rectangle())
        .background(isPressed ? Color.secondary.opacity(0.1) : Color.clear)
      }
      .buttonStyle(.plain)
      .disabled(!isEnabled)
      .opacity(isEnabled ? 1.0 : 0.5)
      .scaleEffect(isPressed ? 0.98 : 1.0)
      .onLongPressGesture(minimumDuration: 0, maximumDistance: .infinity) { pressing in
        Motion.withAnimation(Motion.instant, reduceMotion: effectiveReduceMotion) {
          isPressed = pressing
        }
      } perform: {
      }

      if showDivider {
        Divider()
          .padding(.leading, 78)
      }
    }
  }

  // MARK: - Post Preview Sheet

  @available(iOS 18.0, *)
  struct PostPreviewSheet: View {
    let post: AppBskyFeedDefs.PostView
    @Environment(\.dismiss) private var dismiss

    private var previewText: String {
      if let postRecord = post.record.decoded(AppBskyFeedPost.self) {
        return postRecord.text
      }
      return ""
    }

    var body: some View {
      NavigationStack {
        ScrollView {
          CompactPostCard(
            avatarURL: post.author.avatar.flatMap { URL(string: $0.uriString()) },
            displayName: post.author.displayName ?? post.author.handle.description,
            handle: post.author.handle.description,
            text: previewText,
            did: post.author.did.didString(),
            lineLimit: 100,
            footer: {
              HStack(spacing: Space.xl) {
                Label {
                  Text(post.likeCount ?? 0, format: .number)
                } icon: {
                  Image(systemName: "heart")
                }
                Label {
                  Text(post.repostCount ?? 0, format: .number)
                } icon: {
                  Image(systemName: "arrow.2.squarepath")
                }
                Label {
                  Text(post.replyCount ?? 0, format: .number)
                } icon: {
                  Image(systemName: "bubble.left")
                }
              }
              .appFont(AppTextRole.caption)
              .foregroundStyle(.secondary)
            }
          )
          .padding()
        }
        .navigationTitle("Post Preview")
        #if os(iOS)
          .toolbarTitleDisplayMode(.inline)
        #endif
        .toolbar {
          ToolbarItem(placement: .primaryAction) {
              Button {
                  dismiss()
              } label: {
                  Image(systemName: "checkmark")
              }
              .accessibilityLabel(Text("Done", comment: "Button to close the post preview sheet"))
          }
        }
      }
    }
  }

  // MARK: - MLS Chat Selection View

  @available(iOS 18.0, *)
  struct MLSChatSelectionView: View {
    let post: AppBskyFeedDefs.PostView
    let appState: AppState
    let sceneContext: SceneNavigationContext
    let onDismiss: () -> Void

    @State private var searchText = ""
    @State private var messageText = ""
    @State private var selectedConversation: MLSConversationModel? = nil
    @State private var isSending = false
    @State private var isLoading = true
    @State private var conversations: [MLSConversationModel] = []
    @State private var conversationParticipants: [String: [MLSParticipantViewModel]] = [:]
    @State private var showingPostPreview = false
    @FocusState private var isMessageFieldFocused: Bool
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @Environment(\.catbirdAccessibilityPolicy) private var accessibilityPolicy

    private let logger = Logger(subsystem: "blue.catbird", category: "ShareToMLSChat")

    private var effectiveReduceMotion: Bool {
      accessibilityPolicy.effectiveReduceMotion(systemReduceMotion: systemReduceMotion)
    }

    var body: some View {
      NavigationStack {
        ZStack {
          Color.primaryBackground(themeManager: appState.themeManager, currentScheme: colorScheme)
            .ignoresSafeArea()

          VStack(spacing: 0) {
            // Modern search bar
            searchBar
              .padding(.horizontal)
              .padding(.top, 8)

            // Selected conversation chip
            if let conversation = selectedConversation {
              selectedConversationView(conversation)
                .transition(
                  .asymmetric(
                    insertion: .push(from: .bottom).combined(with: .opacity),
                    removal: .push(from: .top).combined(with: .opacity)
                  ))
            }

            // Message composer
            if selectedConversation != nil {
              messageComposer
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }

            // Conversations list
            conversationsList
          }
        }
        .navigationTitle("Share to Secure Chat")
        #if os(iOS)
          .toolbarTitleDisplayMode(.inline)
        #endif
        .toolbar {
          ToolbarItem(placement: .cancellationAction) {
            Button("Cancel", systemImage: "xmark") {
              onDismiss()
            }
            .disabled(isSending)
          }

          ToolbarItem(placement: .primaryAction) {
            if selectedConversation != nil {
              sendButton
            }
          }
        }
        .sheet(isPresented: $showingPostPreview) {
          PostPreviewSheet(post: post)
            .presentationDetents([.medium])
            .presentationDragIndicator(.visible)
        }
        .catbirdAnimation(Motion.enter, value: selectedConversation)
        .catbirdAnimation(Motion.instant, value: searchText)
      }
      .task {
        await loadMLSConversations()
      }
      .onChange(of: sceneContext.isInvalidated) { _, isInvalidated in
        if isInvalidated { onDismiss() }
      }
    }

    private var isValidOrigin: Bool {
      !sceneContext.isInvalidated && sceneContext.accountDID == appState.userDID
    }

    // MARK: - View Components

    private var searchBar: some View {
      HStack(spacing: 12) {
        Image(systemName: "magnifyingglass")
          .foregroundStyle(.secondary)
          .fontWeight(.medium)

        TextField("Search secure conversations", text: $searchText)
          .textFieldStyle(.plain)
          .autocorrectionDisabled(true)

        if !searchText.isEmpty {
          Button {
            Motion.withAnimation(Motion.instant, reduceMotion: effectiveReduceMotion) {
              searchText = ""
            }
          } label: {
            Image(systemName: "xmark.circle.fill")
              .foregroundStyle(.secondary)
              .imageScale(.medium)
          }
          .transition(.scale.combined(with: .opacity))
        }
      }
      .padding(.horizontal, 16)
      .padding(.vertical, 12)
      .background(.regularMaterial, in: .rect(cornerRadius: 16))
    }

    private func selectedConversationView(_ conversation: MLSConversationModel) -> some View {
      let participants = conversationParticipants[conversation.conversationID] ?? []
      let displayTitle = conversation.title ?? participantsDisplayName(participants)

      return HStack(spacing: 12) {
        // Group avatar
        MLSGroupAvatarView(
          participants: participants,
          size: 32,
          groupAvatarData: conversation.avatarImageData,
          currentUserDID: appState.userDID
        )

        VStack(alignment: .leading, spacing: 2) {
          HStack(spacing: 4) {
            Text(displayTitle)
              .font(.subheadline.weight(.medium))
            Image(systemName: "lock.shield.fill")
              .font(.system(size: 10))
              .foregroundColor(.green)
          }
          Text("\(participants.count) members", comment: "Member count in a secure chat conversation — variable is the number of members.")
            .font(.caption)
            .foregroundStyle(.secondary)
        }

        Spacer()

        Button {
          Motion.withAnimation(Motion.instant, reduceMotion: effectiveReduceMotion) {
            selectedConversation = nil
            isMessageFieldFocused = false
          }
        } label: {
          Image(systemName: "xmark.circle.fill")
            .foregroundStyle(.secondary)
            .imageScale(.medium)
        }
        .accessibilityLabel(Text("Deselect conversation", comment: "Button to clear the selected conversation when sharing a post"))
      }
      .padding(.horizontal, 16)
      .padding(.vertical, 12)
      .background(.ultraThinMaterial, in: .rect(cornerRadius: 12))
      .padding(.horizontal)
      .padding(.vertical, 8)
    }

    private var messageComposer: some View {
      VStack(alignment: .leading, spacing: 8) {
        HStack {
          Text("Message", comment: "Field label above the optional message text editor when sharing a post")
            .font(.footnote.weight(.medium))
            .foregroundStyle(.secondary)

          Spacer()

          // Post preview button
          Button {
            showingPostPreview = true
          } label: {
            Label {
              Text("Preview", comment: "Button to preview the post being shared")
            } icon: {
              Image(systemName: "eye")
            }
              .font(.caption.weight(.medium))
              .foregroundStyle(.accent)
          }

          Text(verbatim: "\(messageText.count.formatted(.number))/\(1000.formatted(.number.grouping(.never)))")
            .font(.caption2)
            .foregroundStyle(
              messageText.count > 900
                ? .red
                : Color.dynamicTertiaryBackground(appState.themeManager, currentScheme: colorScheme)
            )
            .contentTransition(.numericText())
        }

        TextEditor(text: $messageText)
          .focused($isMessageFieldFocused)
          .scrollContentBackground(.hidden)
          .padding(.horizontal, 12)
          .padding(.vertical, 8)
          .background(.regularMaterial, in: .rect(cornerRadius: 12))
          .frame(minHeight: 80, maxHeight: 120)
          .onChange(of: messageText) { _, newValue in
            if newValue.count > 1000 {
              messageText = String(newValue.prefix(1000))
            }
          }

        Text("The post will be attached as an end-to-end encrypted embed")
          .font(.caption2)
          .foregroundStyle(.tertiary)
      }
      .padding(.horizontal)
      .padding(.bottom, 8)
    }

    private var sendButton: some View {
      Button {
        sendMessage()
      } label: {
        if isSending {
          ProgressView()
            .controlSize(.small)
        } else {
          Text("Send")
            .fontWeight(.semibold)
        }
      }
      .disabled(isSending)
    }

    private var conversationsList: some View {
      ScrollView {
        LazyVStack(spacing: 0) {
          if isLoading {
            ProgressView("Loading secure conversations...")
              .padding(.vertical, 60)
          } else if filteredConversations.isEmpty {
            emptyState
          } else {
            ForEach(filteredConversations) { conversation in
              let participants = conversationParticipants[conversation.conversationID] ?? []
              MLSConversationSelectionRow(
                conversation: conversation,
                participants: participants,
                isSelected: selectedConversation?.conversationID == conversation.conversationID,
                showDivider: conversation.conversationID != filteredConversations.last?.conversationID,
                action: { selectConversation(conversation) },
                currentUserDID: appState.userDID
              )
            }
          }
        }
        .catbirdAnimation(Motion.enter, value: filteredConversations.map { $0.conversationID })
      }
      .scrollDismissesKeyboard(.interactively)
    }

    private var emptyState: some View {
      ContentUnavailableView {
        Label("No Secure Conversations", systemImage: "lock.shield")
      } description: {
        if searchText.isEmpty {
          Text("Start a secure conversation first to share posts")
        } else {
          Text("No secure conversations found for “\(searchText)”", comment: "Empty state message when searching secure chats yields no matches — variable is the search query.")
        }
      }
      .padding(.vertical, 60)
    }

    // MARK: - Helper Methods

    private var filteredConversations: [MLSConversationModel] {
      if searchText.isEmpty {
        return conversations
      }

      return conversations.filter { conversation in
        // Search by conversation title
        if let title = conversation.title, title.localizedCaseInsensitiveContains(searchText) {
          return true
        }

        // Search by participant names
        if let participants = conversationParticipants[conversation.conversationID] {
          for participant in participants {
            if participant.handle.localizedCaseInsensitiveContains(searchText) {
              return true
            }
            if let displayName = participant.displayName,
               displayName.localizedCaseInsensitiveContains(searchText) {
              return true
            }
          }
        }

        return false
      }
    }

    private func selectConversation(_ conversation: MLSConversationModel) {
      Motion.withAnimation(Motion.enter, reduceMotion: effectiveReduceMotion) {
        selectedConversation = conversation
        searchText = ""
        isMessageFieldFocused = true
      }
    }

    private func participantsDisplayName(_ participants: [MLSParticipantViewModel]) -> String {
      if participants.isEmpty {
        return String(localized: "Secure Chat", comment: "Fallback title for an unnamed end-to-end encrypted chat")
      }

      let names = participants.prefix(3).compactMap { $0.displayName ?? $0.handle }
      if names.isEmpty {
        return String(localized: "Secure Chat", comment: "Fallback title for an unnamed end-to-end encrypted chat")
      }

      if participants.count > 3 {
        let overflow = participants.count - 3
        return String(
          localized: "\(names.joined(separator: ", ")) +\(overflow)",
          comment: "Truncated chat participant list with overflow count — first variable is formatted participant names, second is remaining member count."
        )
      }

      return names.joined(separator: ", ")
    }

    private func loadMLSConversations() async {
      isLoading = true
      defer { isLoading = false }

      let userDID = appState.userDID

      guard let mlsCoordinator = await appState.getOrOpenMLSCoordinator() else {
        conversations = []
        return
      }

      do {
        let rows = try await mlsCoordinator.listConversations(limit: 100)
        let loadedConversations = rows.map { MLSConversationModel(row: $0, currentUserDID: userDID) }
        let identityRecords = loadedConversations.map {
          MLSConversationIdentityBoundary.Record(
            conversationID: $0.conversationID,
            groupID: $0.groupID.hexEncodedString()
          )
        }
        guard let canonicalRecords = try? MLSConversationIdentityBoundary.canonicalize(identityRecords) else {
          logger.warning("Refusing live MLS conversations with ambiguous identity rows")
          conversations = []
          return
        }
        let canonicalIDs = Set(canonicalRecords.map(\.conversationID))

        for conversation in loadedConversations {
          if !canonicalIDs.contains(conversation.conversationID) {
            let reason = !MLSConversationIdentityBoundary.isCanonicalStableID(conversation.conversationID)
              ? "non-canonical conversation ID"
              : "unresolved or ambiguous identity mapping"
            logger.warning("Excluding non-canonical MLS conversation row from share list: conversationID=\(conversation.conversationID, privacy: .public), groupID=\(conversation.groupID.hexEncodedString(), privacy: .public), reason=\(reason, privacy: .public)")
          }
        }

        var canonicalMembersByConvoID: [String: [MLSMemberModel]] = [:]
        var seenConvoIDs = Set<String>()
        conversations = loadedConversations.filter {
          canonicalIDs.contains($0.conversationID) && seenConvoIDs.insert($0.conversationID).inserted
        }
        for conversation in conversations {
          let convoID = conversation.conversationID
          let msgRows = (try? await mlsCoordinator.listMessages(conversationId: convoID, limit: 20)) ?? []
          var seenDIDs = Set<String>()
          canonicalMembersByConvoID[convoID] = msgRows.compactMap { row in
            guard seenDIDs.insert(row.senderDid).inserted else { return nil }
            return MLSMemberModel(
              memberID: "\(convoID):\(row.senderDid)",
              conversationID: convoID,
              currentUserDID: userDID,
              did: row.senderDid
            )
          }
        }
        logger.info("Loaded \(self.conversations.count) MLS conversations for sharing")

        await loadConversationParticipants(membersByConvoID: canonicalMembersByConvoID, userDID: userDID)
      } catch {
        logger.error("Failed to load MLS conversations: \(error)")
        conversations = []
      }
    }

    private func loadConversationParticipants(membersByConvoID: [String: [MLSMemberModel]], userDID: String) async {
      var allDIDs = Set<String>()

      for (_, members) in membersByConvoID {
        for member in members {
          allDIDs.insert(member.did)
        }
      }

      var profilesByDID: [String: MLSProfileEnricher.ProfileData] = [:]
      if let client = appState.atProtoClient {
        profilesByDID = await fetchProfilesForDIDs(Array(allDIDs), client: client)
      }

      for (convoID, members) in membersByConvoID {
        let participants = members.map { member -> MLSParticipantViewModel in
          let profile = profilesByDID[member.did]
          return MLSParticipantViewModel(
            id: member.did,
            handle: profile?.handle ?? member.handle ?? member.did.split(separator: ":").last.map(String.init) ?? member.did,
            displayName: profile?.displayName ?? member.displayName,
            avatarURL: profile?.avatarURL
          )
        }
        conversationParticipants[convoID] = participants
      }
    }

    private func fetchProfilesForDIDs(_ dids: [String], client: ATProtoClient) async -> [String: MLSProfileEnricher.ProfileData] {
      var profilesByDID: [String: MLSProfileEnricher.ProfileData] = [:]

      let batchSize = 25
      let batches = stride(from: 0, to: dids.count, by: batchSize).map {
        Array(dids[$0..<min($0 + batchSize, dids.count)])
      }

      for batch in batches {
        do {
          let actors = try batch.map { try ATIdentifier(string: $0) }
          let params = AppBskyActorGetProfiles.Parameters(actors: actors)
          let (code, response) = try await client.app.bsky.actor.getProfiles(input: params)

          guard code >= 200 && code < 300, let profiles = response?.profiles else {
            continue
          }

          for profile in profiles {
            let profileData = MLSProfileEnricher.ProfileData(from: profile)
            profilesByDID[profileData.did] = profileData
          }

        } catch {
          logger.error("Failed to fetch profile batch: \(error)")
        }
      }

      return profilesByDID
    }

    private func sendMessage() {
      guard isValidOrigin, let conversation = selectedConversation else { return }
      let accountDID = sceneContext.accountDID

      isSending = true

      Task {
        do {
          guard let mlsCoordinator = await appState.getOrOpenMLSCoordinator() else {
            throw NSError(
              domain: "MLSChat",
              code: -1,
              userInfo: [NSLocalizedDescriptionKey: String(localized: "MLS service not available", comment: "Error description when the end-to-end encrypted chat service is unavailable")]
            )
          }

          let postEmbed = createPostEmbed(from: post)
          let baseText = messageText.trimmingCharacters(in: .whitespacesAndNewlines)
          let wireText: String
          if let encoded = try? MLSMessagePayload.text(baseText, embed: .post(postEmbed)).encodeToJSON(),
             let jsonString = String(data: encoded, encoding: .utf8)
          {
            wireText = jsonString
          } else {
            let postURI = post.uri.uriString()
            wireText = baseText.isEmpty ? "📝 Shared a post\n\(postURI)" : "\(baseText)\n\(postURI)"
          }

          let sentRow = try await mlsCoordinator.sendMessage(
            conversationId: conversation.conversationID,
            text: wireText
          )

          logger.info("Sent post to MLS conversation \(conversation.conversationID): \(sentRow.messageId)")

          await MainActor.run {
            guard isValidOrigin, sceneContext.accountDID == accountDID else {
              onDismiss()
              return
            }
            let navigation = sceneContext.navigationManager
            navigation.updateCurrentTab(AppNavigationManager.chatTabIndex)
            navigation.tabSelection?(AppNavigationManager.chatTabIndex)
            // A tab-selection callback can synchronously invalidate its context.
            if isValidOrigin {
              navigation.navigate(
                to: .mlsConversation(conversation.conversationID),
                in: AppNavigationManager.chatTabIndex
              )
            }
            onDismiss()
          }

        } catch {
          logger.error("Failed to send post to MLS conversation: \(error)")
          await MainActor.run {
            isSending = false
          }
        }
      }
    }

    private func createPostEmbed(from post: AppBskyFeedDefs.PostView) -> MLSPostEmbed {
      // Extract post text
      let postText: String
      if let feedPost = post.record.decoded(AppBskyFeedPost.self) {
        postText = feedPost.text
      } else {
        postText = ""
      }

      // Extract images if present
      var images: [MLSPostImage]?
      if let embed = post.embed {
        switch embed {
        case .appBskyEmbedImagesView(let imagesView):
          let mappedImages = imagesView.images.compactMap { imageView -> MLSPostImage? in
            guard let fullsize = imageView.fullsize.url, let thumb = imageView.thumb.url else {
              return nil
            }
            return MLSPostImage(
              thumb: thumb,
              fullsize: fullsize,
              alt: imageView.alt
            )
          }
          images = mappedImages.isEmpty ? nil : mappedImages
        case .appBskyEmbedGalleryView(let galleryView):
          let mappedImages = galleryView.items.compactMap { item -> MLSPostImage? in
            guard case .appBskyEmbedGalleryViewImage(let image) = item,
                  let fullsize = image.fullsize.url, let thumb = image.thumbnail.url else {
              return nil
            }
            return MLSPostImage(
              thumb: thumb,
              fullsize: fullsize,
              alt: image.alt
            )
          }
          images = mappedImages.isEmpty ? nil : mappedImages
        default:
          break
        }
      }

      return MLSPostEmbed(
        uri: post.uri.uriString(),
        cid: post.cid.string,
        authorDid: post.author.did.description,
        authorHandle: post.author.handle.description,
        authorDisplayName: post.author.displayName,
        authorAvatar: post.author.finalAvatarURL(),
        text: postText,
        createdAt: post.indexedAt.date,
        likeCount: post.likeCount,
        replyCount: post.replyCount,
        repostCount: post.repostCount,
        images: images
      )
    }
  }

  // MARK: - MLS Conversation Selection Row

  @available(iOS 18.0, *)
  struct MLSConversationSelectionRow: View {
    let conversation: MLSConversationModel
    let participants: [MLSParticipantViewModel]
    let isSelected: Bool
    let showDivider: Bool
    let action: () -> Void
    var currentUserDID: String? = nil

    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @Environment(\.catbirdAccessibilityPolicy) private var accessibilityPolicy
    @State private var isPressed = false

    private var effectiveReduceMotion: Bool {
      accessibilityPolicy.effectiveReduceMotion(systemReduceMotion: systemReduceMotion)
    }

    private var displayTitle: String {
      if let title = conversation.title, !title.isEmpty {
        return title
      }

      // Build title from participants
      if participants.isEmpty {
        return String(localized: "Secure Chat", comment: "Fallback title for an unnamed end-to-end encrypted chat")
      }

      let names = participants.prefix(2).compactMap { $0.displayName ?? $0.handle }
      if names.isEmpty {
        return String(localized: "Secure Chat", comment: "Fallback title for an unnamed end-to-end encrypted chat")
      }

      if participants.count > 2 {
        let overflow = participants.count - 2
        return String(
          localized: "\(names.joined(separator: ", ")) +\(overflow)",
          comment: "Truncated chat participant list with overflow count — first variable is formatted participant names, second is remaining member count."
        )
      }

      return names.joined(separator: ", ")
    }

    var body: some View {
      Button(action: action) {
        HStack(spacing: 14) {
          // Group avatar
          MLSGroupAvatarView(
            participants: participants,
            size: 48,
            groupAvatarData: conversation.avatarImageData,
            currentUserDID: currentUserDID
          )

          VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 4) {
              Text(displayTitle)
                .font(.body.weight(.medium))
                .foregroundStyle(.primary)
                .lineLimit(1)

              // E2EE indicator
              Image(systemName: "lock.shield.fill")
                .font(.system(size: 12))
                .foregroundColor(.green)
            }

            Text("\(participants.count) members", comment: "Member count in a secure chat conversation — variable is the number of members.")
              .font(.callout)
              .foregroundStyle(.secondary)
              .lineLimit(1)
          }

          Spacer()

          if isSelected {
            Image(systemName: "checkmark.circle.fill")
              .foregroundStyle(.accent)
              .imageScale(.large)
              .transition(.scale.combined(with: .opacity))
          }
        }
        .padding(.horizontal)
        .padding(.vertical, 12)
        .contentShape(Rectangle())
        .background(isPressed ? Color.secondary.opacity(0.1) : Color.clear)
      }
      .buttonStyle(.plain)
      .scaleEffect(isPressed ? 0.98 : 1.0)
      .onLongPressGesture(minimumDuration: 0, maximumDistance: .infinity) { pressing in
        Motion.withAnimation(Motion.instant, reduceMotion: effectiveReduceMotion) {
          isPressed = pressing
        }
      } perform: {
      }

      if showDivider {
        Divider()
          .padding(.leading, 78)
      }
    }
  }

#else
  import Petrel
  import SwiftUI

  // macOS stubs for sharing functionality
  class ShareToChatActivity {
    init(post: AppBskyFeedDefs.PostView, appState: AppState) {
      // macOS stub - sharing features not available
    }
  }

  class ShareToMLSChatActivity {
    init(post: AppBskyFeedDefs.PostView, appState: AppState) {
      // macOS stub - sharing features not available
    }
  }

  class ShareablePost {
    init(post: AppBskyFeedDefs.PostView) {
      // macOS stub
    }
  }

#endif
