import CatbirdMLSCore
import OSLog
import SwiftUI
import Petrel

/// Conversation settings sheet: hero header, quick glass actions, member
/// administration (rename, add/remove, join links, join requests) for owned
/// groups, and the leave/lock flows.
struct ConversationManagementView: View {
  @Environment(AppState.self) private var appState
  @Environment(SceneNavigationContext.self) private var sceneContext
  @Environment(\.catbirdTheme) private var theme
  @Environment(\.dismiss) private var dismiss

  /// Presentation snapshot; the body reads the live copy from ChatManager so
  /// admin mutations (rename, membership) refresh in place.
  let conversation: ChatBskyConvoDefs.ConvoView

  @State private var isProcessing = false
  @State private var errorMessage: String?
  @State private var showingLeaveAlert = false
  @State private var showingOwnerLeaveAlert = false
  @State private var showingEditNameAlert = false
  @State private var showingLockConfirmation = false
  @State private var showingAddMembers = false
  @State private var showingReportConversation = false
  @State private var showingBlockAlert = false
  @State private var showingUpgradeToEncrypted = false
  @State private var showingStartEncryptedGroup = false
  @State private var completeMembers: [ChatBskyActorDefs.ProfileViewBasic]?
  @State private var memberLoadFailed = false
  @State private var memberRetry = 0
  @State private var savedLink: ChatBskyGroupDefs.JoinLinkView?
  @State private var newLinkRequiresApproval = false
  @State private var newLinkRule = ChatBskyGroupDefs.JoinRule.anyone
  @State private var editedName = ""
  /// The sheet's own stack, so member and profile taps push here whether the
  /// sheet was opened from a conversation or from the conversation list.
  @State private var sheetPath = CatbirdNavigationPath()

  private let logger = Logger(subsystem: "blue.catbird", category: "ConversationManagementView")

  // MARK: - Derived State

  /// Live conversation from the manager's cache, falling back to the snapshot.
  private var convo: ChatBskyConvoDefs.ConvoView {
    appState.chatManager.conversations.first(where: { $0.id == conversation.id }) ?? conversation
  }

  private var groupMetadata: ChatBskyConvoDefs.GroupConvo? {
    convo.groupMetadata
  }

  /// Group owners can't leave until the group is locked (`OwnerCannotLeave`),
  /// so they get the lock-then-leave confirmation instead.
  private var isOwnedGroup: Bool {
    convo.isOwnedGroupConversation(currentUserDID: appState.userDID)
  }

  private var displayTitle: String {
    convo.displayTitle(currentUserDID: appState.userDID)
  }

  private var joinLink: ChatBskyGroupDefs.JoinLinkView? {
    savedLink ?? groupMetadata?.joinLink
  }

  private var joinLinkEnabled: Bool {
    guard let joinLink else { return false }
    return joinLink.enabledStatus.rawValue
      == ChatBskyGroupDefs.LinkEnabledStatus.enabled.rawValue
  }

  /// Same URL shape the join-link message embed uses for copying.
  private var inviteURL: URL? {
    guard let joinLink, joinLinkEnabled else { return nil }
    return URL(string: "https://bsky.app/chat/\(joinLink.code)")
  }

  private var atMemberLimit: Bool {
    guard let groupMetadata else { return false }
    return groupMetadata.memberCount >= groupMetadata.memberLimit
  }

  private var visibleMembers: [ChatBskyActorDefs.ProfileViewBasic] {
    completeMembers ?? convo.members
  }

  private var memberIDs: [String] {
    visibleMembers.map { $0.did.didString() }
  }

  private var needsMemberList: Bool {
    guard let groupMetadata else { return false }
    return groupMetadata.memberCount > visibleMembers.count
  }

  /// The inbox only embeds a sample of group members. Never start an
  /// encrypted upgrade with a partial set of invitees.
  private var upgradeConversation: ChatBskyConvoDefs.ConvoView {
    guard let completeMembers else { return convo }
    return .init(
      id: convo.id, rev: convo.rev, members: completeMembers, lastMessage: convo.lastMessage,
      lastReaction: convo.lastReaction, muted: convo.muted, status: convo.status,
      unreadCount: convo.unreadCount, kind: convo.kind, extraFields: convo.extraFields
    )
  }

  private func loadMembers() async {
    completeMembers = nil
    memberLoadFailed = false
    guard needsMemberList else { return }
    do {
      let members = try await appState.chatManager.conversationMembers(convoId: convo.id)
      try Task.checkCancellation()
      completeMembers = members
      memberLoadFailed = needsMemberList
    } catch is CancellationError {
    } catch {
      guard !Task.isCancelled else { return }
      memberLoadFailed = true
    }
  }

