//
//  MacOSMLSConversationView.swift
//  Catbird
//
//  Spaces-only clean-slate macOS MLS conversation view backed by MLSClientCoordinator.
//

#if os(macOS)
import CatbirdMLSCore
import OSLog
import Petrel
import SwiftUI
import UniformTypeIdentifiers

private struct MacOSModerationTarget: Identifiable {
  let id = UUID()
  let did: String
  let handle: String?
  let displayName: String?
  let messageId: String?
}

struct MacOSMLSConversationView: View {
  let conversationId: String
  @Binding var pendingInspectorConvoId: String?

  init(
    conversationId: String,
    pendingInspectorConvoId: Binding<String?> = .constant(nil)
  ) {
    self.conversationId = conversationId
    self._pendingInspectorConvoId = pendingInspectorConvoId
  }

  var body: some View {
    MLSRequestConversationGate(conversationID: conversationId) {
      MacOSMLSOrdinaryConversationView(
        conversationId: conversationId,
        pendingInspectorConvoId: $pendingInspectorConvoId
      )
    }
  }
}

struct MacOSMLSOrdinaryConversationView: View {
  @Environment(AppState.self) private var appState
  @Environment(SceneNavigationContext.self) private var sceneContext
  @Environment(\.scenePhase) private var scenePhase
  @Environment(\.catbirdTheme) private var theme

  let conversationId: String
  @Binding var pendingInspectorConvoId: String?

  @State private var dataSource: MLSConversationDataSource?

  init(
    conversationId: String,
    pendingInspectorConvoId: Binding<String?> = .constant(nil)
  ) {
    self.conversationId = conversationId
    self._pendingInspectorConvoId = pendingInspectorConvoId
  }
  @State private var showingEmojiPicker = false
  @State private var emojiPickerMessageID: String?
  @State private var showingGroupInfo = false
  @State private var showingLabyrinthSettings = false
  @State private var showingChatCheckup = false
  @State private var showingLeaveConfirmation = false
  @State private var groupTitle: String = String(
    localized: "Encrypted Chat",
    comment: "Fallback navigation title for an unnamed encrypted chat"
  )
  @State private var groupDescription: String = ""
  @State private var memberDIDs: [String] = []
  @State private var spaceURI: String?
  @State private var isMuted = false
  @State private var isInviteLinkAdmin = false
  @State private var inviteLinks: [InviteLinkInfo] = []
  @State private var joinRequests: [JoinRequestInfo] = []
  @State private var isSavingDetails = false
  @State private var didSaveDetails = false
  @State private var detailsError: String?
  @State private var reportTarget: MacOSModerationTarget?
  @State private var blockTarget: MacOSModerationTarget?
  @State private var memberToRemove: MLSParticipantViewModel?
  @State private var pendingCreationStatus: PendingGroupCreationStatus?
  @State private var isMutatingPendingCreation = false
  @State private var editSession = MLSMessageEditSession()
  @State private var deleteForMeMessageID: String?
  @State private var imageSender: MLSImageSender?
  @State private var voiceSender = MLSVoiceSender()
  @State private var showingAttachmentMenu = false
  @State private var showingImageImporter = false
  @State private var showingGifPicker = false
  @State private var showingPostPicker = false
  @State private var attachmentError: String?

  private let logger = Logger(subsystem: "blue.catbird", category: "MacOSMLSConvo")

  private var chatNavigationPath: Binding<NavigationPath> {
    sceneContext.navigationManager.pathBinding(for: AppNavigationManager.chatTabIndex)
  }

  private var nonSelfParticipants: [MLSParticipantViewModel] {
    participants(from: dataSource?.participantDIDs ?? [])
  }

  /// The people the title counts: the current member roster once it has loaded, so a
  /// one-on-one chat names the other person before they reply and someone who left is not
  /// counted, and the people seen in loaded messages before then.
  private var titleParticipants: [MLSParticipantViewModel] {
    participants(from: memberDIDs.isEmpty ? (dataSource?.participantDIDs ?? []) : memberDIDs)
  }

