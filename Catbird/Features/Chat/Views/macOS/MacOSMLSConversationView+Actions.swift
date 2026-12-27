#if os(macOS)
  import CatbirdMLSCore
  import SwiftUI

  // MARK: - Toolbar, Status Overlay & Media Actions

  extension MacOSMLSOrdinaryConversationView {
    @ViewBuilder
    var conversationContent: some View {
      if let eligibility = appState.spacesEligibility, !eligibility.eligible {
        MLSSpacesRequiredGateView(
          eligibility: eligibility,
          onReauthorizeScopes: { present in
            await appState.reauthorizeSpacesForMLS(present: present)
          },
          onRefreshCheck: { try? await appState.initializeMLS() }
        )
      } else if !MLSConversationIdentityBoundary.isCanonicalStableID(conversationId) {
        ContentUnavailableView("Conversation unavailable", systemImage: "lock.slash")
      } else if let dataSource = controller.dataSource {
        ChatListView(
          dataSource: dataSource,
          navigationPath: chatNavigationPath,
          onRequestEmojiPicker: { messageID in
            emojiPickerMessageID = messageID
            showingEmojiPicker = true
          },
          onEditMessage: controller.showsComposer
            ? { message in controller.beginEditing(message) }
            : nil,
          onReportMessage: { message in
            controller.requestReportMessage(message, currentUserDID: appState.userDID)
          },
          onDeleteMessage: { message in
            controller.requestDeleteForMe(message)
          },
          attachedEmbed: MLSMessageAdapter.convertEmbedStatic(dataSource.attachedEmbed),
          onRemoveEmbed: { controller.removeAttachedEmbed() },
          onAttachTapped: controller.showsComposer && !isComposerDisabled
            ? {
              dataSource.warmSendServiceAuthIfNeeded()
              showingAttachmentMenu = true
            }
            : nil,
          onMicTapped: controller.showsComposer && !isComposerDisabled
            ? { handleMicTapped(for: dataSource) }
            : nil,
          isRecording: voiceSender.isRecording,
          isEditing: controller.editSession.message != nil,
          editingPreviewText: controller.editSession.message?.text,
          onCancelEdit: { controller.cancelEditing() },
          onSendOverride: { text in
            Task { @MainActor in
              await controller.submitMessageOrEdit(text: text)
            }
          },
          composerPlaceholder: dataSource.composerPlaceholder,
          isComposerDisabled: isComposerDisabled,
          onRestoreFromBackup: { showingLabyrinthSettings = true },
          unavailableComposerReason: controller.showsComposer ? nil : dataSource.composerPlaceholder,
          mentionSource: dataSource.makeEncryptedMentionSource(
            additionalMemberDIDs: { [weak controller] in controller?.memberDIDs ?? [] }
          ),
          mentionSourceID: "mls:\(appState.userDID):\(conversationId)"
        )
        .overlay(alignment: .top) { topStatusOverlay }
      } else {
        ProgressView("Loading encrypted conversation…")
          .frame(maxWidth: .infinity, maxHeight: .infinity)
      }
    }

    @ToolbarContentBuilder
    var toolbarContent: some ToolbarContent {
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

    var topStatusOverlay: some View {
      VStack(spacing: Space.sm) {
        if !controller.unexpectedOwnLeafDeviceIDs.isEmpty || !controller.peerKeyChangeDIDs.isEmpty {
          MLSConversationSecurityBanners(
            unexpectedOwnLeafDeviceIDs: controller.unexpectedOwnLeafDeviceIDs,
            peerKeyChangeDIDs: controller.peerKeyChangeDIDs,
            peerDisplayName: { controller.peerDisplayName(for: $0) },
            onReviewDevices: { showingDeviceManagementSheet = true },
            onReviewPeerKey: { peerDID in
              peerRepinTarget = MLSPeerRepinTarget(
                peerDID: peerDID,
                displayName: controller.peerDisplayName(for: peerDID)
              )
            }
          )
          .padding(.horizontal, Space.md)
          .padding(.top, Space.sm)
        }
        if let pendingCreationStatus = controller.pendingCreationStatus {
          MLSPendingGroupCreationBanner(
            status: pendingCreationStatus,
            isBusy: controller.isMutatingPendingCreation,
            onRetry: { Task { await controller.retryPendingCreation(appState: appState) } },
            onCancel: {
              Task {
                if await controller.cancelPendingCreation(appState: appState) {
                  showingGroupInfo = false
                }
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
        if let errorMessage = controller.groupInfoError {
          CatbirdNotice(
            tone: .danger,
            message: Text(verbatim: errorMessage),
            onDismiss: { controller.groupInfoError = nil }
          )
          .padding(.horizontal, Space.md)
          .padding(.top, controller.pendingCreationStatus == nil ? Space.sm : 0)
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

    func handleMicTapped(for dataSource: MLSConversationDataSource) {
      if voiceSender.isRecording {
        let expectedUserDID = appState.userDID
        Task { @MainActor in
          await voiceSender.stopRecordingToPreview()
          if let error = voiceSender.voiceError {
            attachmentError = error
            voiceSender.voiceError = nil
            return
          }
          guard appState.userDID == expectedUserDID else {
            voiceSender.cancelOrDiscard()
            return
          }
          if let audioEmbed = await voiceSender.sendPreview(
            convoId: conversationId,
            coordinator: appState.mlsCoordinator
          ) {
            guard appState.userDID == expectedUserDID else { return }
            await dataSource.sendVoiceMessage(audioEmbed)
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

    func handleImportedImage(_ result: Result<URL, Error>) {
      switch result {
      case .failure(let error):
        attachmentError = UserFacingError.message(
          for: error,
          action: String(localized: "load this image", comment: "Action phrase when importing an image file fails")
        )
      case .success(let url):
        let expectedUserDID = appState.userDID
        Task { @MainActor in
          do {
            let data = try await MLSConversationDetailController.readImageFileData(from: url)
            guard appState.userDID == expectedUserDID else { return }
            let sender = controller.resolvedImageSender(for: appState)
            if let embed = await sender.processImage(
              data: data,
              convoId: conversationId,
              coordinator: appState.mlsCoordinator
            ) {
              guard appState.userDID == expectedUserDID else { return }
              controller.dataSource?.attachedEmbed = .image(embed)
            } else {
              attachmentError =
                sender.uploadError
                ?? String(
                  localized: "Could not attach image. Please try again.",
                  comment: "Fallback alert message when encrypting or uploading an MLS chat image fails"
                )
            }
          } catch let loadError as MLSConversationDetailController.ImageFileLoadError {
            attachmentError = loadError.errorDescription
          } catch {
            attachmentError = UserFacingError.message(
              for: error,
              action: String(localized: "load this image", comment: "Action phrase when reading an image file fails")
            )
          }
        }
      }
    }
  }

  struct MacOSMLSShareAndSecurityModifier: ViewModifier {
    @Bindable var controller: MLSConversationDetailController
    let appState: AppState
    let sceneContext: SceneNavigationContext
    @Binding var attachmentError: String?
    @Binding var showingDeviceManagementSheet: Bool
    @Binding var peerRepinTarget: MLSPeerRepinTarget?

    private var deleteForMeMessage: LocalizedStringKey {
      "This erases the message and its attachments from this device. Others in the conversation will still have it."
    }

    func body(content: Content) -> some View {
      applySheets(to: applyAlerts(to: content))
    }

    private func applyAlerts(to content: Content) -> some View {
      content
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
          Text(deleteForMeMessage)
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
    }

    private func applySheets<V: View>(to content: V) -> some View {
      content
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
    }
  }
#endif