  /// The other person in a 1:1 conversation, when their account still exists.
  private var directMember: ChatBskyActorDefs.ProfileViewBasic? {
    guard !convo.isGroupConversation,
          let member = convo.directDisplayMember(currentUserDID: appState.userDID),
          !member.isDeletedBlueskyChatAccount else { return nil }
    return member
  }

  var body: some View {
    NavigationStack(path: $sheetPath) {
      List {
        headerAndSearchSections
        encryptedUpgradeSection
        if convo.isGroupConversation {
          membersSection
        }
        if let directMember,
           !convo.moderationBlockState(currentUserDID: appState.userDID).isBlocked {
          Section {
            Button(role: .destructive) {
              showingBlockAlert = true
            } label: {
              Label {
                Text(
                  "Block @\(directMember.handle.description)",
                  comment: "Button to block the other participant in a direct message (%@ = user handle without @)"
                )
              } icon: {
                Image(systemName: "hand.raised")
              }
              .foregroundStyle(theme.semantic(.danger))
            }
            .disabled(isProcessing)
          }
        }
        if isOwnedGroup {
          groupAdministrationSection
        }
        if !isOwnedGroup {
          Section {
            Button(role: .destructive) {
              showingReportConversation = true
            } label: {
              Label("Report Conversation", systemImage: "exclamationmark.bubble")
                .foregroundStyle(theme.semantic(.danger))
            }
          }
        }
        leaveSection
      }
      .catbirdAnimation(Motion.enter, value: memberIDs)
      .task(id: "\(appState.userDID)/\(convo.id)/\(convo.rev)/\(memberRetry)") {
        await loadMembers()
      }
      .onChange(of: groupMetadata?.joinLink) { _, _ in savedLink = nil }
      .navigationTitle("Conversation Info")
    #if os(iOS)
      .toolbarTitleDisplayMode(.inline)
    #endif
      .toolbar {
        ToolbarItem(placement: .confirmationAction) {
          Button("Done") {
            dismiss()
          }
        }

        ToolbarItem(placement: .primaryAction) {
          if isProcessing {
            ProgressView()
              .scaleEffect(0.8)
          }
        }
      }
      .modifier(
        CatbirdRouteDestinationModifier(
          appState: appState,
          path: $sheetPath,
          selectedTab: .constant(AppNavigationManager.chatTabIndex)
        )
      )
      .sheet(isPresented: $showingAddMembers) {
        AddGroupMembersSheet(convoId: convo.id, existingMemberDIDs: Set(memberIDs))
      }
      .sheet(isPresented: $showingUpgradeToEncrypted) {
        UpgradeBlueskyChatSheet(
          conversation: upgradeConversation,
          currentUserDID: appState.userDID,
          onOpenEncryptedGroup: { createdID in
            dismiss()
            #if os(iOS)
            let navigation = sceneContext.navigationManager
            navigation.updateCurrentTab(AppNavigationManager.chatTabIndex)
            navigation.tabSelection?(AppNavigationManager.chatTabIndex)
            #endif
            sceneContext.navigationManager.targetMLSConversationId = createdID
          }
        )
        .platformAgeProtected(.groupMessaging)
        .applyAppStateEnvironment(appState)
        .environment(sceneContext)
      }
      .sheet(isPresented: $showingStartEncryptedGroup) {
        if let directMember {
          NewConversationView(
            initialGroupPrefill: EncryptedGroupPrefill(
              participants: [
                MLSParticipantViewModel(
                  id: directMember.did.didString(),
                  handle: directMember.handle.description,
                  displayName: directMember.displayName,
                  avatarURL: directMember.finalAvatarURL()
                )
              ]
            )
          )
          .platformAgeProtected(.groupMessaging)
          .applyAppStateEnvironment(appState)
          .environment(sceneContext)
        }
      }
      .sheet(isPresented: $showingReportConversation) {
        ReportConversationView(
          conversation: convo,
          onConversationLeft: {
            dismiss()
          }
        )
      }
      .alert("Leave Conversation?", isPresented: $showingLeaveAlert) {
        Button("Cancel", role: .cancel) { }
        Button("Leave", role: .destructive) {
          leaveConversation()
        }
      } message: {
        Text("The conversation will be removed from your list. Your messages will be deleted for you, but not for the other participants.")
      }
      .alert(
        directMember.map {
          String(
            localized: "Block @\($0.handle.description)?",
            comment: "Alert title confirming blocking a specific user (%@ = user handle without @)"
          )
        } ?? String(
          localized: "Block This Account?",
          comment: "Alert title confirming blocking an account"
        ),
        isPresented: $showingBlockAlert
      ) {
        Button("Cancel", role: .cancel) { }
        Button("Block", role: .destructive) {
          blockDirectMember()
        }
      } message: {
        Text("They won’t be able to message you or interact with your posts, and you won’t see their content.")
      }
      .alert("Lock & Leave Group", isPresented: $showingOwnerLeaveAlert) {
        Button("Cancel", role: .cancel) { }
        Button("Lock & Leave", role: .destructive) {
          lockAndLeaveConversation()
        }
      } message: {
        Text("As the owner, you must lock this group before leaving. Your messages will be deleted for you, but not for the other participants.")
      }
      .alert("Edit Group Name", isPresented: $showingEditNameAlert) {
        TextField("Group name", text: $editedName)
        Button("Cancel", role: .cancel) { }
        Button("Save") {
          renameGroup()
        }
      } message: {
        Text("Everyone in the group will see the new name.")
      }
      .alert("Lock Group", isPresented: $showingLockConfirmation) {
        Button("Cancel", role: .cancel) { }
        Button("Lock", role: .destructive) {
          lockGroup()
        }
      } message: {
        Text("Locking stops all new messages and reactions for every member. You can unlock the group later.")
      }
      .alert("Something Went Wrong", isPresented: errorAlertBinding) {
        Button("OK") {
          errorMessage = nil
        }
      } message: {
        Text(errorMessage ?? "")
      }
    }
  }

