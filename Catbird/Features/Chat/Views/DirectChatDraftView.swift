#if os(iOS)
import CatbirdMLSCore
  import AuthenticationServices
import OSLog
import Petrel
import SwiftUI

/// The chat screen for a person you have no conversation with yet: their profile at the top,
/// a visible switch between an encrypted chat and a Bluesky DM, and the shared composer at
/// the bottom. The first message creates the conversation of the selected kind and the screen
/// hands over to it. When the selected kind already has a conversation with this person, the
/// screen hands over to that one, carrying any typed text as its draft.
struct DirectChatDraftView: View {
  @Environment(AppState.self) private var appState
  @Environment(SceneNavigationContext.self) private var sceneContext
  @Environment(\.catbirdTheme) private var theme
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  let recipientDID: String
  /// Replaces this screen with the conversation once it exists.
  let onOpenConversation: (ChatConversationKind, String) -> Void
  /// Fixtures pass canned services; the app uses `DirectChatDraftServices.live`.
  var services: DirectChatDraftServices?
  /// Fixtures pass the person directly instead of fetching the profile.
  var fixtureRecipient: NewConversationRecipient?

  @State private var model: DirectChatDraftModel?
  @State private var recipient: NewConversationRecipient?
  @State private var showingIntroduction = false
  @State private var showingChatSettingsPointer = false
  @State private var showingChatSettings = false
  @State private var notEligibleMessage: String?

  private let logger = Logger(subsystem: "blue.catbird", category: "DirectChatDraft")

  private var title: String {
    if let displayName = recipient?.displayName, !displayName.isEmpty { return displayName }
    if let handle = recipient?.handle, !handle.isEmpty { return "@\(handle)" }
    return String(localized: "New Message", comment: "Navigation title when picking a contact for a new message")
  }

