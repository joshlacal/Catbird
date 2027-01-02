//
//  MacOSMLSConversationView.swift
//  Catbird
//
//  Spaces-only clean-slate macOS MLS conversation view backed by MLSClientCoordinator.
//

#if os(macOS)
  import CatbirdMLSCore
  import Petrel
  import SwiftUI
  import UniformTypeIdentifiers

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
    @Environment(AppState.self) var appState
    @Environment(SceneNavigationContext.self) var sceneContext
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.catbirdTheme) var theme

    let conversationId: String
    @Binding var pendingInspectorConvoId: String?

    @State var controller: MLSConversationDetailController
    @State var showingEmojiPicker = false
    @State var emojiPickerMessageID: String?
    @State var showingGroupInfo = false
    @State var showingLabyrinthSettings = false
    @State var showingChatCheckup = false
    @State var showingDeviceManagementSheet = false
    @State var membershipSheets = MacOSMLSMembershipSheetsState()
    @State var peerRepinTarget: MLSPeerRepinTarget?
    @State private var showingLeaveConfirmation = false
    @State private var blockTarget: MLSConversationModerationTarget?
    @State private var memberToRemove: MLSParticipantViewModel?
    @State var voiceSender = MLSVoiceSender()
    @State var showingAttachmentMenu = false
    @State private var showingImageImporter = false
    @State private var showingGifPicker = false
    @State private var showingPostPicker = false
    @State var attachmentError: String?
    @State var searchState = ChatInConversationSearchState()
    @State var showingSharedGallery = false
    @State var sharedGalleryItems: [ChatSharedGalleryItem] = []
    @State var isLoadingSharedGallery = false
    @State var scrollToMessageRequest: ChatScrollToMessageRequest?
    @State var searchTask: Task<Void, Never>?

    init(
      conversationId: String,
      pendingInspectorConvoId: Binding<String?> = .constant(nil)
    ) {
      self.conversationId = conversationId
      self._pendingInspectorConvoId = pendingInspectorConvoId
      _controller = State(initialValue: MLSConversationDetailController(conversationId: conversationId))
    }

    var body: some View {
      conversationContent
        .background(theme.surface(.canvas))
        .navigationTitle(displayTitle)
        .toolbar { toolbarContent }
        .inspector(isPresented: $showingGroupInfo) {
          MacOSMLSConversationInspector(
            conversationId: conversationId,
            controller: controller,
            onShowLabyrinthSettings: { showingLabyrinthSettings = true },
            onShowChatCheckup: { showingChatCheckup = true },
            onRequestLeave: { showingLeaveConfirmation = true },
            onAddMembers: { membershipSheets.presentAddMembers() },
            onStartGroup: { peer in
              membershipSheets.presentStartGroup(with: peer)
            },
            onSelectBlockTarget: { blockTarget = $0 },
            onSelectMemberToRemove: { memberToRemove = $0 },
            onSearchInChat: { openInChatSearch() },
            onOpenSharedGallery: { openSharedGallery() }
          )
          .inspectorColumnWidth(min: 260, ideal: 310, max: 380)
        }
        .sheet(isPresented: $showingLabyrinthSettings) {
          labyrinthSettingsSheet
        }
        .sheet(isPresented: $showingChatCheckup) {
          chatCheckupSheet
        }
        .sheet(isPresented: $showingSharedGallery) {
          sharedGallerySheet
        }
        .sheet(item: $controller.reportTarget) { target in
          MLSReportSpamSheet(
            conversationId: conversationId,
            reportedDid: target.did,
            reportedDisplayName: target.reportDisplayName,
            messageId: target.messageId,
            onConversationLeft: {
              showingGroupInfo = false
              membershipSheets.dismissAll()
            }
          )
          .environment(appState)
          .frame(minWidth: 420, minHeight: 460)
        }
        .sheet(isPresented: $showingGifPicker) {
          GifPickerView { gif in
            controller.attachGIF(gif)
          }
          .environment(appState)
          .frame(minWidth: 520, minHeight: 540)
        }
        .sheet(isPresented: $showingPostPicker) {
          MLSPostPickerView { post in
            controller.attachPost(post)
          }
          .environment(appState)
          .frame(minWidth: 460, minHeight: 520)
        }
        .sheet(item: $blockTarget) { target in
          blockSenderSheet(for: target)
        }
        .confirmationDialog("Attach", isPresented: $showingAttachmentMenu) {
          Button("Photo or File") { showingImageImporter = true }
          Button("GIF") { showingGifPicker = true }
          Button("Share Bluesky Post") { showingPostPicker = true }
          Button("Cancel", role: .cancel) {}
        }
        .fileImporter(isPresented: $showingImageImporter, allowedContentTypes: [.image]) { result in
          handleImportedImage(result)
        }
        .alert(controller.leaveConversationPrompt.title, isPresented: $showingLeaveConfirmation) {
          Button(controller.leaveConversationPrompt.cancelButtonTitle, role: .cancel) {}
          Button(controller.leaveConversationPrompt.confirmButtonTitle, role: .destructive) {
            Task {
              let succeeded = await controller.leaveCurrentConversation(appState: appState)
              membershipSheets.applyConversationExit(
                succeeded: succeeded,
                hasError: controller.groupInfoError != nil,
                showingGroupInfo: &showingGroupInfo
              )
            }
          }
        } message: {
          Text(verbatim: controller.leaveConversationPrompt.message)
        }
        .alert(
          "Remove from Group?",
          isPresented: Binding(get: { memberToRemove != nil }, set: { if !$0 { memberToRemove = nil } }),
          presenting: memberToRemove
        ) { member in
          Button("Cancel", role: .cancel) { memberToRemove = nil }
          Button("Remove", role: .destructive) {
            memberToRemove = nil
            Task { await controller.removeMemberAsAdmin(member.id, appState: appState) }
          }
        } message: { member in
          Text("Remove \(MacOSMLSConversationInspector.memberDisplayName(member)) from this encrypted group?")
        }
        .task(id: "\(appState.userDID):\(conversationId)") {
          membershipSheets.dismissAll()
          voiceSender.cancelOrDiscard()
          await controller.initializeConversation(appState: appState)
          controller.consumePendingShareIfNeeded(
            sceneContext: sceneContext,
            currentUserDID: appState.userDID
          )
          consumePendingMessageJumpIfNeeded()
        }
        .onAppear {
          controller.handleOnAppear(isChatTabActive: true)
          controller.consumePendingShareIfNeeded(
            sceneContext: sceneContext,
            currentUserDID: appState.userDID
          )
          consumePendingInspectorRequest()
          consumePendingMessageJumpIfNeeded()
        }
        .modifier(MacOSMLSJumpObserverModifier(controller: controller) { consumePendingMessageJumpIfNeeded() })
        .onChange(of: PendingChatShareStore.shared.revision) { _, _ in
          controller.consumePendingShareIfNeeded(
            sceneContext: sceneContext,
            currentUserDID: appState.userDID
          )
        }
        .onChange(of: sceneContext.isInvalidated) { _, isInvalidated in
          if isInvalidated {
            controller.clearShareReplacementPrompt()
          }
        }
        .onChange(of: pendingInspectorConvoId) { _, _ in
          consumePendingInspectorRequest()
        }
        .onChange(of: appState.effectiveMLSAppState.mlsCoordinator?.lastChangeEvent) { _, event in
          controller.handleCoordinatorChangeEvent(event, appState: appState)
        }
        .onChange(of: appState.effectiveMLSAppState.mlsCoordinator?.securityEventRevision) { _, _ in
          let effective = appState.effectiveMLSAppState
          controller.syncSecurityAlerts(
            from: effective.mlsCoordinator,
            currentUserDID: effective.userDID
          )
        }
        .onChange(of: controller.memberDIDs) { _, _ in
          let effective = appState.effectiveMLSAppState
          controller.syncSecurityAlerts(
            from: effective.mlsCoordinator,
            currentUserDID: effective.userDID
          )
        }
        .onReceive(NotificationCenter.default.publisher(for: Notification.Name("MLSOpenConversationInfo"))) { note in
          if let targetID = note.object as? String, targetID == conversationId {
            showingGroupInfo = true
          }
        }
        .onChange(of: scenePhase) { _, phase in
          controller.handleScenePhaseChange(phase, isChatTabActive: true, appState: appState)
        }
        .onChange(of: voiceSender.voiceError) { _, newError in
          if let newError {
            attachmentError = newError
            voiceSender.voiceError = nil
          }
        }
        .onDisappear {
          voiceSender.cancelOrDiscard()
          controller.handleOnDisappear()
        }
        .customEmojiPicker(isPresented: $showingEmojiPicker) { emoji in
          guard let messageID = emojiPickerMessageID else { return }
          controller.dataSource?.addReaction(messageID: messageID, emoji: emoji)
          emojiPickerMessageID = nil
        }
        .modifier(
          MacOSMLSShareAndSecurityModifier(
            controller: controller,
            appState: appState,
            sceneContext: sceneContext,
            attachmentError: $attachmentError,
            showingDeviceManagementSheet: $showingDeviceManagementSheet,
            peerRepinTarget: $peerRepinTarget
          )
        )
        .modifier(
          MacOSMLSMembershipSheetsModifier(
            conversationId: conversationId,
            controller: controller,
            appState: appState,
            sceneContext: sceneContext,
            state: $membershipSheets
          )
        )
    }
  }

  extension MacOSMLSOrdinaryConversationView {
    var chatNavigationPath: Binding<CatbirdNavigationPath> {
      sceneContext.navigationManager.pathBinding(for: AppNavigationManager.chatTabIndex)
    }

    var isComposerDisabled: Bool {
      guard let dataSource = controller.dataSource else { return true }
      return dataSource.isSendBlockedByRecovery
        || dataSource.isWaitingForGroupMembers
        || voiceSender.isUploading
        || (controller.imageSender?.isUploading == true)
    }

    var isUploadingAttachment: Bool {
      (controller.imageSender?.isUploading == true) || voiceSender.isUploading
    }

    var displayTitle: String {
      controller.displayTitle(
        currentUserDID: appState.userDID,
        fallback: String(
          localized: "Encrypted Chat",
          comment: "Fallback navigation title for an unnamed encrypted chat"
        )
      )
    }

    /// Blocking someone in a workspace channel never leaves the channel, because membership belongs to
    /// the workspace; the transcript reloads instead so their messages are hidden.
    private var isWorkspaceChannel: Bool {
      controller.workspaceChannelContext != nil
        || appState.workspaceStore.channelContext(for: conversationId) != nil
        || appState.effectiveMLSAppState.workspaceStore.channelContext(for: conversationId) != nil
    }

    fileprivate func blockSenderSheet(for target: MLSConversationModerationTarget) -> some View {
      let isChannel = isWorkspaceChannel
      return BlockChatSenderSheet(
        senderDid: target.did,
        senderHandle: target.handle,
        senderDisplayName: target.displayName,
        conversationId: conversationId,
        isWorkspaceChannel: isChannel,
        onBlocked: {},
        onCompleted: { didLeave in
          if didLeave && !isChannel {
            showingGroupInfo = false
            membershipSheets.dismissAll()
            NotificationCenter.default.post(
              name: Notification.Name("MLSConversationLeft"),
              object: conversationId
            )
          } else {
            Task { @MainActor in
              await controller.dataSource?.loadMessages()
            }
          }
        }
      )
      .environment(appState)
    }

    fileprivate func consumePendingInspectorRequest() {
      if pendingInspectorConvoId == conversationId {
        showingGroupInfo = true
        pendingInspectorConvoId = nil
      }
    }

    @ViewBuilder
    fileprivate var labyrinthSettingsSheet: some View {
      let effective = appState.effectiveMLSAppState
      NavigationStack {
        LabyrinthSettingsAndRestoreView(
          coordinator: effective.mlsCoordinator,
          currentDeviceId: effective.resolvedMLSDeviceID()
        )
        .id(effective.mlsCoordinator?.accountDidHash)
        .catbirdSheetToolbar(
          cancelTitle: "Done",
          onCancel: { showingLabyrinthSettings = false }
        )
      }
      .applyAppStateEnvironment(appState)
      .frame(minWidth: 520, minHeight: 540)
    }

    @ViewBuilder
    fileprivate var chatCheckupSheet: some View {
      NavigationStack {
        ChatCheckupView()
          .catbirdSheetToolbar(
            cancelTitle: "Done",
            onCancel: { showingChatCheckup = false }
          )
      }
      .applyAppStateEnvironment(appState)
      .frame(minWidth: 520, minHeight: 540)
    }
  }
#endif