  private var errorAlertBinding: Binding<Bool> {
    Binding(
      get: { errorMessage != nil },
      set: { if !$0 { errorMessage = nil } }
    )
  }

  // MARK: - Header

  @ViewBuilder
  private var encryptedUpgradeSection: some View {
    if convo.isGroupConversation {
      Section {
        Button {
          showingUpgradeToEncrypted = true
        } label: {
          Label("Upgrade to Encrypted Group", systemImage: "lock.shield.fill")
        }
        .disabled(needsMemberList)
        .accessibilityIdentifier("chatInfo.upgradeToEncryptedGroup")
      } header: {
        Text("End-to-End Encryption")
      } footer: {
        Text("Starts a new encrypted group with these members. Your existing Bluesky group stays untouched.")
      }
    } else if directMember != nil {
      Section {
        Button {
          showingUpgradeToEncrypted = true
        } label: {
          Label("Upgrade to Encrypted Chat", systemImage: "lock.shield.fill")
        }
        .accessibilityIdentifier("chatInfo.upgradeToEncryptedChat")

        Button {
          showingStartEncryptedGroup = true
        } label: {
          Label("Start Encrypted Group", systemImage: "person.2.fill")
        }
        .accessibilityIdentifier("chatInfo.startEncryptedGroup")
      } header: {
        Text("End-to-End Encryption")
      } footer: {
        Text("Your existing Bluesky DM stays untouched.")
      }
    }
  }

  private var headerSection: some View {
    Section {
      VStack(spacing: Space.xl) {
        ConversationHeroView(conversation: convo, currentUserDID: appState.userDID)
        Group {
          if convo.isGroupConversation {
            Text("A group conversation on Bluesky.")
          } else {
            Text(ChatConversationKind.bluesky.infoDetail)
          }
        }
        .appFont(AppTextRole.footnote)
        .foregroundStyle(.secondary)
        .multilineTextAlignment(.center)
        .accessibilityIdentifier("chatInfo.kind")
        quickActionsRow
      }
      .frame(maxWidth: .infinity)
      .listRowBackground(Color.clear)
      .listRowSeparator(.hidden)
    }
  }

