#if os(iOS)
  import CatbirdMLSCore
  import SwiftUI
  import UIKit

  // MARK: - Navigation Chrome

  extension MLSConversationViewController {
    var nonSelfParticipantDIDs: [String] {
      self.controller.nonSelfParticipantDIDs(currentUserDID: self.appState.userDID)
    }

    /// A workspace channel is titled by its name, not by whoever happens to be in it.
    var workspaceChannelTitle: String? {
      let context =
        self.appState.workspaceStore.channelContext(for: self.conversationId)
        ?? self.appState.effectiveMLSAppState.workspaceStore.channelContext(for: self.conversationId)
      return context.map { "#\($0.channel.name)" }
    }

    private var isWorkspaceChannelScreen: Bool {
      self.controller.workspaceChannelContext != nil || self.workspaceChannelTitle != nil
    }

    var headerTitle: String {
      if let workspaceChannelTitle { return workspaceChannelTitle }
      return self.controller.displayTitle(
        currentUserDID: self.appState.userDID,
        fallback: String(
          localized: "Encrypted Chat",
          comment: "Fallback navigation title for an unnamed MLS encrypted chat"
        )
      )
    }

    var headerParticipants: [MLSParticipantViewModel] {
      self.controller.nonSelfParticipants(currentUserDID: self.appState.userDID)
    }

    func updateHeaderView(on navigationItem: UINavigationItem) {
      let participants = self.headerParticipants
      let title = self.headerTitle
      let userDID = self.appState.userDID
      let headerView = AnyView(
        ChatConversationHeader(
          title: title,
          isEncrypted: true,
          showsMegaphoneBadge: self.controller.showsPostPolicyMegaphoneBadge,
          onTap: { [weak self] in
            self?.presentGroupInfoSheet()
          },
          avatar: {
            if participants.count == 1, let peer = participants.first {
              CatbirdAvatar(
                url: peer.avatarURL,
                displayName: peer.displayName,
                handle: peer.handle,
                size: ChatConversationHeaderMetrics.avatarSize,
                did: peer.id
              )
            } else {
              MLSGroupAvatarView(
                participants: participants,
                size: ChatConversationHeaderMetrics.avatarSize,
                currentUserDID: userDID
              )
            }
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

    func updateTrailingMenu(on navigationItem: UINavigationItem) {
      let primaryActions = self.makePrimaryTrailingActions()
      let moderationMenu = self.makeModerationMenu()
      let leaveAction = UIAction(
        title: self.isWorkspaceChannelScreen
          ? String(localized: "Leave Channel", comment: "Leaves a workspace channel")
          : String(localized: "Leave Conversation", comment: "Leave encrypted conversation"),
        image: UIImage(systemName: "rectangle.portrait.and.arrow.right"),
        attributes: .destructive
      ) { [weak self] _ in
        self?.presentLeaveConfirmationAlert()
      }

      let item = UIBarButtonItem(
        title: String(localized: "More", comment: "MLS conversation menu"),
        image: UIImage(systemName: "ellipsis"),
        menu: UIMenu(children: [
          UIMenu(options: .displayInline, children: primaryActions),
          UIMenu(options: .displayInline, children: moderationMenu),
          UIMenu(options: .displayInline, children: [leaveAction])
        ])
      )
      item.accessibilityIdentifier = "mlsConversation.menu"
      navigationItem.rightBarButtonItem = item
    }

    private func makePrimaryTrailingActions() -> [UIMenuElement] {
      let searchAction = UIAction(
        title: String(localized: "Search in Chat", comment: "MLS menu item to open in-chat search"),
        image: UIImage(systemName: "magnifyingglass")
      ) { [weak self] _ in
        self?.presentInChatSearch()
      }
      let galleryAction = UIAction(
        title: String(localized: "Shared Media & Links", comment: "MLS menu item to open shared gallery"),
        image: UIImage(systemName: "photo.on.rectangle.angled")
      ) { [weak self] _ in
        self?.presentSharedMediaGallery()
      }
      let infoAction = UIAction(
        title: self.isWorkspaceChannelScreen
          ? String(localized: "Channel Info", comment: "Title of the workspace channel info screen")
          : String(localized: "Chat Info & Metadata", comment: "MLS menu item to open chat info"),
        image: UIImage(systemName: "info.circle")
      ) { [weak self] _ in
        self?.presentGroupInfoSheet()
      }

      var primaryActions: [UIMenuElement] = [searchAction, galleryAction, infoAction]
      let participants = self.headerParticipants
      if participants.count == 1, let peer = participants.first {
        primaryActions.append(
          UIAction(
            title: String(localized: "Start Group with @\(peer.handle)…", comment: "Start MLS group with peer"),
            image: UIImage(systemName: "person.2.fill")
          ) { [weak self] _ in
            self?.presentStartGroupSheet(prefill: EncryptedGroupPrefill(participants: [peer]))
          }
        )
      }
      primaryActions.append(
        UIAction(
          title: String(localized: "Encrypted Chat Backups", comment: "Open Labyrinth backups"),
          image: UIImage(systemName: "key.icloud")
        ) { [weak self] _ in
          self?.presentLabyrinthSettings()
        }
      )
      return primaryActions
    }

    private func makeModerationMenu() -> [UIMenuElement] {
      let participants = self.nonSelfParticipantDIDs
      if participants.count == 1, let peerDID = participants.first {
        return self.makeSinglePeerModerationActions(peerDID: peerDID)
      }
      if participants.count > 1 {
        return self.makeGroupModerationMenus(participants: participants)
      }
      return [
        UIAction(
          title: String(localized: "Report or Block Participant…", comment: "Open info to moderate"),
          image: UIImage(systemName: "hand.raised")
        ) { [weak self] _ in
          self?.presentGroupInfoSheet()
        }
      ]
    }

    private func makeSinglePeerModerationActions(peerDID: String) -> [UIMenuElement] {
      let profile = self.controller.dataSource?.enrichedProfilesSnapshot[
        MLSProfileEnricher.canonicalDID(peerDID)
      ]
      let handleLabel = profile.map { "@\($0.handle)" }
      let displayName = profile?.displayName ?? handleLabel ?? peerDID
      let report = UIAction(
        title: String(localized: "Report Account…", comment: "Report MLS peer account"),
        image: UIImage(systemName: "exclamationmark.bubble")
      ) { [weak self] _ in
        self?.presentReportSheet(
          did: peerDID,
          handle: profile?.handle,
          displayName: displayName,
          messageId: nil
        )
      }
      let block = UIAction(
        title: String(localized: "Block Account…", comment: "Block MLS peer account"),
        image: UIImage(systemName: "hand.raised"),
        attributes: .destructive
      ) { [weak self] _ in
        self?.presentBlockSheet(
          did: peerDID,
          handle: profile?.handle,
          displayName: profile?.displayName
        )
      }
      return [report, block]
    }

    private func makeGroupModerationMenus(participants: [String]) -> [UIMenuElement] {
      let reportActions = participants.map { peerDID in
        let profile = self.controller.dataSource?.enrichedProfilesSnapshot[
          MLSProfileEnricher.canonicalDID(peerDID)
        ]
        let handleLabel = profile.map { "@\($0.handle)" }
        let label = profile?.displayName ?? handleLabel ?? peerDID
        return UIAction(title: label) { [weak self] _ in
          self?.presentReportSheet(
            did: peerDID,
            handle: profile?.handle,
            displayName: label,
            messageId: nil
          )
        }
      }
      let blockActions = participants.map { peerDID in
        let profile = self.controller.dataSource?.enrichedProfilesSnapshot[
          MLSProfileEnricher.canonicalDID(peerDID)
        ]
        let handleLabel = profile.map { "@\($0.handle)" }
        let label = profile?.displayName ?? handleLabel ?? peerDID
        return UIAction(title: label, attributes: .destructive) { [weak self] _ in
          self?.presentBlockSheet(
            did: peerDID,
            handle: profile?.handle,
            displayName: profile?.displayName
          )
        }
      }
      return [
        UIMenu(
          title: String(localized: "Report Participant…", comment: "Submenu to report group participant"),
          image: UIImage(systemName: "exclamationmark.bubble"),
          children: reportActions
        ),
        UIMenu(
          title: String(localized: "Block Participant…", comment: "Submenu to block group participant"),
          image: UIImage(systemName: "hand.raised"),
          children: blockActions
        )
      ]
    }
  }
#endif
