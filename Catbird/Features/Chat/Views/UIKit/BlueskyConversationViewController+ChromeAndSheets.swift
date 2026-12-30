#if os(iOS)
  import CatbirdMLSCore
  import Observation
  import Petrel
  import SwiftUI
  import UIKit

  // MARK: - Navigation Chrome & Sheets

  extension BlueskyConversationViewController {
    var currentConversation: ChatBskyConvoDefs.ConvoView? {
      self.controller.currentConversation(in: self.appState.chatManager)
    }

    var conversationTitle: String {
      self.controller.conversationTitle(
        in: self.appState.chatManager,
        currentUserDID: self.appState.userDID,
        fallback: String(localized: "Chat", comment: "Fallback navigation title for a direct conversation")
      )
    }

    private var directPeerParticipant: MLSParticipantViewModel? {
      guard let convo = self.currentConversation,
        !convo.isGroupConversation,
        let member = convo.directDisplayMember(currentUserDID: self.appState.userDID),
        !member.isDeletedBlueskyChatAccount
      else {
        return nil
      }
      return MLSParticipantViewModel(
        id: member.did.didString(),
        handle: member.handle.description,
        displayName: member.displayName,
        avatarURL: member.finalAvatarURL()
      )
    }

    func updateHeaderView(on navigationItem: UINavigationItem) {
      let convo = self.currentConversation
      let userDID = self.appState.userDID
      let headerView = AnyView(
        ChatConversationHeader(
          title: self.conversationTitle,
          onTap: { [weak self] in
            self?.presentConversationInfo()
          },
          avatar: {
            Self.makeHeaderAvatar(convo: convo, userDID: userDID)
          }
        )
      )
      let wrapped = CatbirdLeafRootView(
        appState: self.appState,
        appStateManager: self.appStateManager,
        sceneContext: self.sceneContext,
        shellEnvironment: self.shellEnvironment,
        content: headerView
      )
      if let host = self.headerHostController {
        host.rootView = wrapped
        host.view.invalidateIntrinsicContentSize()
        host.view.sizeToFit()
      } else {
        let host = UIHostingController(rootView: wrapped)
        host.safeAreaRegions = []
        host.sizingOptions = .intrinsicContentSize
        host.view.backgroundColor = .clear
        host.view.sizeToFit()
        self.headerHostController = host
        navigationItem.titleView = host.view
      }
    }

    @ViewBuilder
    private static func makeHeaderAvatar(
      convo: ChatBskyConvoDefs.ConvoView?,
      userDID: String
    ) -> some View {
      let size = ChatConversationHeaderMetrics.avatarSize
      if let convo, convo.isGroupConversation {
        MLSGroupAvatarView(
          participants: convo.displayMembersExcludingCurrentUser(currentUserDID: userDID).map { member in
            MLSParticipantViewModel(
              id: member.did.didString(),
              handle: member.handle.description,
              displayName: member.displayName,
              avatarURL: member.finalAvatarURL()
            )
          },
          size: size
        )
      } else {
        ChatProfileAvatarView(
          profile: convo?.directDisplayMember(currentUserDID: userDID),
          size: size
        )
      }
    }

    func updateTrailingMenu(on navigationItem: UINavigationItem) {
      var children: [UIMenuElement] = []
      if let convo = self.currentConversation {
        children.append(self.makeReadAndMuteMenu(for: convo))
        let encryptedActions = self.makeEncryptedUpgradeActions(for: convo)
        if !encryptedActions.isEmpty {
          children.append(UIMenu(options: .displayInline, children: encryptedActions))
        }
        let searchAction = UIAction(
          title: String(localized: "Search in Chat", comment: "Open inline search in Bluesky DM"),
          image: UIImage(systemName: "magnifyingglass")
        ) { [weak self] _ in
          self?.presentInChatSearch()
        }
        let galleryAction = UIAction(
          title: String(localized: "Shared Media & Links", comment: "Open shared gallery in Bluesky DM"),
          image: UIImage(systemName: "photo.on.rectangle.angled")
        ) { [weak self] _ in
          self?.presentSharedMediaGallery()
        }
        let infoAction = UIAction(
          title: String(localized: "Conversation Info", comment: "Open conversation management sheet"),
          image: UIImage(systemName: "info.circle")
        ) { [weak self] _ in
          self?.presentConversationInfo()
        }
        children.append(UIMenu(options: .displayInline, children: [searchAction, galleryAction, infoAction]))
      }

      navigationItem.rightBarButtonItem = UIBarButtonItem(
        title: String(localized: "More", comment: "Conversation options menu button"),
        image: UIImage(systemName: "ellipsis"),
        menu: UIMenu(children: children)
      )
    }

    private func makeReadAndMuteMenu(for convo: ChatBskyConvoDefs.ConvoView) -> UIMenu {
      let markRead = UIAction(
        title: String(localized: "Mark as Read", comment: "Conversation menu mark as read"),
        image: UIImage(systemName: "envelope.open"),
        attributes: convo.unreadCount == 0 ? .disabled : []
      ) { [weak self] _ in
        guard let self else { return }
        Task { @MainActor in
          await self.appState.chatManager.markConversationAsRead(convoId: convo.id)
        }
      }
      let muteAction = UIAction(
        title: convo.muted
          ? String(localized: "Unmute", comment: "Unmute conversation")
          : String(localized: "Mute", comment: "Mute conversation"),
        image: UIImage(systemName: convo.muted ? "bell" : "bell.slash")
      ) { [weak self] _ in
        guard let self else { return }
        Task { @MainActor in
          if convo.muted {
            await self.appState.chatManager.unmuteConversation(convoId: convo.id)
          } else {
            await self.appState.chatManager.muteConversation(convoId: convo.id)
          }
        }
      }
      return UIMenu(options: .displayInline, children: [markRead, muteAction])
    }

    private func makeEncryptedUpgradeActions(for convo: ChatBskyConvoDefs.ConvoView) -> [UIAction] {
      if convo.isGroupConversation {
        return [
          UIAction(
            title: String(localized: "Upgrade to Encrypted Group", comment: "Upgrade Bluesky group to MLS"),
            image: UIImage(systemName: "lock.shield.fill")
          ) { [weak self] _ in
            self?.presentUpgradeToEncrypted(convo: convo)
          }
        ]
      }
      guard let peer = self.directPeerParticipant else { return [] }
      return [
        UIAction(
          title: String(localized: "Upgrade to Encrypted Chat", comment: "Upgrade Bluesky DM to MLS"),
          image: UIImage(systemName: "lock.shield.fill")
        ) { [weak self] _ in
          self?.presentUpgradeToEncrypted(convo: convo)
        },
        UIAction(
          title: String(localized: "Start Encrypted Group", comment: "Start MLS group with DM peer"),
          image: UIImage(systemName: "person.2.fill")
        ) { [weak self] _ in
          self?.presentStartEncryptedGroup(peer: peer)
        }
      ]
    }

    // MARK: - Sheets & Alerts

    func presentConversationInfo() {
      guard let convo = self.currentConversation else { return }
      let sheet = ConversationManagementView(conversation: convo)
        .environment(
          \.chatInfoSearchActions,
          ChatInfoSearchActions(
            onSearchInChat: { [weak self] in
              DispatchQueue.main.async {
                self?.presentInChatSearch()
              }
            },
            onOpenSharedGallery: { [weak self] in
              DispatchQueue.main.async {
                self?.presentSharedMediaGallery()
              }
            }
          )
        )
      self.presentHostedSheet(sheet)
    }

    private func presentUpgradeToEncrypted(convo: ChatBskyConvoDefs.ConvoView) {
      let sheet = UpgradeBlueskyChatSheet(
        conversation: convo,
        currentUserDID: self.appState.userDID
      )
      .platformAgeProtected(.groupMessaging)
      self.presentHostedSheet(sheet)
    }

    private func presentStartEncryptedGroup(peer: MLSParticipantViewModel) {
      let sheet = NewConversationView(
        initialGroupPrefill: EncryptedGroupPrefill(participants: [peer])
      )
      .platformAgeProtected(.groupMessaging)
      self.presentHostedSheet(sheet)
    }

    func presentPostPicker() {
      let sheet = MLSPostPickerView { [weak self] post in
        self?.attachPickedPost(post)
      }
      self.presentHostedSheet(sheet)
    }

    func presentReportSheet(messageID: String) {
      self.controller.requestReportMessage(id: messageID)
      guard let originalMessage = self.controller.originalMessageToReport(in: self.appState.chatManager)
      else {
        self.controller.dismissReportMessage()
        return
      }
      let sheet = ReportChatMessageView(
        message: originalMessage,
        convoId: self.convoId,
        onDismiss: { [weak self] in
          self?.controller.dismissReportMessage()
          self?.presentedViewController?.dismiss(animated: true)
        }
      )
      self.presentHostedSheet(sheet)
    }

    func presentEmojiPicker(for messageID: String) {
      let sheet = EmojiKitPickerSheet(title: "Emoji") { [weak self] emoji in
        self?.controller.dataSource?.addReaction(messageID: messageID, emoji: emoji)
      }
      self.presentHostedSheet(sheet, detents: [.medium(), .large()])
    }

    func presentDeleteAlert(messageID: String) {
      self.controller.requestDeleteMessage(id: messageID)
      let prompt = self.controller.deleteMessagePrompt
      let alert = UIAlertController(
        title: prompt.title,
        message: prompt.message,
        preferredStyle: .alert
      )
      alert.addAction(
        UIAlertAction(title: prompt.cancelButtonTitle, style: .cancel) { [weak self] _ in
          self?.controller.cancelDeleteMessage()
        }
      )
      alert.addAction(
        UIAlertAction(title: prompt.confirmButtonTitle, style: .destructive) { [weak self] _ in
          guard let self else { return }
          Task { @MainActor in
            await self.controller.confirmDeleteMessage(appState: self.appState)
          }
        }
      )
      self.present(alert, animated: !CatbirdUIMotion.isReduceMotionEnabled)
    }

    func presentReplaceShareAlert() {
      let alert = UIAlertController(
        title: String(localized: "Replace Shared Post?", comment: "Alert title when replacing attached post in DM"),
        message: String(
          localized: "Your message already has a post attached. Your text and reply will be kept.",
          comment: "Alert body when replacing attached post in DM"
        ),
        preferredStyle: .alert
      )
      alert.addAction(
        UIAlertAction(title: String(localized: "Keep Current"), style: .cancel) { [weak self] _ in
          guard let self else { return }
          self.controller.keepCurrentSharedPost(
            sceneContext: self.sceneContext,
            currentUserDID: self.appState.userDID
          )
        }
      )
      alert.addAction(
        UIAlertAction(title: String(localized: "Replace Post"), style: .default) { [weak self] _ in
          guard let self else { return }
          self.controller.confirmReplaceSharedPost(
            sceneContext: self.sceneContext,
            currentUserDID: self.appState.userDID
          )
        }
      )
      self.present(alert, animated: !CatbirdUIMotion.isReduceMotionEnabled)
    }

    private func presentHostedSheet<Content: View>(
      _ content: Content,
      detents: [UISheetPresentationController.Detent] = [.large()]
    ) {
      let host = CatbirdHostingController(
        appState: self.appState,
        appStateManager: self.appStateManager,
        sceneContext: self.sceneContext,
        shellEnvironment: self.shellEnvironment,
        rootView: content
      )
      let container = CatbirdModalContainerController(child: host)
      if !detents.isEmpty, let sheet = container.sheetPresentationController {
        sheet.detents = detents
        sheet.prefersGrabberVisible = true
      }
      self.present(container, animated: !CatbirdUIMotion.isReduceMotionEnabled)
    }
  }

  // MARK: - Supporting Views

  struct BlueskyConversationBanner: View {
    @Environment(\.catbirdTheme) private var theme

    let systemImage: String
    let text: String

    var body: some View {
      HStack(spacing: Space.sm) {
        Image(systemName: self.systemImage)
          .foregroundStyle(self.theme.text(.secondary))
        Text(verbatim: self.text)
          .appFont(AppTextRole.subheadline)
          .foregroundStyle(self.theme.text(.secondary))
      }
      .frame(maxWidth: .infinity)
      .padding(.vertical, Space.lg)
      .background(self.theme.surface(.canvas))
    }
  }
#endif