  @ViewBuilder
  private var quickActionsRow: some View {
    if #available(iOS 26.0, macOS 26.0, *) {
      GlassEffectContainer(spacing: Space.xl) {
        quickActionsContent
      }
    } else {
      quickActionsContent
    }
  }

  private var quickActionsContent: some View {
    HStack(alignment: .top, spacing: Space.xl) {
      QuickActionButton(
        title: convo.muted ? "Unmute" : "Mute",
        systemImage: convo.muted ? "bell" : "bell.slash",
        isDisabled: isProcessing
      ) {
        toggleMute()
      }

      QuickActionButton(
        title: "Mark Read",
        systemImage: "envelope.open",
        isDisabled: isProcessing || convo.unreadCount == 0
      ) {
        markAsRead()
      }

      if let directMember {
        QuickActionButton(
          title: "Profile",
          systemImage: "person.crop.circle"
        ) {
          sheetPath.append(NavigationDestination.profile(directMember.did.didString()))
        }
      }

      if isOwnedGroup {
        QuickActionButton(
          title: "Edit Name",
          systemImage: "pencil",
          isDisabled: isProcessing
        ) {
          editedName = groupMetadata?.name ?? displayTitle
          showingEditNameAlert = true
        }
      }
    }
  }

  // MARK: - Members

  private var membersSection: some View {
    Section {
      if isOwnedGroup {
        Button {
          showingAddMembers = true
        } label: {
          Label("Add Members", systemImage: "plus")
        }
        .disabled(isProcessing || atMemberLimit || needsMemberList)
      }

      if memberLoadFailed {
        Button("Retry Loading All Members") { memberRetry += 1 }
      } else if needsMemberList {
        ProgressView("Loading all members…")
      }

      ForEach(visibleMembers, id: \.did) { member in
        memberRow(member)
        .modifier(
          RemovableMemberModifier(
            canRemove: canRemove(member),
            isProcessing: isProcessing,
            memberName: member.chatDisplayName
          ) {
            removeMember(member)
          }
        )
      }
    } header: {
      HStack {
        Text("Members")
        Spacer()
        if let groupMetadata {
          Text(
            "\(groupMetadata.memberCount) of \(groupMetadata.memberLimit)",
            comment: "Group member count out of maximum limit (%1$lld = current members, %2$lld = maximum members)"
          )
          .appFont(AppTextRole.subheadline.monospacedDigits())
          .contentTransition(.numericText())
        }
      }
    } footer: {
      if isOwnedGroup && atMemberLimit {
        Text("This group is at its member limit.")
      }
    }
  }

  @ViewBuilder
  private func memberRow(_ member: ChatBskyActorDefs.ProfileViewBasic) -> some View {
    let isCurrentUser = member.did.didString() == appState.userDID
    if isCurrentUser || member.isDeletedBlueskyChatAccount {
      GroupMemberRow(member: member, isCurrentUser: isCurrentUser)
    } else {
      NavigationLink(value: CatbirdRoute.destination(.profile(member.did.didString()))) {
        GroupMemberRow(member: member, isCurrentUser: false)
      }
    }
  }

  private func canRemove(_ member: ChatBskyActorDefs.ProfileViewBasic) -> Bool {
    guard isOwnedGroup else { return false }
    return member.did.didString() != appState.userDID
  }

  // MARK: - Group Administration

  private var groupAdministrationSection: some View {
    Section {
      NavigationLink {
        GroupJoinRequestsView(convoId: convo.id)
      } label: {
        Label("Join Requests", systemImage: "person.crop.circle.badge.questionmark")
          .badge(groupMetadata?.joinRequestCount ?? 0)
      }

      Toggle(isOn: joinLinkToggleBinding) {
        Label("Invite Link", systemImage: "link")
      }
      .disabled(isProcessing)

      if joinLink == nil || joinLinkEnabled {
        inviteSettings
      }

      if let inviteURL {
        ShareLink(item: inviteURL) {
          Label("Share Invite Link", systemImage: "square.and.arrow.up")
        }

        Button {
          PlatformApplication.copySensitiveToClipboard(inviteURL.absoluteString)
        } label: {
          Label("Copy Invite Link", systemImage: "doc.on.doc")
        }
      }

      if convo.isLockedForSending {
        Button {
          unlockGroup()
        } label: {
          Label("Unlock Group", systemImage: "lock.open")
        }
        .disabled(isProcessing || groupMetadata?.lockStatusModerationOverride == true)
      } else {
        Button {
          showingLockConfirmation = true
        } label: {
          Label("Lock Group", systemImage: "lock")
        }
        .disabled(isProcessing)
      }
    } header: {
      Text("Group Administration")
    } footer: {
      if groupMetadata?.lockStatusModerationOverride == true {
        Text("This group was locked by moderation and can’t be unlocked.")
      } else if joinLinkEnabled && joinLink?.requireApproval == true {
        Text("Review new requests under Join Requests before people can join.")
      }
    }
  }

  @ViewBuilder
  private var inviteSettings: some View {
    let rule = joinLink?.joinRule ?? newLinkRule
    let approval = joinLink?.requireApproval ?? newLinkRequiresApproval
    Picker(
      "Who Can Use the Link",
      selection: Binding(
        get: { rule.rawValue },
        set: { value in
          let next = ChatBskyGroupDefs.JoinRule(rawValue: value)
          if joinLink == nil { newLinkRule = next } else { updateInviteSettings(rule: next) }
        }
      )
    ) {
      Text("Anyone").tag(ChatBskyGroupDefs.JoinRule.anyone.rawValue)
      Text("People I Follow").tag(ChatBskyGroupDefs.JoinRule.followedbyowner.rawValue)
      if rule != .anyone && rule != .followedbyowner {
        Text("Custom").tag(rule.rawValue)
      }
    }
    .disabled(isProcessing)
    .accessibilityIdentifier("chatInfo.inviteRule")
    Toggle(
      "Require My Approval",
      isOn: Binding(
        get: { approval },
        set: { value in
          if joinLink == nil { newLinkRequiresApproval = value } else { updateInviteSettings(approval: value) }
        }
      )
    )
    .disabled(isProcessing)
    .accessibilityIdentifier("chatInfo.inviteApproval")
  }

  private func updateInviteSettings(approval: Bool? = nil, rule: ChatBskyGroupDefs.JoinRule? = nil) {
    let convoId = convo.id
    performAdminAction {
      savedLink = try await appState.chatManager.editJoinLink(
        convoId: convoId, requireApproval: approval, joinRule: rule
      )
    }
  }

  private var joinLinkToggleBinding: Binding<Bool> {
    Binding(
      get: { joinLinkEnabled },
      set: { newValue in
        setJoinLink(enabled: newValue)
      }
    )
  }

  // MARK: - Leave

  private var leaveSection: some View {
    Section {
      Button(role: .destructive) {
        if isOwnedGroup {
          showingOwnerLeaveAlert = true
        } else {
          showingLeaveAlert = true
        }
      } label: {
        Group {
          if isOwnedGroup {
            Label("Lock & Leave Group", systemImage: "rectangle.portrait.and.arrow.right")
          } else {
            Label("Leave Conversation", systemImage: "rectangle.portrait.and.arrow.right")
          }
        }
        .foregroundStyle(theme.semantic(.danger))
      }
      .disabled(isProcessing)
    } footer: {
      if isOwnedGroup {
        Text("As the owner, you must lock this group before leaving. Locking stops all new messages and reactions for every member.")
      } else {
        Text("Leaving this conversation will remove it from your chat list. You won’t receive new messages unless someone starts a new conversation with you.")
      }
    }
  }

  // MARK: - Actions

  /// Runs a mutation with the shared processing flag, surfacing errors inline
  /// (the global chat error alert can't present over this sheet).
  private func performAdminAction(_ operation: @escaping () async throws -> Void) {
    guard !isProcessing else { return }
    isProcessing = true
    Task {
      defer { isProcessing = false }
      do {
        try await operation()
      } catch {
        errorMessage = ChatFailureMessage.text(for: error, context: .chatAction)
      }
    }
  }

  private func toggleMute() {
    let convoId = convo.id
    let muted = convo.muted
    performAdminAction {
      if muted {
        await appState.chatManager.unmuteConversation(convoId: convoId)
      } else {
        await appState.chatManager.muteConversation(convoId: convoId)
      }
      // The mute endpoints update the cached ConvoView; surface failures
      // here because the global chat alert can't present over this sheet.
      if let error = appState.chatManager.errorState {
        appState.chatManager.errorState = nil
        errorMessage = ChatFailureMessage.text(for: error, context: .chatAction)
      }
    }
  }

  private func markAsRead() {
    let convoId = convo.id
    performAdminAction {
      await appState.chatManager.markConversationAsRead(convoId: convoId)
    }
  }

  private func renameGroup() {
    let convoId = convo.id
    let newName = editedName
    performAdminAction {
      try await appState.chatManager.renameGroup(convoId: convoId, name: newName)
    }
  }

  private func removeMember(_ member: ChatBskyActorDefs.ProfileViewBasic) {
    let convoId = convo.id
    let memberDID = member.did.didString()
    performAdminAction {
      try await appState.chatManager.removeGroupMember(convoId: convoId, memberDID: memberDID)
    }
  }

  private func setJoinLink(enabled: Bool) {
    let convoId = convo.id
    performAdminAction {
      if enabled {
        savedLink = try await appState.chatManager.enableJoinLink(
          convoId: convoId, requireApproval: newLinkRequiresApproval, joinRule: newLinkRule
        )
      } else {
        try await appState.chatManager.disableJoinLink(convoId: convoId)
        savedLink = nil
      }
    }
  }

  private func lockGroup() {
    let convoId = convo.id
    performAdminAction {
      if await appState.chatManager.lockConversation(convoId: convoId) == .failure {
        appState.chatManager.errorState = nil
        throw GroupAdminError.underlying(
          NSError(
            domain: "ChatManager", code: 500,
            userInfo: [
              NSLocalizedDescriptionKey: String(
                localized: "Couldn’t lock this group. Please try again.",
                comment: "Error when locking a Bluesky group conversation fails"
              )
            ]))
      }
    }
  }

  private func unlockGroup() {
    let convoId = convo.id
    performAdminAction {
      try await appState.chatManager.unlockConversation(convoId: convoId)
    }
  }

  private func leaveConversation() {
    Task {
      isProcessing = true
      let result = await appState.chatManager.leaveConversation(convoId: conversation.id)
      isProcessing = false
      switch result {
      case .success:
        dismiss()
      case .ownerMustLockFirst:
        // Stale role data led us down the plain-leave path; recover by
        // offering the lock-then-leave confirmation directly. Clear the
        // global error so the in-sheet confirmation is the only prompt.
        appState.chatManager.errorState = nil
        showingOwnerLeaveAlert = true
      case .failure:
        // Show the failure in-sheet; the global alert can't present over
        // this sheet, so move the message here instead.
        errorMessage = appState.chatManager.errorState.map { ChatFailureMessage.text(for: $0, context: .chatAction) }
          ?? String(
            localized: "Couldn’t leave this conversation. Please try again.",
            comment: "Error when leaving a Bluesky conversation fails"
          )
        appState.chatManager.errorState = nil
      }
    }
  }

  private func blockDirectMember() {
    guard let member = directMember else { return }
    let did = member.did.didString()
    let handle = member.handle.description
    let convoId = convo.id
    Task {
      isProcessing = true
      defer { isProcessing = false }
      do {
        _ = try await appState.block(did: did)
        appState.toastManager.show(
          ToastItem(
            message: String(
              localized: "Blocked @\(handle)",
              comment: "Toast confirmation after blocking a user (%@ = user handle without @)"
            ),
            icon: "hand.raised.fill"
          )
        )
        await appState.chatManager.refreshConversation(convoId: convoId)
        appState.chatManager.errorState = nil
      } catch {
        logger.error("Failed to block from conversation info: \(error.localizedDescription)")
        errorMessage = UserFacingError.message(
          for: error,
          action: String(localized: "block this account", comment: "Action phrase when blocking a user fails")
        )
      }
    }
  }

  private func lockAndLeaveConversation() {
    Task {
      isProcessing = true
      let success = await appState.chatManager.lockAndLeaveConversation(convoId: conversation.id)
      isProcessing = false
      if success {
        dismiss()
      } else {
        // Show the failure in-sheet; the global alert can't present over
        // this sheet, so move the message here instead.
        errorMessage = appState.chatManager.errorState.map { ChatFailureMessage.text(for: $0, context: .chatAction) }
          ?? String(
            localized: "Couldn’t lock and leave this group. Please try again.",
            comment: "Error when locking and leaving an owned Bluesky group fails"
          )
        appState.chatManager.errorState = nil
      }
    }
  }
}