  private func participants(from rawDIDs: [String]) -> [MLSParticipantViewModel] {
    var seen = Set<String>()
    var result: [MLSParticipantViewModel] = []
    for raw in rawDIDs {
      let root = MLSCredentialBinding.credentialRootDID(raw)
      let did = root.isEmpty ? raw : root
      guard !did.isEmpty,
            !MLSCredentialBinding.isSameAccount(did, as: appState.userDID),
            seen.insert(did).inserted else {
        continue
      }
      let profile = dataSource?.enrichedProfilesSnapshot[MLSProfileEnricher.canonicalDID(did)]
      result.append(
        MLSParticipantViewModel(
          id: did,
          handle: profile?.handle ?? did,
          displayName: profile?.displayName,
          avatarURL: profile?.avatarURL
        )
      )
    }
    return result
  }

  private var isGroup: Bool {
    nonSelfParticipants.count > 1 || isInviteLinkAdmin
  }

  private var showsComposer: Bool {
    guard let dataSource,
          dataSource.hasResolvedConsent,
          !dataSource.isPendingRequest,
          !dataSource.isRemovedFromGroup
    else {
      return false
    }
    return !SendBlockedNotice.hidesComposer(
      for: dataSource.conversationRecoveryState,
      leave: dataSource.leavePresentation
    )
  }

  private var isComposerDisabled: Bool {
    guard let dataSource else { return true }
    return dataSource.isSendBlockedByRecovery
      || dataSource.isWaitingForGroupMembers
      || voiceSender.isUploading
      || (imageSender?.isUploading == true)
  }

  private var isUploadingAttachment: Bool {
    (imageSender?.isUploading == true) || voiceSender.isUploading
  }

  /// Title shown in the window and toolbar. A chat with one other person shows that
  /// person's current profile name, so a rename on Bluesky shows up here; `groupTitle`
  /// stays the stored title that the rename field edits.
  private var displayTitle: String {
    let unnamedTitle = String(
      localized: "Encrypted Chat",
      comment: "Fallback navigation title for an unnamed encrypted chat"
    )
    let storedTitle = groupTitle == unnamedTitle ? nil : groupTitle
    return MLSConversationDisplayTitle.resolve(
      storedTitle: storedTitle,
      participants: titleParticipants,
      currentUserDID: appState.userDID
    ) ?? groupTitle
  }

