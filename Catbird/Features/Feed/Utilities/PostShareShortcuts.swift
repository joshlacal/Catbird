#if os(iOS)
  import MessageUI
  import Petrel
  import SwiftUI
  import UIKit

  /// Share only the public post link. No author text, credentials or recipient
  /// identifiers are passed to a different app. Web intents can open in Safari.
  enum PostLinkApp: String, CaseIterable {
    case messages, whatsapp, discord, telegram, signal, germ, mail, gmail
    case facebook, messenger, line, snapchat, reddit, threads
    case twitter = "x"

    var title: String {
      switch self {
      case .messages: String(localized: "Messages")
      case .whatsapp: "WhatsApp"
      case .discord: "Discord"
      case .telegram: "Telegram"
      case .signal: "Signal"
      case .gmail: "Gmail"
      case .facebook: "Facebook"
      case .messenger: "Messenger"
      case .snapchat: "Snapchat"
      case .reddit: "Reddit"
      case .germ: "Germ DM"
      case .mail: String(localized: "Email")
      case .line: "LINE"
      case .threads: "Threads"
      case .twitter: "X"
      }
    }

    var icon: String {
      switch self {
      case .mail, .gmail: "envelope"
      case .discord, .signal, .facebook, .messenger: "doc.on.clipboard"
      case .snapchat, .reddit: "square.and.arrow.up"
      case .germ: "lock.bubble"
      case .messages, .line, .whatsapp: "message"
      case .telegram: "paperplane"
      case .threads, .twitter: "square.and.pencil"
      }
    }

    /// These apps do not provide a reliable prefilled composer. Copying is
    /// explicit in the action label and is limited to this device for five minutes.
    var copyDestination: URL? {
      switch self {
      case .discord: URL(string: "discord://")
      case .signal: URL(string: "sgnl://")
      case .facebook: URL(string: "fb://")
      case .messenger: URL(string: "fb-messenger://")
      default: nil
      }
    }

    var actionTitle: String {
      copyDestination == nil ? title : String(localized: "Copy link and open \(title)")
    }

    /// Probe only declared app schemes, without the post URL. Never store or
    /// log the installed set. Germ instead advertises support on the account.
    func available(canMessage: Bool, hasGerm: Bool, canOpen: (URL) -> Bool) -> Bool {
      switch self {
      case .messages: canMessage
      case .discord, .signal, .facebook, .messenger: copyDestination.map(canOpen) == true
      case .gmail: URL(string: "googlegmail:///co").map(canOpen) == true
      case .snapchat: URL(string: "snapchat://").map(canOpen) == true
      case .reddit: URL(string: "reddit://").map(canOpen) == true
      case .whatsapp: URL(string: "whatsapp://app").map(canOpen) == true
      case .telegram: URL(string: "tg://msg_url").map(canOpen) == true
      case .mail: URL(string: "mailto:").map(canOpen) == true
      case .germ: hasGerm
      case .line, .threads, .twitter: true
      }
    }

    private var handoffPrefix: String? {
      switch self {
      case .messages, .discord, .signal, .facebook, .messenger: nil
      case .gmail: "googlegmail:///co?body="
      case .snapchat: "https://snapchat.com/scan?attachmentUrl="
      case .reddit: "https://www.reddit.com/submit?url="
      case .whatsapp: "whatsapp://send?text="
      case .telegram: "tg://msg_url?url="
      case .germ: "https://germdm.app/s/#url="
      case .mail: "mailto:?body="
      case .line: "https://line.me/R/share?text="
      case .threads: "https://www.threads.com/intent/post?text="
      case .twitter: "https://twitter.com/intent/tweet?url="
      }
    }

    func handoff(for link: URL) -> URL? {
      // Messages uses the system composer. Copy-only destinations open without a link.
      guard let prefix = handoffPrefix else { return copyDestination }
      let unreserved = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))
      guard let encoded = link.absoluteString.addingPercentEncoding(withAllowedCharacters: unreserved) else {
        return nil
      }
      return URL(string: prefix + encoded)
    }
  }

  /// A single menu specification for the native feed row, thread and video.
  /// The full chat picker also includes encrypted conversations. Its loader
  /// stays there so opening a post menu cannot start an encrypted session.
  @MainActor
  struct PostShareShortcuts: View {
    private struct Item: Identifiable {
      let id: String
      let title: String
      let symbol: String
      let action: @MainActor () -> Void
    }

    private struct Group: Identifiable {
      let id: String
      let title: String
      let symbol: String
      let items: [Item]
    }

    private let groups: [Group]

    static func canStage(_ conversation: ChatBskyConvoDefs.ConvoView, account: String) -> Bool {
      guard !conversation.id.isEmpty, conversation.status == .accepted, !conversation.isLockedForSending,
        conversation.members.contains(where: { $0.did.didString() == account })
      else { return false }
      guard !conversation.isGroupConversation else { return true }
      guard let peer = conversation.directDisplayMember(currentUserDID: account),
        peer.did.didString() != account
      else { return false }
      return peer.chatDisabled != true && peer.viewer?.blockedBy != true
        && peer.viewer?.blocking == nil && peer.viewer?.blockingByList == nil
    }

    static func publicLink(for post: AppBskyFeedDefs.PostView) -> URL? {
      guard post.uri.spaceRef == nil, post.uri.collectionNSID == AppBskyFeedPost.typeNSID else { return nil }
      return ActionButtonViewModel.shareURL(for: post)
    }

    init?(
      post: AppBskyFeedDefs.PostView, appState: AppState, scene: SceneNavigationContext,
      showMessages: @escaping @MainActor () -> Void
    ) {
      let account = scene.accountDID
      let revision = AppStateManager.shared.settingsAccountContextRevision
      let isCurrent: @MainActor () -> Bool = {
        !scene.isInvalidated && scene.accountDID == account && appState.userDID == account
          && SettingsAccountBoundary.isCurrent(account, revision: revision)
      }
      guard isCurrent(), let link = Self.publicLink(for: post) else { return nil }
      var sections: [Group] = []
      if appState.isAuthenticated {
        let choices = appState.chatManager.acceptedConversations.lazy
          .filter { Self.canStage($0, account: account) }
          .prefix(4)
        let recent = Array(choices).map { conversation -> Item in
          let id = conversation.id
          return Item(
            id: id, title: conversation.displayTitle(currentUserDID: account),
            symbol: conversation.isGroupConversation ? "person.2" : "person"
          ) {
            ModernChatSelectionView.stage(
              post: post, destination: (convoId: id, isMLS: false), sceneContext: scene, accountDID: account
            ) {
              isCurrent()
                && appState.chatManager.acceptedConversations.contains {
                  $0.id == id && Self.canStage($0, account: account)
                }
            }
          }
        }
        if !recent.isEmpty {
          sections.append(
            Group(
              id: "shareRecentChats", title: String(localized: "Recent Chats"),
              symbol: "clock", items: recent))
        }
      }

      if post.author.labels?.contains(where: { $0.val == "!no-unauthenticated" }) != true {
        sections.append(
          Self.linkGroup(
            for: link, appState: appState, account: account, isCurrent: isCurrent, showMessages: showMessages))
      }
      guard !sections.isEmpty else { return nil }
      groups = sections
    }

    private static func linkGroup(
      for link: URL, appState: AppState, account: String, isCurrent: @escaping @MainActor () -> Bool,
      showMessages: @escaping @MainActor () -> Void
    ) -> Group {
      let canMessage = MFMessageComposeViewController.canSendText()
      let viewer = appState.currentUserProfile
      let hasGerm = appState.isAuthenticated && viewer?.did.didString() == account && viewer?.associated?.germ != nil
      let apps = PostLinkApp.allCases.filter {
        $0.available(canMessage: canMessage, hasGerm: hasGerm) { UIApplication.shared.canOpenURL($0) }
      }
      let items = apps.map { app in
        Item(id: "shareLink.\(app.rawValue)", title: app.actionTitle, symbol: app.icon) {
          guard isCurrent() else { return }
          if app == .messages {
            if MFMessageComposeViewController.canSendText() { showMessages() }
            return
          }
          guard let url = app.handoff(for: link) else { return }
          if app.copyDestination != nil {
            guard UIApplication.shared.canOpenURL(url) else {
              appState.toastManager.show(
                ToastItem(
                  message: String(localized: "Couldn’t open \(app.title). Try More… to share the link."),
                  icon: "exclamationmark.triangle"
                ))
              return
            }
            UIPasteboard.general.setItems(
              [["public.utf8-plain-text": link.absoluteString]],
              options: [.expirationDate: Date().addingTimeInterval(300), .localOnly: true]
            )
          }
          let options: [UIApplication.OpenExternalURLOptionsKey: Any] =
            app == .germ ? [.universalLinksOnly: true] : [:]
          UIApplication.shared.open(url, options: options) { opened in
            guard !opened, isCurrent() else { return }
            appState.toastManager.show(
              ToastItem(
                message: String(localized: "Couldn’t open \(app.title). Try More… to share the link."),
                icon: "exclamationmark.triangle"
              ))
          }
        }
      }
      return Group(
        id: "shareLinkVia", title: String(localized: "Share Link Via"), symbol: "paperplane", items: items)
    }

    var body: some View {
      ForEach(groups) { group in
        Menu {
          ForEach(group.items) { item in
            Button(action: item.action) {
              Label(item.title, systemImage: item.symbol)
            }
            .accessibilityIdentifier(group.id == "shareRecentChats" ? "shareRecentChat" : item.id)
          }
        } label: {
          Label(group.title, systemImage: group.symbol)
        }
        .accessibilityIdentifier(group.id)
      }
    }

    var menuItems: [UIMenuElement] {
      groups.map { group in
        let actions = group.items.map { item in
          UIAction(
            title: item.title, systemImage: item.symbol,
            identifier: group.id == "shareRecentChats" ? "shareRecentChat" : item.id
          ) { item.action() }
        }
        return UIMenu(
          title: group.title, image: UIImage(systemName: group.symbol),
          identifier: UIMenu.Identifier(group.id), children: actions
        )
      }
    }
  }
#endif