// MARK: - Hero Header

/// Avatar cluster (or single avatar), title, and context line for the sheet header.
private struct ConversationHeroView: View {
  let conversation: ChatBskyConvoDefs.ConvoView
  let currentUserDID: String

  private var otherMembers: [ChatBskyActorDefs.ProfileViewBasic] {
    conversation.displayMembersExcludingCurrentUser(currentUserDID: currentUserDID)
  }

  private var avatarParticipants: [MLSParticipantViewModel] {
    otherMembers.map { member in
      MLSParticipantViewModel(
        id: member.did.didString(),
        handle: member.handle.description,
        displayName: member.displayName,
        avatarURL: member.finalAvatarURL()
      )
    }
  }

  var body: some View {
    VStack(spacing: Space.sm) {
      avatarView

      VStack(spacing: Space.xs) {
        HStack(spacing: Space.sm) {
          Text(conversation.displayTitle(currentUserDID: currentUserDID))
            .appFont(AppTextRole.title2)
            .fontWeight(.semibold)
            .multilineTextAlignment(.center)

          if conversation.isLockedForSending {
            Image(systemName: "lock.fill")
              .appFont(AppTextRole.subheadline)
              .foregroundStyle(.secondary)
              .accessibilityLabel("Locked group")
          }
        }

        if let contextLine {
          Text(verbatim: contextLine)
            .appFont(AppTextRole.subheadline)
            .foregroundStyle(.secondary)
        }
      }
    }
    .padding(.top, Space.sm)
  }

