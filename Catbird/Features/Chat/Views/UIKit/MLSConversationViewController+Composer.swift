#if os(iOS)
  import CatbirdMLSCore
  import PhotosUI
  import UIKit
  import UniformTypeIdentifiers

  // MARK: - Composer Configuration & Media

  extension MLSConversationViewController {
    func updateComposer() {
      guard let chatVC = self.collectionViewController,
        let dataSource = self.controller.dataSource
      else { return }
      chatVC.updateComposer(config: self.makeComposerConfig(for: dataSource))
    }

    private func makeComposerConfig(for dataSource: MLSConversationDataSource) -> InlineComposerConfig? {
      guard dataSource.hasResolvedConsent, !dataSource.isPendingRequest else { return nil }
      guard self.showsComposer else {
        return InlineComposerConfig(
          unavailableReason: dataSource.composerPlaceholder,
          onSend: { _ in },
          onAttachTapped: {}
        )
      }
      var config = InlineComposerConfig(
        capabilities: .encrypted,
        placeholderText: dataSource.composerPlaceholder,
        isSendBlocked: self.isComposerSendBlocked(for: dataSource),
        onSend: { [weak self, weak dataSource] in self?.handleComposerSend(text: $0, dataSource: dataSource) },
        onAttachTapped: { [weak dataSource] in dataSource?.warmSendServiceAuthIfNeeded() },
        onFocus: { [weak dataSource] in dataSource?.warmSendServiceAuthIfNeeded() },
        onTypingChanged: { [weak dataSource] in if $0 { dataSource?.warmSendServiceAuthIfNeeded() } },
        onPhotoPicker: { [weak self, weak dataSource] in
          self?.handlePickerAction(dataSource: dataSource, kind: .photo)
        },
        onBluemojiPicker: { [weak self, weak dataSource] in
          self?.handlePickerAction(dataSource: dataSource, kind: .bluemoji)
        },
        onGifPicker: { [weak self, weak dataSource] in
          self?.handlePickerAction(dataSource: dataSource, kind: .gif)
        },
        onPostPicker: { [weak self, weak dataSource] in
          self?.handlePickerAction(dataSource: dataSource, kind: .post)
        },
        onPasteImage: { [weak self, weak dataSource] in self?.handlePastedImage(data: $0, dataSource: dataSource) },
        attachment: self.composerAttachment(for: dataSource.attachedEmbed),
        onEmbedRemoved: { [weak self, weak dataSource] in
          dataSource?.attachedEmbed = nil
          self?.embedPreviewUIImage = nil
        },
        reply: dataSource.replyTarget.map {
          ChatComposerReply(senderName: $0.senderDisplayName, text: dataSource.replyPreviewText(for: $0))
        },
        onCancelReply: { [weak dataSource] in dataSource?.replyTarget = nil },
        draftKey: ChatComposerDraftKey(accountDID: self.appState.userDID, conversationID: self.conversationId)
      )
      self.applyVoiceAndEditConfig(to: &config, dataSource: dataSource)
      return config
    }

    private func applyVoiceAndEditConfig(
      to config: inout InlineComposerConfig,
      dataSource: MLSConversationDataSource
    ) {
      config.voiceMode = self.voiceSender.voiceMode
      config.voicePreviewURL = self.voiceSender.voicePreviewURL
      config.voiceRecordingDuration = self.voiceSender.recordingDuration
      config.onVoiceRecordingStarted = { [weak self, weak dataSource] in
        self?.handleVoiceRecordingStarted(dataSource: dataSource)
      }
      config.onVoiceRecordingLocked = { [weak self] in self?.voiceSender.lockRecording() }
      config.onVoiceRecordingStopped = { [weak self] in self?.handleVoiceRecordingStopped() }
      config.onVoiceRecordingCancelled = { [weak self] in self?.voiceSender.cancelOrDiscard() }
      config.onVoicePreviewSend = { [weak self, weak dataSource] in
        self?.handleVoicePreviewSend(dataSource: dataSource)
      }
      config.onVoicePreviewDiscard = { [weak self] in self?.voiceSender.cancelOrDiscard() }
      config.isEditMode = self.editSession.message != nil
      config.editMessageText = self.editSession.draftText
      config.onCancelEdit = { [weak self] in self?.editSession.cancel() }
      config.prefillText = self.pendingDraftText
      config.onPrefillApplied = { [weak self] in self?.pendingDraftText = nil }
      config.hintMessage = self.voiceSender.voiceError
      config.onHintShown = { [weak self] in Task { @MainActor in self?.voiceSender.voiceError = nil } }
      config.smartReply =
        self.smartReplyInEncryptedChats
        ? ChatSmartReplyConversation(threadID: self.conversationId, selfIDs: [self.appState.userDID])
        : nil
      config.mentionSource = dataSource.makeEncryptedMentionSource(
        additionalMemberDIDs: { [weak self] in self?.controller.memberDIDs ?? [] }
      )
    }

    private enum ComposerPickerKind {
      case photo
      case bluemoji
      case gif
      case post
    }

    private func isComposerSendBlocked(for dataSource: MLSConversationDataSource) -> Bool {
      dataSource.isSendBlockedByRecovery
        || dataSource.isWaitingForGroupMembers
        || self.voiceSender.isUploading
        || (self.imageSender?.isUploading == true)
    }

    private func handleComposerSend(text: String, dataSource: MLSConversationDataSource?) {
      guard let dataSource else { return }
      if let messageToEdit = self.editSession.prepareSubmission(draftText: text) {
        Task { @MainActor [weak self] in
          let succeeded = await dataSource.editMessage(
            messageID: messageToEdit.id,
            newText: text
          )
          self?.editSession.finish(succeeded: succeeded)
        }
      } else {
        self.embedPreviewUIImage = nil
        Task { @MainActor in
          await dataSource.sendMessage(text: text)
        }
      }
    }

    private func handlePickerAction(dataSource: MLSConversationDataSource?, kind: ComposerPickerKind) {
      guard self.showsComposer else { return }
      dataSource?.warmSendServiceAuthIfNeeded()
      switch kind {
      case .photo: self.presentPhotoPicker()
      case .bluemoji: self.presentBluemojiPicker()
      case .gif: self.presentGifPicker()
      case .post: self.presentPostPicker()
      }
    }

    private func handlePastedImage(data: Data, dataSource: MLSConversationDataSource?) {
      guard self.showsComposer else { return }
      dataSource?.warmSendServiceAuthIfNeeded()
      self.attachImage { sender in
        await sender.processImage(
          data: data,
          convoId: self.conversationId,
          coordinator: self.appState.mlsCoordinator
        )
      }
    }

    private func handleVoiceRecordingStarted(dataSource: MLSConversationDataSource?) {
      guard let dataSource, self.showsComposer, !dataSource.isSendBlockedByRecovery else {
        return
      }
      dataSource.warmSendServiceAuthIfNeeded()
      self.voiceSender.startRecording()
    }

    private func handleVoiceRecordingStopped() {
      Task { @MainActor in await self.voiceSender.stopRecordingToPreview() }
    }

    private func handleVoicePreviewSend(dataSource: MLSConversationDataSource?) {
      guard let dataSource else { return }
      Task { @MainActor in
        if let audioEmbed = await self.voiceSender.sendPreview(
          convoId: self.conversationId,
          coordinator: self.appState.mlsCoordinator
        ) {
          await dataSource.sendVoiceMessage(audioEmbed)
        } else {
          let message =
            self.voiceSender.voiceError
            ?? String(
              localized: "Your voice message couldn’t be sent. Try again.",
              comment: "Fallback alert message when sending an encrypted voice message fails"
            )
          self.presentSimpleAlert(
            title: String(
              localized: "Couldn’t Send Voice Message",
              comment: "Alert title when sending voice message fails"
            ),
            message: message
          )
        }
      }
    }

    private func composerAttachment(for embed: MLSEmbedData?) -> ChatComposerAttachment? {
      switch embed {
      case .image(let image):
        return ChatComposerAttachment(kind: .photo, subtitle: image.altText, thumbnail: self.embedPreviewUIImage)
      case .gif: return ChatComposerAttachment(kind: .gif, thumbnail: self.embedPreviewUIImage)
      case .post: return ChatComposerAttachment(kind: .post, thumbnail: self.embedPreviewUIImage)
      case .audio: return ChatComposerAttachment(kind: .voice)
      case .link, .groupInvitation, .unknown:
        return ChatComposerAttachment(kind: .post, thumbnail: self.embedPreviewUIImage)
      case nil: return nil
      }
    }

    func attachImage(_ process: @escaping @MainActor (MLSImageSender) async -> MLSImageEmbed?) {
      guard let source = self.controller.dataSource else { return }
      let revision = source.attachmentRevision
      Task { @MainActor [weak self] in
        guard let self, self.isCurrentScene, self.showsComposer,
          self.controller.dataSource === source, source.attachmentRevision == revision
        else { return }
        if self.imageSender == nil {
          self.imageSender = MLSImageSender(
            client: self.appState.client,
            coordinator: self.appState.mlsCoordinator
          )
        }
        guard let sender = self.imageSender, !sender.isUploading else {
          self.presentSimpleAlert(
            title: String(localized: "Image Upload in Progress"),
            message: String(localized: "Wait for the current image to finish uploading, then try again."))
          return
        }
        // UIKit must disable Send before the sender suspends for the upload.
        sender.isUploading = true
        self.refreshAllUIState()
        defer { self.refreshAllUIState() }
        let result = await process(sender)
        guard self.isCurrentScene, self.showsComposer, self.controller.dataSource === source,
          source.finishImageUpload(result, startedAt: revision)
        else { return }
        if result != nil {
          self.embedPreviewUIImage = sender.lastPreviewImage
        } else {
          let message =
            sender.uploadError
            ?? String(
              localized: "Could not attach image. Please try again.",
              comment: "Fallback alert message when encrypting or uploading an MLS chat image fails"
            )
          self.presentSimpleAlert(
            title: String(
              localized: "Couldn’t Attach Image",
              comment: "Alert title when image attachment fails"
            ),
            message: message
          )
        }
      }
    }

    private func presentPhotoPicker() {
      var configuration = PHPickerConfiguration(photoLibrary: .shared())
      configuration.filter = .images
      configuration.selectionLimit = 1
      let picker = PHPickerViewController(configuration: configuration)
      picker.delegate = self
      self.present(picker, animated: !CatbirdUIMotion.isReduceMotionEnabled)
    }

    func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
      picker.dismiss(animated: !CatbirdUIMotion.isReduceMotionEnabled)
      guard let source = self.controller.dataSource, let provider = results.first?.itemProvider,
        provider.hasItemConformingToTypeIdentifier(UTType.image.identifier)
      else { return }
      let revision = source.attachmentRevision
      provider.loadDataRepresentation(forTypeIdentifier: UTType.image.identifier) { [weak self] data, _ in
        guard let data else { return }
        Task { @MainActor [weak self] in
          guard let self, self.controller.dataSource === source, source.attachmentRevision == revision else { return }
          self.attachImage { sender in
            await sender.processImage(
              data: data,
              convoId: self.conversationId,
              coordinator: self.appState.mlsCoordinator
            )
          }
        }
      }
    }
  }
#endif