  var body: some View {
    Group {
      if let eligibility = appState.spacesEligibility, !eligibility.eligible {
        MLSSpacesRequiredGateView(
          eligibility: eligibility,
          onReauthorizeScopes: { present in
            await appState.reauthorizeSpacesForMLS(present: present)
          },
          onRefreshCheck: {
            try? await appState.initializeMLS()
          }
        )
      } else if !MLSConversationIdentityBoundary.isCanonicalStableID(conversationId) {
        ContentUnavailableView("Conversation unavailable", systemImage: "lock.slash")
      } else if let dataSource {
        ChatListView(
          dataSource: dataSource,
          navigationPath: chatNavigationPath,
          onRequestEmojiPicker: { messageID in
            emojiPickerMessageID = messageID
            showingEmojiPicker = true
          },
          onEditMessage: showsComposer
            ? { message in
              guard message.canEdit else { return }
              editSession.begin(message)
              dataSource.draftText = message.text
            }
            : nil,
          onReportMessage: { message in
            reportMessage(message, in: dataSource)
          },
          onDeleteMessage: { message in
            guard message.canDeleteForMe else { return }
            deleteForMeMessageID = message.id
          },
          attachedEmbed: MLSMessageAdapter.convertEmbedStatic(dataSource.attachedEmbed),
          onRemoveEmbed: {
            dataSource.attachedEmbed = nil
          },
          onAttachTapped: showsComposer && !isComposerDisabled
            ? {
              dataSource.warmSendServiceAuthIfNeeded()
              showingAttachmentMenu = true
            }
            : nil,
          onMicTapped: showsComposer && !isComposerDisabled
            ? {
              handleMicTapped(for: dataSource)
            }
            : nil,
          isRecording: voiceSender.isRecording,
          isEditing: editSession.message != nil,
          editingPreviewText: editSession.message?.text,
          onCancelEdit: {
            editSession.cancel()
            dataSource.draftText = ""
          },
          onSendOverride: { text in
            handleSend(text: text, dataSource: dataSource)
          },
          composerPlaceholder: dataSource.composerPlaceholder,
          isComposerDisabled: isComposerDisabled,
          onRestoreFromBackup: {
            showingLabyrinthSettings = true
          },
          unavailableComposerReason: showsComposer ? nil : dataSource.composerPlaceholder
        )
        .overlay(alignment: .top) {
          VStack(spacing: Space.sm) {
            if let pendingCreationStatus {
              MLSPendingGroupCreationBanner(
                status: pendingCreationStatus,
                isBusy: isMutatingPendingCreation,
                onRetry: {
                  Task {
                    guard let coordinator = appState.mlsCoordinator else { return }
                    isMutatingPendingCreation = true
                    defer { isMutatingPendingCreation = false }
                    if pendingCreationStatus.lastErrorCode == "DeviceNotRegistered"
                      || ChatFailureMessage.serverRefusalCode(in: pendingCreationStatus.lastServerRefusal) == "DeviceNotRegistered"
                    {
                      _ = await appState.attemptUnregisteredMLSDeviceReenrollment(using: coordinator, force: true)
                    }
                    _ = try? await coordinator.retryPendingGroupCreation(conversationId: conversationId)
                    self.pendingCreationStatus = try? await coordinator.pendingGroupCreationStatus(conversationId: conversationId)
                    await dataSource.loadMessages()
                    await appState.loadMLSConversations()
                  }
                },
                onCancel: {
                  Task {
                    guard let coordinator = appState.mlsCoordinator else { return }
                    isMutatingPendingCreation = true
                    defer { isMutatingPendingCreation = false }
                    _ = try? await coordinator.cancelPendingGroupCreation(conversationId: conversationId)
                    self.pendingCreationStatus = nil
                    await appState.loadMLSConversations()
                    NotificationCenter.default.post(
                      name: Notification.Name("MLSConversationLeft"),
                      object: conversationId
                    )
                  }
                }
              )
              .padding(.horizontal, Space.md)
              .padding(.top, Space.sm)
            }
            if isUploadingAttachment {
              HStack(spacing: Space.xs) {
                ProgressView()
                  .controlSize(.small)
                Text(
                  voiceSender.isUploading
                    ? String(
                      localized: "Encrypting & uploading voice message…",
                      comment: "Status pill while uploading encrypted voice message"
                    )
                    : String(
                      localized: "Encrypting & uploading image…",
                      comment: "Status pill while uploading encrypted image"
                    )
                )
                .appFont(AppTextRole.footnote)
              }
              .padding(.horizontal, Space.sm)
              .padding(.vertical, Space.xs)
              .catbirdGlass(.regular, in: Capsule())
            }
            if appState.mlsSyncIncompleteConversationIDs.contains(conversationId) {
              Button {
                showingChatCheckup = true
              } label: {
                Label(
                  "Couldn’t update this conversation. Open Chat Checkup.",
                  systemImage: "exclamationmark.arrow.triangle.2.circlepath"
                )
                .appFont(AppTextRole.footnote)
              }
              .buttonStyle(.catbird(.tonal, size: .sm))
              .accessibilityIdentifier("mls-sync-incomplete-status")
            }
          }
        }
      } else {
        ProgressView("Loading encrypted conversation…")
          .frame(maxWidth: .infinity, maxHeight: .infinity)
      }
    }
    .background(theme.surface(.canvas))
    .navigationTitle(displayTitle)
    .toolbar {
      ToolbarItem(placement: .principal) {
        HStack(spacing: Space.sm) {
          Text(displayTitle)
            .appFont(AppTextRole.headline)
            .foregroundStyle(theme.text(.primary))
            .lineLimit(1)
          CatbirdBadge(
            Text("Encrypted", comment: "Short badge indicating end-to-end encryption"),
            systemImage: "lock.fill",
            tone: .success
          )
        }
      }
      ToolbarItem(placement: .primaryAction) {
        Button {
          showingGroupInfo.toggle()
        } label: {
          Label("Chat Info", systemImage: "info.circle")
        }
        .keyboardShortcut("i", modifiers: .command)
        .help(Text("Chat Info (⌘I)", comment: "Tooltip for Chat Info inspector button on macOS."))
      }
    }
    .inspector(isPresented: $showingGroupInfo) {
      inspectorContent
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .background(theme.surface(.grouped))
        .inspectorColumnWidth(min: 260, ideal: 310, max: 380)
    }
    .sheet(isPresented: $showingLabyrinthSettings) {
      NavigationStack {
        LabyrinthSettingsAndRestoreView(
          coordinator: appState.mlsCoordinator,
          currentDeviceId: appState.resolvedMLSDeviceID()
        )
        .id(appState.mlsCoordinator?.accountDidHash)
        .catbirdSheetToolbar(cancelTitle: "Done", onCancel: {
          showingLabyrinthSettings = false
        })
      }
      .applyAppStateEnvironment(appState)
      .frame(minWidth: 520, minHeight: 540)
    }
    .sheet(isPresented: $showingChatCheckup) {
      NavigationStack {
        ChatCheckupView()
          .catbirdSheetToolbar(cancelTitle: "Done", onCancel: {
            showingChatCheckup = false
          })
      }
      .applyAppStateEnvironment(appState)
      .frame(minWidth: 520, minHeight: 540)
    }
    .sheet(item: $reportTarget) { target in
      MLSReportSpamSheet(
        conversationId: conversationId,
        reportedDid: target.did,
        reportedDisplayName: target.displayName.macOSNonEmpty ?? target.handle.map { "@\($0)" } ?? target.did,
        messageId: target.messageId
      )
      .environment(appState)
      .frame(minWidth: 420, minHeight: 460)
    }
    .sheet(isPresented: $showingGifPicker) {
      GifPickerView { gif in
        attachSelectedGIF(gif)
      }
      .environment(appState)
      .frame(minWidth: 520, minHeight: 540)
    }
    .sheet(isPresented: $showingPostPicker) {
      MLSPostPickerView { post in
        dataSource?.attachedEmbed = .post(PendingChatShare.makeMLSPostEmbed(from: post))
      }
      .environment(appState)
      .frame(minWidth: 460, minHeight: 520)
    }
    .confirmationDialog("Attach", isPresented: $showingAttachmentMenu) {
      Button("Photo or File") {
        showingImageImporter = true
      }
      Button("GIF") {
        showingGifPicker = true
      }
      Button("Share Bluesky Post") {
        showingPostPicker = true
      }
      Button("Cancel", role: .cancel) {}
    }
    .fileImporter(
      isPresented: $showingImageImporter,
      allowedContentTypes: [.image]
    ) { result in
      handleImportedImage(result)
    }
    .alert(
      "Delete for Me?",
      isPresented: Binding(
        get: { deleteForMeMessageID != nil },
        set: { if !$0 { deleteForMeMessageID = nil } }
      )
    ) {
      Button("Cancel", role: .cancel) {
        deleteForMeMessageID = nil
      }
      Button("Delete", role: .destructive) {
        guard let messageID = deleteForMeMessageID, let dataSource else { return }
        deleteForMeMessageID = nil
        Task { await dataSource.deleteMessageForMe(messageID: messageID) }
      }
    } message: {
      Text(
        "This erases the message and its attachments from this device. Others in the conversation will still have it."
      )
    }
    .alert(
      "Attachment Error",
      isPresented: Binding(
        get: { attachmentError != nil },
        set: { if !$0 { attachmentError = nil } }
      )
    ) {
      Button("OK", role: .cancel) {
        attachmentError = nil
      }
    } message: {
      Text(attachmentError ?? "")
    }
    .sheet(item: $blockTarget) { target in
      BlockChatSenderSheet(
        senderDid: target.did,
        senderHandle: target.handle,
        senderDisplayName: target.displayName,
        conversationId: conversationId,
        onBlocked: {
          showingGroupInfo = false
          NotificationCenter.default.post(
            name: Notification.Name("MLSConversationLeft"),
            object: conversationId
          )
        }
      )
      .environment(appState)
    }
    .alert("Leave Encrypted Conversation?", isPresented: $showingLeaveConfirmation) {
      Button("Cancel", role: .cancel) {}
      Button("Leave", role: .destructive) {
        Task { await leaveCurrentConversation() }
      }
    } message: {
      Text("You will stop receiving new encrypted messages in this conversation on this account.")
    }
    .alert(
      "Remove from Group?",
      isPresented: Binding(get: { memberToRemove != nil }, set: { if !$0 { memberToRemove = nil } }),
      presenting: memberToRemove
    ) { member in
      Button("Cancel", role: .cancel) { memberToRemove = nil }
      Button("Remove", role: .destructive) {
        memberToRemove = nil
        Task { await removeMemberAsAdmin(member.id) }
      }
    } message: { member in
      Text("Remove \(memberDisplayName(member)) from this encrypted group?")
    }
    .task(id: "\(appState.userDID):\(conversationId)") {
      await initializeConversation()
    }
    .onAppear {
      consumePendingInspectorRequest()
    }
    .onChange(of: pendingInspectorConvoId) { _, _ in
      consumePendingInspectorRequest()
    }
    .onReceive(NotificationCenter.default.publisher(for: Notification.Name("MLSOpenConversationInfo"))) { note in
      if let targetID = note.object as? String, targetID == conversationId {
        showingGroupInfo = true
      }
    }
    .onChange(of: scenePhase) { _, phase in
      if phase == .active {
        Task { await dataSource?.loadMessages() }
      }
    }
    .onChange(of: voiceSender.voiceError) { _, newError in
      if let newError {
        attachmentError = newError
        voiceSender.voiceError = nil
      }
    }
    .onDisappear {
      voiceSender.cancelOrDiscard()
      editSession.cancel()
      dataSource?.stopObserving()
    }
    .customEmojiPicker(isPresented: $showingEmojiPicker) { emoji in
      guard let messageID = emojiPickerMessageID else { return }
      dataSource?.addReaction(messageID: messageID, emoji: emoji)
      emojiPickerMessageID = nil
    }
  }