  @ViewBuilder
  private var avatarView: some View {
    if conversation.isGroupConversation {
      MLSGroupAvatarView(participants: avatarParticipants, size: 96)
    } else {
      ChatProfileAvatarView(
        profile: conversation.directDisplayMember(currentUserDID: currentUserDID),
        size: 96
      )
    }
  }

  private var contextLine: String? {
    if let group = conversation.groupMetadata {
      let created = group.createdAt.date.formatted(date: .abbreviated, time: .omitted)
      return String(localized: "Created \(created)", comment: "Group creation date subtitle (%@ = formatted date)")
    }

    if conversation.isGroupConversation {
      return conversation.displaySubtitle(currentUserDID: currentUserDID)
    }

    guard let member = conversation.directDisplayMember(currentUserDID: currentUserDID),
          !member.isDeletedBlueskyChatAccount else {
      return nil
    }
    return "@\(member.handle.description)"
  }
}

// MARK: - Quick Actions

/// Circular glass action button with a caption, iMessage-details style.
private struct QuickActionButton: View {
  let title: LocalizedStringKey
  let systemImage: String
  var tint: Color = .accentColor
  var isDisabled: Bool = false
  let action: () -> Void

  var body: some View {
    Button(action: action) {
      VStack(spacing: Space.sm) {
        glyphCircle
        Text(title)
          .appFont(AppTextRole.caption)
          .foregroundStyle(isDisabled ? AnyShapeStyle(.secondary) : AnyShapeStyle(.primary))
          .multilineTextAlignment(.center)
          .fixedSize(horizontal: false, vertical: true)
      }
    }
    .buttonStyle(.plain)
    .disabled(isDisabled)
    .accessibilityLabel(Text(title))
  }