  var body: some View {
    content
      .navigationTitle(title)
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .principal) {
          ChatConversationHeader(
            title: title,
            isEncrypted: model?.selectedKind == .encrypted,
            onTap: openProfile
          ) {
            CatbirdAvatar(
              url: recipient?.avatarURL,
              displayName: recipient?.displayName,
              handle: recipient?.handle,
              size: ChatConversationHeaderMetrics.avatarSize,
              did: recipientDID
            )
          }
        }
      }
      .chatConversationHeaderOverhang(onTap: openProfile)
      .sheet(isPresented: $showingIntroduction) {
        MLSIntroSheet(
            onContinue: { respondToIntroduction(session: $0) },
            onNotNow: { respondToIntroduction(session: nil) }
        )
        .presentationDetents([.large])
      }
      .sheet(isPresented: $showingChatSettings) {
        ChatSettingsView()
          .applyAppStateEnvironment(appState)
      }
      .alert("Encrypted Chat Is Off", isPresented: $showingChatSettingsPointer) {
        Button("Open Chat Settings") { showingChatSettings = true }
        Button("Cancel", role: .cancel) {}
      } message: {
        Text("Turn on encrypted chat in Settings > Messages to start an encrypted chat.")
      }
      .alert(
        Text("Encrypted Chat Unavailable", comment: "Alert title when account is not eligible for encrypted chat"),
        isPresented: Binding(get: { notEligibleMessage != nil }, set: { if !$0 { notEligibleMessage = nil } })
      ) {
        Button("OK", role: .cancel) {}
      } message: {
        Text(verbatim: notEligibleMessage ?? "")
      }
      .task(id: "\(appState.userDID):\(recipientDID)") {
        await start()
      }
      .onChange(of: appState.isMLSRuntimeAllowed) { _, _ in
        Task { await model?.refreshReadiness() }
      }
      .onChange(of: model?.handover) { _, handover in
        guard let handover else { return }
        onOpenConversation(handover.kind, handover.conversationID)
      }
      .onChange(of: draftSnapshot) { _, snapshot in
        saveDraft(snapshot)
      }
  }

  @ViewBuilder
  private var content: some View {
    if let model {
      ScrollView {
        VStack(spacing: Space.lg) {
          profileHeader
          DirectChatKindSwitch(
            selected: model.selectedKind,
            encryptedOption: model.encryptedOption,
            isLocked: model.isSending,
            onSelect: { kind in select(kind, in: model) }
          )
          kindExplanation(model)
          notices(model)
        }
        .padding(.horizontal, Space.xl)
        .padding(.top, Space.x3l)
        .frame(maxWidth: .infinity)
      }
      .scrollDismissesKeyboard(.interactively)
      .safeAreaInset(edge: .bottom) {
        DirectChatDraftComposer(
          text: Binding(get: { model.text }, set: { model.text = $0 }),
          kind: model.selectedKind,
          isSendBlocked: model.isSendBlocked,
            mentionSource: mentionSource(for: model.selectedKind),
            mentionRefreshToken: recipient?.handle,
          onSend: { message in Task { await model.send(message) } }
        )
        .frame(maxWidth: .infinity)
      }
    } else {
      Color.clear
    }
  }

  // MARK: - Header

  private var profileHeader: some View {
    Button(action: openProfile) {
      VStack(spacing: Space.sm) {
        CatbirdAvatar(
          url: recipient?.avatarURL,
          displayName: recipient?.displayName,
          handle: recipient?.handle,
          size: AvatarSize.xl,
          did: recipientDID
        )
        if let displayName = recipient?.displayName, !displayName.isEmpty {
          Text(verbatim: displayName)
            .appFont(AppTextRole.title3.weight(.semibold))
            .foregroundStyle(theme.text(.primary))
        }
        if let handle = recipient?.handle, !handle.isEmpty {
          Text(verbatim: "@\(handle)")
            .appFont(AppTextRole.subheadline)
            .foregroundStyle(theme.text(.secondary))
        }
      }
      .frame(maxWidth: .infinity)
    }
    .buttonStyle(.plain)
    .accessibilityHint(Text("Opens their profile", comment: "Accessibility hint on the recipient header of a new encrypted chat"))
    .accessibilityIdentifier("directChatDraft.profile")
  }

  private func kindExplanation(_ model: DirectChatDraftModel) -> some View {
    Label {
      Text(explanation(for: model.selectedKind))
    } icon: {
      Image(systemName: model.selectedKind.optionSystemImage)
    }
    .appFont(AppTextRole.footnote)
    .foregroundStyle(theme.text(.secondary))
    .multilineTextAlignment(.center)
    .accessibilityIdentifier("directChatDraft.explanation")
  }

  private func explanation(for kind: ChatConversationKind) -> String {
    switch kind {
    case .encrypted:
      String(
        localized: "Messages are end-to-end encrypted. Your first message is sent as a chat request.",
        comment: "Explanation under the recipient's profile in a new encrypted chat")
    case .bluesky:
      String(
        localized: "A direct message on Bluesky. It can’t become an encrypted chat later.",
        comment: "Explanation under the recipient's profile in a new Bluesky DM")
    }
  }

  @ViewBuilder
  private func notices(_ model: DirectChatDraftModel) -> some View {
    if case .unavailable(let reason) = model.encryptedOption {
      noticeCard(reason, isError: false) {
        if case .unknown = model.capability {
          Button("Try again") {
            Task { await model.retryCapability() }
          }
          .buttonStyle(.catbird(.quiet, size: .sm))
          .accessibilityIdentifier("directChatDraft.retry")
        }
      }
    }
    if let errorMessage = model.errorMessage {
      noticeCard(errorMessage, isError: model.waitingConversationID == nil) {
        if let waiting = model.waitingConversationID {
          Button("Open Chat") { onOpenConversation(.encrypted, waiting) }
            .buttonStyle(.catbird(.quiet, size: .sm))
        }
      }
    }
  }

  private func noticeCard<Actions: View>(
    _ text: String,
    isError: Bool,
    @ViewBuilder actions: () -> Actions
  ) -> some View {
    VStack(spacing: Space.sm) {
      Text(verbatim: text)
        .appFont(AppTextRole.footnote)
        .foregroundStyle(isError ? theme.semantic(.danger) : theme.text(.secondary))
        .multilineTextAlignment(.center)
      actions()
    }
    .padding(Space.md)
    .frame(maxWidth: .infinity)
    .catbirdCard(isError ? .notice(.danger) : .embed)
    .accessibilityIdentifier("directChatDraft.notice")
  }

    private func mentionSource(for kind: ChatConversationKind) -> ChatMentionSource {
      let selfDID = appState.userDID
      let localCandidate = recipient.flatMap { rec in
        ChatMentionCandidate.validated(
          did: rec.did,
          handle: rec.handle,
          displayName: rec.displayName,
          avatarURL: rec.avatarURL,
          isLocalMember: true
        )
      }
      let localList: [ChatMentionCandidate] = localCandidate.map { [$0] } ?? []

      switch kind {
      case .encrypted:
        return .encryptedLocalOnly(
          currentUserDID: selfDID,
          members: { localList }
        )
      case .bluesky:
        let manager = appState.chatManager
        return .bluesky(
          currentUserDID: selfDID,
          localMembers: { localList },
          remoteSearch: { [weak manager] query in
            guard let manager else { return [] }
            return await manager.searchMentionCandidates(query: query, currentUserDID: selfDID)
          },
          onDidSelectCandidate: { [weak manager] candidate in
            manager?.cacheMentionResolution(handle: candidate.handle, didString: candidate.did)
          }
        )
      }
    }

  // MARK: - Actions

  private func select(_ kind: ChatConversationKind, in model: DirectChatDraftModel) {
    let action = Motion.withAnimation(Motion.instant, reduceMotion: reduceMotion) {
      model.select(kind)
    }
    switch action {
    case .none: break
    case .presentIntroduction: showingIntroduction = true
    case .presentChatSettingsPointer: showingChatSettingsPointer = true
    case .presentAccountNotEligible(let message): notEligibleMessage = message
    }
  }

  private func openProfile() {
    sceneContext.navigationManager.navigate(to: .profile(recipientDID), in: AppNavigationManager.chatTabIndex)
  }

  /// Continue turns encrypted chat on and, once ready, selects it, since that is what was
  /// tapped. Not now records the opt-out. Neither sends anything.
    private func respondToIntroduction(session: WebAuthenticationSession?) {
    showingIntroduction = false
    let accountDID = appState.userDID
    Task { @MainActor in
      guard appState.userDID == accountDID else { return }
      do {
          if let session {
            try await appState.optInToMLSChat(using: session)
        } else {
          try await appState.optOutOfMLSChat()
        }
      } catch {
        logger.error("Encrypted chat preference change from the new chat screen failed")
      }
      guard appState.userDID == accountDID, let model else { return }
      await model.refreshReadiness()
        if session != nil, model.encryptedOption == .available {
        _ = model.select(.encrypted)
      }
    }
  }

  // MARK: - Loading

  @MainActor
  private func start() async {
    let accountDID = appState.userDID
    let draft = MLSDirectComposeDraftStore.open(accountDID: accountDID, recipientDID: recipientDID)
    if let fixtureRecipient {
      recipient = fixtureRecipient
    } else if let handle = draft.recipientHandle {
      recipient = NewConversationRecipient(
        did: recipientDID, handle: handle, displayName: draft.recipientDisplayName,
        avatarURL: draft.recipientAvatarURL)
    }
    let model = DirectChatDraftModel(
      text: draft.submitted ? "" : draft.text,
      // That store holds only text written under Encrypted.
      textKind: .encrypted,
      services: services ?? .live(appState: appState, recipientDID: recipientDID))
    self.model = model
    async let profile: Void = fixtureRecipient == nil ? loadRecipient() : ()
    async let load: Void = model.load()
    _ = await (profile, load)
  }

  /// Fetches the person's profile so the screen never shows a bare DID.
  @MainActor
  private func loadRecipient() async {
    let accountDID = appState.userDID
    guard let client = appState.atProtoClient,
          let actor = try? ATIdentifier(string: recipientDID) else { return }
    let response = try? await client.app.bsky.actor.getProfile(
      input: AppBskyActorGetProfile.Parameters(actor: actor))
    guard let profile = response?.1, !Task.isCancelled, appState.userDID == accountDID else { return }
    let loaded = NewConversationRecipient(profile: profile)
    recipient = loaded
    MLSDirectDraftRoute.rememberRecipient(loaded, accountDID: accountDID)
  }

  // MARK: - Draft

  private struct DraftSnapshot: Equatable {
    let text: String
    let kind: ChatConversationKind?
  }

  private var draftSnapshot: DraftSnapshot {
    DraftSnapshot(text: model?.text ?? "", kind: model?.selectedKind)
  }

  /// Keeps encrypted text in the in-memory draft store, so it survives leaving the screen.
  /// Bluesky DM text is not kept there: that store's text is shown as an encrypted invitation
  /// note elsewhere.
  @MainActor
  private func saveDraft(_ snapshot: DraftSnapshot) {
    // A transient default (the capability check still running) is not a choice; saving
    // under it would wipe the stored encrypted text.
    guard let model, !model.isSending, model.handover == nil, model.isSelectionSettled else { return }
    var draft = MLSDirectComposeDraftStore.open(accountDID: appState.userDID, recipientDID: recipientDID)
    guard !draft.submitted else { return }
    let text = snapshot.kind == .encrypted ? snapshot.text : ""
    guard draft.text != text else { return }
    draft.text = text
    MLSDirectComposeDraftStore.save(draft)
  }
}
#endif