  // MARK: - Inspector

  private func consumePendingInspectorRequest() {
    if pendingInspectorConvoId == conversationId {
      showingGroupInfo = true
      pendingInspectorConvoId = nil
    }
  }

  private var inspectorContent: some View {
    Form {
      Section {
        Label {
          VStack(alignment: .leading, spacing: Space.hairline) {
            Text(ChatConversationKind.encrypted.infoTitle)
            Text(ChatConversationKind.encrypted.infoDetail)
              .appFont(AppTextRole.footnote)
              .foregroundStyle(theme.text(.secondary))
          }
        } icon: {
          Image(systemName: "lock.fill")
            .foregroundStyle(theme.semantic(.encryptionShield))
        }
      }

      if isGroup {
        if isInviteLinkAdmin {
          Section("Group Details") {
            TextField("Group Name", text: $groupTitle)
              .onChange(of: groupTitle) { _, _ in didSaveDetails = false }
            TextField("Description", text: $groupDescription)
              .onChange(of: groupDescription) { _, _ in didSaveDetails = false }
            Button {
              Task { await saveMetadata() }
            } label: {
              HStack(spacing: Space.xs) {
                if isSavingDetails {
                  ProgressView()
                    .controlSize(.small)
                  Text("Saving…")
                } else if didSaveDetails {
                  Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(theme.semantic(.success))
                  Text("Saved")
                    .foregroundStyle(theme.semantic(.success))
                } else {
                  Text("Save Changes")
                }
              }
            }
            .buttonStyle(.catbird(.primary, size: .sm))
            .disabled(isSavingDetails)
          }
        } else if !groupDescription.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
          Section("Group Details") {
            Text(verbatim: groupDescription)
              .appFont(AppTextRole.subheadline)
              .foregroundStyle(theme.text(.secondary))
          }
        }
      }

      Section("People") {
        ForEach(nonSelfParticipants) { member in
          HStack(spacing: Space.sm) {
            Button {
              sceneContext.navigationManager.navigate(
                to: .profile(member.id),
                in: AppNavigationManager.chatTabIndex
              )
            } label: {
              HStack(spacing: Space.sm) {
                CatbirdAvatar(
                  url: member.avatarURL,
                  displayName: member.displayName,
                  handle: member.handle,
                  size: AvatarSize.sm,
                  did: member.id
                )
                VStack(alignment: .leading, spacing: Space.hairline) {
                  Text(verbatim: memberDisplayName(member))
                    .appFont(AppTextRole.subheadline)
                    .foregroundStyle(theme.text(.primary))
                    .lineLimit(1)
                  if !member.handle.isEmpty && !member.handle.hasPrefix("did:") {
                    Text(verbatim: "@\(member.handle)")
                      .appFont(AppTextRole.caption)
                      .foregroundStyle(theme.text(.secondary))
                      .lineLimit(1)
                  }
                }
                Spacer(minLength: Space.xs)
              }
              .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Menu {
              Button("View Profile") {
                sceneContext.navigationManager.navigate(
                  to: .profile(member.id),
                  in: AppNavigationManager.chatTabIndex
                )
              }
              Button("Report…") {
                reportTarget = MacOSModerationTarget(
                  did: member.id,
                  handle: member.handle,
                  displayName: memberDisplayName(member),
                  messageId: nil
                )
              }
              Button("Block…", role: .destructive) {
                blockTarget = MacOSModerationTarget(
                  did: member.id,
                  handle: member.handle,
                  displayName: member.displayName,
                  messageId: nil
                )
              }
              if isInviteLinkAdmin, nonSelfParticipants.count > 1 {
                Divider()
                Button("Remove from Group", role: .destructive) {
                  memberToRemove = member
                }
              }
            } label: {
              Image(systemName: "ellipsis.circle")
                .foregroundStyle(theme.text(.secondary))
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
          }
        }
      }

      if isInviteLinkAdmin {
        MLSGroupInviteSettingsSection(
          conversationId: conversationId,
          groupTitle: groupTitle,
          groupDescription: groupDescription,
          inviteLinks: $inviteLinks,
          joinRequests: $joinRequests,
          isAdmin: isInviteLinkAdmin,
          onRefresh: { await refreshInviteLinksAndRequests() }
        )
      }

      Section("Encryption & Recovery") {
        Button {
          showingLabyrinthSettings = true
        } label: {
          Label("Encrypted Chat Backups", systemImage: "key.shield")
        }
        Button {
          showingChatCheckup = true
        } label: {
          Label("Chat Checkup", systemImage: "stethoscope")
        }
      }

      Section("Actions") {
        Toggle("Mute Notifications", isOn: Binding(
          get: { isMuted },
          set: { _ in toggleMute() }
        ))
        Button("Leave Conversation…", role: .destructive) {
          showingLeaveConfirmation = true
        }
      }

      if let detailsError {
        Section {
          CatbirdNotice(tone: .danger, message: Text(verbatim: detailsError))
        }
      }

      Section {
        DisclosureGroup("Technical Details") {
          VStack(alignment: .leading, spacing: Space.xs) {
            Text("Conversation ID")
              .appFont(AppTextRole.caption)
              .foregroundStyle(theme.text(.secondary))
            Text(verbatim: conversationId)
              .appFont(AppTextRole.caption.monospaced())
              .foregroundStyle(theme.text(.primary))
              .textSelection(.enabled)
            if let spaceURI {
              Text("Storage Location")
                .appFont(AppTextRole.caption)
                .foregroundStyle(theme.text(.secondary))
                .padding(.top, Space.xs)
              Text(verbatim: spaceURI)
                .appFont(AppTextRole.caption.monospaced())
                .foregroundStyle(theme.text(.primary))
                .textSelection(.enabled)
            }
          }
        }
      }
    }
  }

  private func memberDisplayName(_ member: MLSParticipantViewModel) -> String {
    if let displayName = member.displayName?.trimmingCharacters(in: .whitespacesAndNewlines), !displayName.isEmpty {
      return displayName
    }
    if !member.handle.isEmpty && !member.handle.hasPrefix("did:") {
      return "@\(member.handle)"
    }
    return String(localized: "Someone", comment: "Fallback name for participant whose profile has not loaded")
  }

  // MARK: - Composer, Media & Message Actions

  private func handleSend(text: String, dataSource: MLSConversationDataSource) {
    if let messageToEdit = editSession.prepareSubmission(draftText: text) {
      Task { @MainActor in
        let succeeded = await dataSource.editMessage(
          messageID: messageToEdit.id,
          newText: text
        )
        editSession.finish(succeeded: succeeded)
        if succeeded {
          dataSource.draftText = ""
        }
      }
    } else {
      Task { @MainActor in
        await dataSource.sendMessage(text: text)
      }
    }
  }

  private func reportMessage(_ message: MLSMessageAdapter, in dataSource: MLSConversationDataSource) {
    let rootDID = MLSCredentialBinding.credentialRootDID(message.senderID)
    let resolvedDID = rootDID.isEmpty ? message.senderID : rootDID
    guard !MLSCredentialBinding.isSameAccount(resolvedDID, as: appState.userDID) else { return }
    let profile = dataSource.enrichedProfilesSnapshot[MLSProfileEnricher.canonicalDID(resolvedDID)]
    reportTarget = MacOSModerationTarget(
      did: resolvedDID,
      handle: profile?.handle,
      displayName: message.senderDisplayName ?? profile?.displayName ?? resolvedDID,
      messageId: message.id
    )
  }

  private func handleMicTapped(for dataSource: MLSConversationDataSource) {
    if voiceSender.isRecording {
      Task { @MainActor in
        await voiceSender.stopRecordingToPreview()
        if let error = voiceSender.voiceError {
          attachmentError = error
          voiceSender.voiceError = nil
          return
        }
        if let audioEmbed = await voiceSender.sendPreview(
          convoId: conversationId,
          coordinator: appState.mlsCoordinator
        ) {
          dataSource.attachedEmbed = .audio(audioEmbed)
        } else if let error = voiceSender.voiceError {
          attachmentError = error
          voiceSender.voiceError = nil
        }
      }
    } else {
      dataSource.warmSendServiceAuthIfNeeded()
      voiceSender.startRecording()
    }
  }

  private func handleImportedImage(_ result: Result<URL, Error>) {
    switch result {
    case .failure(let error):
      attachmentError = UserFacingError.message(
        for: error,
        action: String(localized: "load this image", comment: "Action phrase when importing an image file fails")
      )
    case .success(let url):
      Task { @MainActor in
        let accessed = url.startAccessingSecurityScopedResource()
        defer {
          if accessed {
            url.stopAccessingSecurityScopedResource()
          }
        }
        do {
          let data = try Data(contentsOf: url)
          if imageSender == nil {
            imageSender = MLSImageSender(client: appState.client, coordinator: appState.mlsCoordinator)
          }
          guard let sender = imageSender else { return }
          if let embed = await sender.processImage(
            data: data,
            convoId: conversationId,
            coordinator: appState.mlsCoordinator
          ) {
            dataSource?.attachedEmbed = .image(embed)
          } else {
            attachmentError = sender.uploadError
              ?? String(
                localized: "Could not attach image. Please try again.",
                comment: "Fallback alert message when encrypting or uploading an MLS chat image fails"
              )
          }
        } catch {
          attachmentError = UserFacingError.message(
            for: error,
            action: String(localized: "load this image", comment: "Action phrase when reading an image file fails")
          )
        }
      }
    }
  }

  private func attachSelectedGIF(_ gif: TenorGif) {
    let mp4URL = gif.media_formats.mp4?.url
      ?? gif.media_formats.loopedmp4?.url
      ?? gif.media_formats.tinymp4?.url
      ?? gif.media_formats.nanomp4?.url
    guard let mp4URL else { return }
    let thumbnailURL = gif.media_formats.tinygif?.url ?? gif.media_formats.gif?.url
    let dims = gif.media_formats.mp4?.dims
    let width = dims?.first
    let height = (dims?.count ?? 0) > 1 ? dims?[1] : nil
    dataSource?.attachedEmbed = .gif(
      MLSGIFEmbed(
        tenorURL: "https://tenor.com/view/\(gif.id)",
        mp4URL: mp4URL,
        title: gif.content_description,
        thumbnailURL: thumbnailURL,
        width: width,
        height: height
      )
    )
  }

  // MARK: - Actions & Data

  private func toggleMute() {
    let next = !isMuted
    isMuted = next
    MLSConversationMuteStore.setMuted(
      until: next ? .distantFuture : nil,
      accountDID: appState.userDID,
      conversationID: conversationId
    )
    appState.updateMLSUnreadCount()
    appState.stateInvalidationBus.notify(.mlsConversationListChanged)
  }

  @MainActor
  private func leaveCurrentConversation() async {
    guard let coordinator = appState.mlsCoordinator else { return }
    do {
      _ = try await coordinator.leaveConversation(conversationId: conversationId)
      await MLSImageCache.shared.purge(for: coordinator.accountDid)
      await appState.loadMLSConversations()
      showingGroupInfo = false
      NotificationCenter.default.post(
        name: Notification.Name("MLSConversationLeft"),
        object: conversationId
      )
    } catch {
      detailsError = ChatFailureMessage.text(for: error, context: .leaveChat)
      logger.error("Failed to leave MLS conversation on macOS: \(error.localizedDescription)")
    }
  }

  @MainActor
  private func removeMemberAsAdmin(_ memberDID: String) async {
    guard let coordinator = appState.mlsCoordinator else { return }
    do {
      try await coordinator.removeGroupMember(
        actorRole: .admin,
        conversationId: conversationId,
        targetDid: memberDID
      )
      detailsError = nil
      await refreshMacOSMetadata()
    } catch {
      detailsError = ChatFailureMessage.text(for: error, context: .removeMember)
    }
  }

  @MainActor
  private func initializeConversation() async {
    voiceSender.cancelOrDiscard()
    editSession.cancel()
    dataSource?.stopObserving()
    isMuted = MLSConversationMuteStore.isMuted(accountDID: appState.userDID, conversationID: conversationId)
    let source = MLSConversationDataSource(
      conversationId: conversationId,
      currentUserDID: appState.userDID,
      appState: appState,
      pendingSendStore: .shared
    )
    if let cachedTitle = appState.mlsConversations.first(where: { $0.id == conversationId })?.name,
       !cachedTitle.isEmpty {
      groupTitle = cachedTitle
    }
    dataSource = source
    async let messagesLoad: Void = source.loadMessages()
    async let metadataLoad: Void = refreshMacOSMetadata()
    _ = await (messagesLoad, metadataLoad)
  }

  @MainActor
  private func refreshMacOSMetadata() async {
    guard let coordinator = appState.mlsCoordinator else { return }
    async let pendingTask = coordinator.pendingGroupCreationStatus(conversationId: conversationId)
    async let metadataTask = coordinator.getGroupMetadata(conversationId: conversationId)
    async let conversationsTask = coordinator.listConversations(limit: 200)
    async let membersTask = coordinator.listMembers(conversationId: conversationId)

    if let members = try? await membersTask {
      memberDIDs = members
      dataSource?.updateMembers(members)
      let cached = await appState.mlsProfileEnricher.getCachedProfiles(for: members)
      if !cached.isEmpty {
        dataSource?.preloadProfiles(cached)
      }
      if let source = dataSource {
        Task { await source.refreshParticipantProfiles(memberDIDs: members) }
      }
    }
    pendingCreationStatus = try? await pendingTask
    var hasMetadataTitle = false
    if let meta = try? await metadataTask {
      if let title = meta.title?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty {
        groupTitle = title
        hasMetadataTitle = true
      }
      groupDescription = meta.description ?? ""
    }
    if let convo = (try? await conversationsTask)?.first(where: { $0.conversationId == conversationId }) {
      if !hasMetadataTitle {
        if let convoTitle = convo.title?.trimmingCharacters(in: .whitespacesAndNewlines), !convoTitle.isEmpty {
          groupTitle = convoTitle
        } else if let rawCached = appState.mlsConversations.first(where: { $0.id == conversationId })?.name,
                  !rawCached.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
          groupTitle = rawCached.trimmingCharacters(in: .whitespacesAndNewlines)
        } else {
          groupTitle = String(
            localized: "Encrypted Chat",
            comment: "Fallback navigation title for an unnamed encrypted chat"
          )
        }
      }
      spaceURI = convo.spaceUri
    }
    await refreshInviteLinksAndRequests()
  }

  @MainActor
  private func refreshInviteLinksAndRequests() async {
    guard let coordinator = appState.mlsCoordinator else {
      isInviteLinkAdmin = false
      inviteLinks = []
      joinRequests = []
      return
    }
    do {
      let links = try await coordinator.listInviteLinks(conversationId: conversationId, includeRevoked: false)
      inviteLinks = links
      isInviteLinkAdmin = true
      if let requests = try? await coordinator.listJoinRequests(conversationId: conversationId) {
        joinRequests = requests
      }
    } catch {
      isInviteLinkAdmin = false
      inviteLinks = []
      joinRequests = []
    }
  }

  @MainActor
  private func saveMetadata() async {
    guard !isSavingDetails, let coordinator = appState.mlsCoordinator else { return }
    isSavingDetails = true
    didSaveDetails = false
    defer { isSavingDetails = false }
    do {
      _ = try await coordinator.updateGroupMetadata(
        conversationId: conversationId,
        title: groupTitle,
        description: groupDescription
      )
      detailsError = nil
      didSaveDetails = true
    } catch {
      detailsError = ChatFailureMessage.text(for: error, context: .saveChatDetails)
    }
  }
}
#endif