  @ViewBuilder
  private var glyphCircle: some View {
    let glyph = Image(systemName: systemImage)
      .catbirdSymbol(.row, weight: .medium)
      .foregroundStyle(isDisabled ? AnyShapeStyle(.secondary) : AnyShapeStyle(tint))
      .frame(width: 56, height: 56)
      .contentShape(Circle())

    if #available(iOS 26.0, macOS 26.0, *) {
      glyph.catbirdGlass(.regular, in: Circle(), interactive: true)
    } else {
      glyph.background(Circle().fill(tint.opacity(0.12)))
    }
  }
}

// MARK: - Member Row

private struct GroupMemberRow: View {
  let member: ChatBskyActorDefs.ProfileViewBasic
  let isCurrentUser: Bool

  private var groupMemberInfo: ChatBskyActorDefs.GroupConvoMember? {
    guard case .chatBskyActorDefsGroupConvoMember(let info) = member.kind else { return nil }
    return info
  }

  private var isOwner: Bool {
    groupMemberInfo?.role.rawValue == ChatBskyActorDefs.MemberRole.owner.rawValue
  }

  var body: some View {
    HStack(spacing: Space.md) {
      ChatProfileAvatarView(profile: member, size: 40)

      VStack(alignment: .leading, spacing: Space.hairline) {
        Group {
          if isCurrentUser {
            Text("You", comment: "Label for the current user in the group member list")
          } else {
            Text(member.chatDisplayName)
          }
        }
        .appFont(AppTextRole.body)
        .fontWeight(.medium)
        .lineLimit(1)

        Text(verbatim: subtitle)
          .appFont(AppTextRole.caption)
          .foregroundStyle(.secondary)
          .lineLimit(1)
      }

      Spacer()

      if isOwner {
        CatbirdBadge("Owner", tone: .accent)
      }

      if member.chatDisabled == true {
        CatbirdBadge("Chat Disabled", tone: .danger)
      }
    }
  }

  private var subtitle: String {
    if let addedBy = groupMemberInfo?.addedBy, !isOwner {
      return String(
        localized: "@\(member.handle.description) · Added by \(addedBy.chatDisplayName)",
        comment: "Group member row subtitle showing handle and inviter (%1$@ = handle without @, %2$@ = inviter display name)"
      )
    }
    return "@\(member.handle.description)"
  }
}

/// Owner-only removal affordances (swipe + context menu) with confirmation.
private struct RemovableMemberModifier: ViewModifier {
  let canRemove: Bool
  let isProcessing: Bool
  let memberName: String
  let onRemove: () -> Void

  @State private var showingRemoveConfirmation = false

  func body(content: Content) -> some View {
    if canRemove {
      content
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
          Button(role: .destructive) {
            showingRemoveConfirmation = true
          } label: {
            Label("Remove", systemImage: "person.badge.minus")
          }
          .disabled(isProcessing)
        }
        .contextMenu {
          Button(role: .destructive) {
            showingRemoveConfirmation = true
          } label: {
            Label("Remove from Group", systemImage: "person.badge.minus")
          }
          .disabled(isProcessing)
        }
        .alert("Remove \(memberName)?", isPresented: $showingRemoveConfirmation) {
          Button("Cancel", role: .cancel) { }
          Button("Remove", role: .destructive) {
            onRemove()
          }
        } message: {
          Text("They will no longer be able to see or send messages in this group.")
        }
    } else {
      content
    }
  }
}

/// View for accepting conversation invitations
struct ConversationInvitationView: View {
  @Environment(AppState.self) private var appState
  @Environment(\.dismiss) private var dismiss
  
