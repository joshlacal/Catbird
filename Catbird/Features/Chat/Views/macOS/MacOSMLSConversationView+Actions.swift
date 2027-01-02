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
        VStack(spacing: 0) {
          if searchState.isPresented {
            ChatInlineSearchBar(
              state: searchState,
              onQueryChanged: { handleInChatSearchQueryChanged($0) },
              onStepPrevious: { stepSearchMatch(direction: -1) },
              onStepNext: { stepSearchMatch(direction: 1) },
              onDone: { dismissInChatSearch() }
            )
          }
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
            editingErrorMessage: controller.editSession.failureMessage,
            onEditDraftChanged: { controller.editSession.updateDraft($0) },
            onCancelEdit: { controller.cancelEditing() },
            onSendOverride: { text in
              Task { @MainActor in
                await controller.submitMessageOrEdit(text: text)
              }
            },
            composerPlaceholder: dataSource.composerPlaceholder,
            isComposerDisabled: isComposerDisabled,
            onRestoreFromBackup: { showingLabyrinthSettings = true },
            unavailableComposerReason: controller.showsComposer ? nil : controller.unavailableComposerReasonText,
            mentionSource: dataSource.makeEncryptedMentionSource(
              additionalMemberDIDs: { [weak controller] in controller?.memberDIDs ?? [] }
            ),
            mentionSourceID: "mls:\(appState.userDID):\(conversationId)",
            scrollToMessageRequest: scrollToMessageRequest,
            showsSearchBottomBar: searchState.isPresented,
            onOpenSharedGalleryFromSearch: { openSharedGallery() }
          )
        }
        .overlay {
          MLSTranscriptStateOverlayView(
            state: controller.transcriptOverlayState(
              for: dataSource,
              syncIncomplete: appState.mlsSyncIncompleteConversationIDs.contains(conversationId)
            ),
            onRetry: {
              Task { await dataSource.loadMessages() }
            }
          )
        }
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
          if controller.showsPostPolicyMegaphoneBadge {
            CatbirdBadge(
              Text("Announcements", comment: "Short badge indicating restricted channel postPolicy"),
              systemImage: "megaphone.fill",
              tone: .accent
            )
          }
          CatbirdBadge(
            Text("Encrypted", comment: "Short badge indicating end-to-end encryption"),
            systemImage: "lock.fill",
            tone: .success
          )
        }
      }
      ToolbarItemGroup(placement: .primaryAction) {
        Button {
          openInChatSearch()
        } label: {
          Label("Search in Chat", systemImage: "magnifyingglass")
        }
        .keyboardShortcut("f", modifiers: [.command, .shift])
        .help(Text("Search in Chat (⇧⌘F)", comment: "Tooltip for Search in Chat button on macOS."))

        Button {
          openSharedGallery()
        } label: {
          Label("Shared Media & Links", systemImage: "photo.on.rectangle.angled")
        }
        .help(Text("Shared Media & Links", comment: "Tooltip for Shared Media & Links button on macOS."))

        Button {
          showingGroupInfo.toggle()
        } label: {
          Label("Chat Info", systemImage: "info.circle")
        }
        .keyboardShortcut("i", modifiers: .command)
        .help(Text("Chat Info (⌘I)", comment: "Tooltip for Chat Info inspector button on macOS."))
      }
    }

    var activeUploadKind: MLSBannerUploadKind? {
      if voiceSender.isUploading {
        return .voice
      }
      if controller.imageSender?.isUploading == true {
        return .image
      }
      return nil
    }

    var topStatusOverlay: some View {
      MLSTopBannersView(
        conversationId: conversationId,
        controller: controller,
        uploadKind: activeUploadKind,
        syncIncomplete: appState.mlsSyncIncompleteConversationIDs.contains(conversationId),
        onReviewDevices: { showingDeviceManagementSheet = true },
        onReviewPeerKey: { peerDID in
          peerRepinTarget = MLSPeerRepinTarget(
            peerDID: peerDID,
            displayName: controller.peerDisplayName(for: peerDID)
          )
        },
        onSendSoloViaBluesky: { inviteLink in
          membershipSheets.presentSoloDMShare(inviteLink)
        },
        onInvitePeople: { membershipSheets.presentAddMembers() },
        onOpenJoinRequests: { membershipSheets.presentJoinRequests() },
        onCancelPendingCreation: {
          Task {
            let succeeded = await controller.cancelPendingCreation(appState: appState)
            membershipSheets.applyConversationExit(
              succeeded: succeeded,
              hasError: controller.groupInfoError != nil,
              showingGroupInfo: &showingGroupInfo
            )
          }
        },
        onOpenChatCheckup: { showingChatCheckup = true }
      )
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
            coordinator: appState.effectiveMLSAppState.mlsCoordinator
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
              coordinator: appState.effectiveMLSAppState.mlsCoordinator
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

    func body(content: Content) -> some View {
      applySheets(to: applyAlerts(to: content))
    }

    private func applyAlerts(to content: Content) -> some View {
      content
        .alert(
          controller.deleteForMePrompt.title,
          isPresented: Binding(
            get: { controller.deleteForMeMessageID != nil },
            set: { if !$0 { controller.cancelDeleteForMe() } }
          )
        ) {
          Button(controller.deleteForMePrompt.cancelButtonTitle, role: .cancel) {
            controller.cancelDeleteForMe()
          }
          Button(controller.deleteForMePrompt.confirmButtonTitle, role: .destructive) {
            Task { await controller.confirmDeleteForMe() }
          }
        } message: {
          Text(verbatim: controller.deleteForMePrompt.message)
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
          let effective = appState.effectiveMLSAppState
          let coordinator = effective.mlsCoordinator
          MLSPeerRepinSheet(
            target: target,
            coordinator: coordinator,
            isReviewCurrent: {
              let currentEffective = appState.effectiveMLSAppState
              return !sceneContext.isInvalidated && sceneContext.accountDID == appState.userDID
                && !appState.isAccountSwitchSuspended && currentEffective.mlsCoordinator === coordinator
                && coordinator?.accountDid == currentEffective.userDID
                && controller.hasPendingPeerKeyChange(target.peerDID)
            },
            onConfirmed: { repinnedDID in controller.markPeerRepinned(repinnedDID) }
          )
          .environment(appState)
        }
    }
  }
#endif
