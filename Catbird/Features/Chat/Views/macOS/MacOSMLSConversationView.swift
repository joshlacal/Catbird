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
            onSelectBlockTarget: { blockTarget = $0 },
            onSelectMemberToRemove: { memberToRemove = $0 }
          )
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
            .catbirdSheetToolbar(
              cancelTitle: "Done",
              onCancel: { showingLabyrinthSettings = false }
            )
          }
          .applyAppStateEnvironment(appState)
          .frame(minWidth: 520, minHeight: 540)
        }
        .sheet(isPresented: $showingChatCheckup) {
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
        .sheet(item: $controller.reportTarget) { target in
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
        .confirmationDialog("Attach", isPresented: $showingAttachmentMenu) {
          Button("Photo or File") { showingImageImporter = true }
          Button("GIF") { showingGifPicker = true }
          Button("Share Bluesky Post") { showingPostPicker = true }
          Button("Cancel", role: .cancel) {}
        }
        .fileImporter(isPresented: $showingImageImporter, allowedContentTypes: [.image]) { result in
          handleImportedImage(result)
        }
        .alert(
          "Delete for Me?",
          isPresented: Binding(
            get: { controller.deleteForMeMessageID != nil },
            set: { if !$0 { controller.cancelDeleteForMe() } }
          )
        ) {
          Button("Cancel", role: .cancel) { controller.cancelDeleteForMe() }
          Button("Delete", role: .destructive) {
            Task { await controller.confirmDeleteForMe() }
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
          Button("OK", role: .cancel) { attachmentError = nil }
        } message: {
          Text(attachmentError ?? "")
        }
        .alert("Leave Encrypted Conversation?", isPresented: $showingLeaveConfirmation) {
          Button("Cancel", role: .cancel) {}
          Button("Leave", role: .destructive) {
            Task {
              if await controller.leaveCurrentConversation(appState: appState) {
                showingGroupInfo = false
              }
            }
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
            Task { await controller.removeMemberAsAdmin(member.id, appState: appState) }
          }
        } message: { member in
          Text("Remove \(MacOSMLSConversationInspector.memberDisplayName(member)) from this encrypted group?")
        }
        .alert("Replace Shared Post?", isPresented: $controller.showingShareReplacementAlert) {
          Button("Keep Current", role: .cancel) {
            controller.keepCurrentSharedPost(
              sceneContext: sceneContext,
              currentUserDID: appState.userDID
            )
          }
          Button("Replace Post") {
            controller.confirmReplaceSharedPost(
              sceneContext: sceneContext,
              currentUserDID: appState.userDID
            )
          }
        } message: {
          Text("Your message already has an attachment. Your typed text will be kept.")
        }
        .task(id: "\(appState.userDID):\(conversationId)") {
          voiceSender.cancelOrDiscard()
          await controller.initializeConversation(appState: appState)
          controller.consumePendingShareIfNeeded(
            sceneContext: sceneContext,
            currentUserDID: appState.userDID
          )
        }
        .onAppear {
          controller.handleOnAppear(isChatTabActive: true)
          controller.consumePendingShareIfNeeded(
            sceneContext: sceneContext,
            currentUserDID: appState.userDID
          )
          consumePendingInspectorRequest()
        }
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
        .onChange(of: appState.mlsCoordinator?.lastChangeEvent) { _, event in
          controller.handleCoordinatorChangeEvent(event, appState: appState)
        }
        .onChange(of: appState.mlsCoordinator?.securityEventRevision) { _, _ in
          controller.syncSecurityAlerts(
            from: appState.mlsCoordinator,
            currentUserDID: appState.userDID
          )
        }
        .onChange(of: controller.memberDIDs) { _, _ in
          controller.syncSecurityAlerts(
            from: appState.mlsCoordinator,
            currentUserDID: appState.userDID
          )
        }
        .sheet(isPresented: $showingDeviceManagementSheet) {
          NavigationStack {
            DeviceManagementView(showsModalDoneButton: true)
          }
          .environment(appState)
          .catbirdSheetChrome(detents: [.large], usesGroupedBackground: true)
        }
        .sheet(item: $peerRepinTarget) { target in
          MLSPeerRepinSheet(
            target: target,
            coordinator: appState.mlsCoordinator
          ) { repinnedDID in
            controller.markPeerRepinned(repinnedDID)
          }
          .environment(appState)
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

    fileprivate func consumePendingInspectorRequest() {
      if pendingInspectorConvoId == conversationId {
        showingGroupInfo = true
        pendingInspectorConvoId = nil
      }
    }
  }
#endif