  let conversation: ChatBskyConvoDefs.ConvoView
  
  @State private var isAccepting = false
  @State private var isDeclining = false
  @State private var errorMessage: String?
  
  private var otherMembers: [ChatBskyActorDefs.ProfileViewBasic] {
    conversation.members.filter { $0.did.didString() != appState.userDID }
  }
  
  var body: some View {
    VStack(spacing: Space.xxl) {
      // Header
      VStack(spacing: Space.md) {
        Image(systemName: "message.circle")
          .appFont(size: 64)
          .foregroundColor(Color.accentColor)
        
        Text("New Conversation")
          .appFont(AppTextRole.title2)
          .fontWeight(.semibold)
        
        if otherMembers.count == 1 {
          if let handle = otherMembers.first?.handle.description {
            Text(
              "@\(handle) wants to start a conversation with you",
              comment: "Invitation detail header when one user invites you (%@ = sender handle without @)"
            )
            .multilineTextAlignment(.center)
            .foregroundColor(.secondary)
          } else {
            Text(
              "Someone wants to start a conversation with you",
              comment: "Fallback invitation detail header when sender handle is unavailable"
            )
            .multilineTextAlignment(.center)
            .foregroundColor(.secondary)
          }
        } else {
          Text(
            "\(otherMembers.count) people want to start a group conversation with you",
            comment: "Invitation detail header for a group chat (%lld = participant count)"
          )
          .multilineTextAlignment(.center)
          .foregroundColor(.secondary)
        }
      }
      
      // Members preview
      VStack(alignment: .leading, spacing: Space.md) {
        Text("Participants")
          .appFont(AppTextRole.headline)
        
        ForEach(otherMembers.prefix(3), id: \.did) { member in
          HStack {
            ChatProfileAvatarView(profile: member, size: 40)
            
            VStack(alignment: .leading, spacing: Space.hairline) {
              Group {
                if let displayName = member.displayName {
                  Text(verbatim: displayName)
                } else {
                  Text("Unknown", comment: "Fallback participant name when display name is missing")
                }
              }
              .appFont(AppTextRole.body)
              .fontWeight(.medium)
              Text(verbatim: "@\(member.handle.description)")
                .appFont(AppTextRole.caption)
                .foregroundColor(.secondary)
            }
            
            Spacer()
          }
        }
        
        if otherMembers.count > 3 {
          Text(
            "and \(otherMembers.count - 3) more",
            comment: "Overflow count of additional participants in invitation preview (%lld = additional participant count)"
          )
          .appFont(AppTextRole.caption)
          .foregroundColor(.secondary)
        }
      }
      .padding()
      .background(Color.gray.opacity(0.1))
      .catbirdClip(.md)
      
      Spacer()
      
      // Action buttons
      VStack(spacing: Space.md) {
        Button {
          acceptInvitation()
        } label: {
          Text("Accept")
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(.catbird(.primary, fullWidth: true, isLoading: isAccepting))
        .disabled(isAccepting || isDeclining)
        
        Button {
          declineInvitation()
        } label: {
          Text("Decline")
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(.catbird(.tonal, fullWidth: true, isLoading: isDeclining))
        .disabled(isAccepting || isDeclining)
      }
    }
    .padding()
    .alert("Error", isPresented: .constant(errorMessage != nil)) {
      Button("OK") {
        errorMessage = nil
      }
    } message: {
      if let errorMessage {
        Text(errorMessage)
      } else {
        Text("An unknown error occurred")
      }
    }
  }
  
  private func acceptInvitation() {
    Task {
      isAccepting = true
      let success = await appState.chatManager.acceptConversation(convoId: conversation.id)
      await MainActor.run {
        isAccepting = false
        if success {
          dismiss()
        } else {
          errorMessage = String(
            localized: "Failed to accept conversation invitation",
            comment: "Error message when accepting a conversation invitation fails"
          )
        }
      }
    }
  }
  
  private func declineInvitation() {
    Task {
      isDeclining = true
      await appState.chatManager.leaveConversation(convoId: conversation.id)
      await MainActor.run {
        isDeclining = false
        dismiss()
      }
    }
  }
}

#if DEBUG
#Preview {
  AsyncPreviewContent { appState in
    // Mock conversation for preview
      let mockConversation = ChatBskyConvoDefs.ConvoView(
        id: "mock-convo-id",
        rev: "1",
        members: [],
        lastMessage: nil,
        lastReaction: nil,
        muted: false,
        status: .accepted,
        unreadCount: 5,
        kind: nil
      )
  
      ConversationManagementView(conversation: mockConversation)
        .environment(AppStateManager.shared)
  }
}
#endif
