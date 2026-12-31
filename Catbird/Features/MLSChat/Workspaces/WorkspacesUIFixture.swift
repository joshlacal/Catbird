#if DEBUG
  import CatbirdMLSCore
  import Petrel
  import SwiftUI

  /// Offline UI fixture for visually verifying Atmosphere Group Workspaces & `#channels`
  /// on an owned simulator across Light, Dim, and True Black themes without network traffic.
  struct WorkspacesUIFixture: View {
    static let launchPrefix = "--workspaces-ui-fixture="
    static let themePrefix = "--workspaces-ui-theme="
    static let accountDID = "did:plc:wsfixtureself000000000000"

    static var isRequested: Bool {
      ProcessInfo.processInfo.arguments.contains { $0.hasPrefix(launchPrefix) }
    }

    private var state: String {
      ProcessInfo.processInfo.arguments.first { $0.hasPrefix(Self.launchPrefix) }
        .map { String($0.dropFirst(Self.launchPrefix.count)) } ?? "active-rail"
    }

    private var themeName: String {
      ProcessInfo.processInfo.arguments.first { $0.hasPrefix(Self.themePrefix) }
        .map { String($0.dropFirst(Self.themePrefix.count)) } ?? "light"
    }

    @State private var appState: AppState?
    @State private var sceneContext: SceneNavigationContext?
    @State private var store: WorkspaceStore?
    @State private var selectedConversationID: String? = "ch-announcements"
    @State private var navPath = CatbirdNavigationPath()

    var body: some View {
      Group {
        if let appState, let sceneContext, let store {
          fixtureContent(store: store)
            .applyAppStateEnvironment(appState)
            .environment(sceneContext)
            .preferredColorScheme(themeName == "light" ? .light : .dark)
        } else {
          ProgressView()
        }
      }
      .task {
        let client = await ATProtoClient(baseURL: ATProtoClient.defaultBaseURL)
        let builtAppState = AppState(userDID: Self.accountDID, client: client)
        if themeName == "black" {
          builtAppState.themeManager.applyTheme(theme: "dark", darkThemeMode: "black")
        } else if themeName == "dim" {
          builtAppState.themeManager.applyTheme(theme: "dark", darkThemeMode: "dim")
        } else {
          builtAppState.themeManager.applyTheme(theme: "light", darkThemeMode: "dim")
        }
        self.appState = builtAppState
        self.sceneContext = SceneNavigationContext(appState: builtAppState, sceneID: UUID())
        self.store = WorkspacesUIFixtureData.makeFixtureStore(for: state)
      }
    }

    @ViewBuilder
    private func fixtureContent(store: WorkspaceStore) -> some View {
      switch state {
      case "hidden-rail":
        hiddenRailPreview
      case "create-join-sheet":
        WorkspaceCreateJoinSheet(store: store, initialTab: .create)
      case "enable-groups-sheet", "allow-access-sheet":
        WorkspaceCreateJoinSheet(store: store, initialTab: .enableExisting)
      case "channel-transcript":
        channelTranscriptPreview(store: store)
      case "member-drawer":
        if let workspace = store.workspaces.first, let channel = workspace.channels.first {
          WorkspaceChannelMemberDrawerView(
            store: store,
            workspace: workspace,
            channel: channel
          )
        }
      case "workspace-settings":
        if let workspace = store.workspaces.first {
          WorkspaceSettingsView(store: store, workspace: workspace)
        }
      case "group-session-prompt":
        WorkspaceMemberSignInPromptView(
          resolution: .memberSignInRequired(
            groupDid: "did:plc:grpcatbird000000000000",
            groupHandle: "design.groups.catbird.blue",
            groupDisplayName: "Catbird Design",
            memberDid: "did:plc:alice00000000000000000",
            memberHandle: "alice.bsky.social"
          ),
          onSignInAsMember: {},
          onSwitchAccount: {}
        )
      default:
        activeRailPreview(store: store)
      }
    }

    private var hiddenRailPreview: some View {
      NavigationStack {
        ConversationListStatesFixture(accountDID: Self.accountDID)
          .navigationTitle("Messages")
          .toolbar {
            ToolbarItem(placement: .primaryAction) {
              Button {
              } label: {
                Label("Workspaces", systemImage: "building.2")
              }
              .accessibilityIdentifier("chat.header.workspaces")
            }
          }
      }
    }

    private func activeRailPreview(store: WorkspaceStore) -> some View {
      NavigationStack {
        HStack(spacing: 0) {
          WorkspaceRailView(
            store: store,
            directMessagesUnreadCount: 3,
            onSelectDirectMessages: { store.selection = .directMessages },
            onSelectWorkspace: { store.selection = .workspace($0) },
            onPresentCreateJoinSheet: {}
          )

          CatbirdHairline(axis: .vertical)

          WorkspaceChannelSidebarView(
            store: store,
            selectedConversationID: selectedConversationID,
            onSelectChannel: { _, channel in
              selectedConversationID = channel.conversationId
            },
            onOpenWorkspaceSettings: { _ in },
            onEnableActingGroupChannels: { _ in }
          )
        }
        .navigationTitle("Messages")
        .toolbarTitleDisplayMode(.inline)
      }
    }

    private func channelTranscriptPreview(store: WorkspaceStore) -> some View {
      let context = store.channelContext(for: "ch-announcements")
      let blockedMessage = MLSMessageAdapter(
        id: "msg-blocked-1",
        convoID: "ch-announcements",
        text: "Hidden message body revealed when tapped.",
        senderDID: "did:plc:blockeduser00000000000",
        currentUserDID: Self.accountDID,
        sentAt: Date().addingTimeInterval(-360),
        senderProfile: .init(displayName: "Blocked User", avatarURL: nil, handle: "blocked.example"),
        sendState: .sent,
        epoch: 4,
        sequence: 11,
        isCollapsedByLocalBlock: true
      )
      let normalMessage = MLSMessageAdapter(
        id: "msg-normal-1",
        convoID: "ch-announcements",
        text: "Welcome to #announcements! Release notes and workspace updates land here.",
        senderDID: "did:plc:admin00000000000000000",
        currentUserDID: Self.accountDID,
        sentAt: Date().addingTimeInterval(-120),
        senderProfile: .init(displayName: "Priya Nair", avatarURL: nil, handle: "priya.catbird.blue"),
        sendState: .sent,
        epoch: 4,
        sequence: 12,
        isCollapsedByLocalBlock: false
      )
      return NavigationStack {
        FixtureTranscriptShell(
          context: context,
          blockedMessage: blockedMessage,
          normalMessage: normalMessage,
          navPath: $navPath
        )
      }
    }
  }

  private struct FixtureTranscriptShell: View {
    @Environment(\.catbirdTheme) private var theme
    let context: WorkspaceChannelContext?
    let blockedMessage: MLSMessageAdapter
    let normalMessage: MLSMessageAdapter
    @Binding var navPath: CatbirdNavigationPath

    var body: some View {
      VStack(spacing: 0) {
        if let context {
          VStack(spacing: Space.sm) {
            if let scrollbackPresentation = context.scrollbackState?.presentation {
              HStack(spacing: Space.sm) {
                WorkspaceChannelScrollbackSourceBadge(presentation: scrollbackPresentation)
                Text(verbatim: scrollbackPresentation.detailMessage)
                  .appFont(AppTextRole.caption)
                  .foregroundStyle(theme.text(.secondary))
                  .lineLimit(2)
                Spacer(minLength: 0)
              }
              .padding(.horizontal, Space.md)
              .padding(.vertical, Space.xs)
              .catbirdCard(.panel, radius: .md)
            }
            ForEach(context.statusBanners) { banner in
              CatbirdNotice(
                tone: banner.tone,
                title: Text(verbatim: banner.title),
                message: Text(verbatim: banner.message),
                actionTitle: banner.id == "roster-drift" ? Text("Reconcile") : nil,
                action: banner.id == "roster-drift" ? {} : nil
              )
            }
          }
          .padding(.horizontal, Space.md)
          .padding(.top, Space.sm)
        }

        ScrollView {
          VStack(spacing: Space.md) {
            UnifiedMessageBubble(message: blockedMessage, navigationPath: $navPath)
            UnifiedMessageBubble(message: normalMessage, navigationPath: $navPath)
          }
          .padding(Space.md)
        }

        CatbirdHairline(axis: .horizontal)

        HStack(spacing: Space.sm) {
          Image(systemName: "megaphone.fill")
            .catbirdSymbol(.compact)
            .foregroundStyle(theme.accentText)
            .accessibilityHidden(true)
          Text("Only workspace admins can post in this channel.")
            .appFont(AppTextRole.footnote)
            .foregroundStyle(theme.text(.secondary))
          Spacer(minLength: 0)
        }
        .padding(.horizontal, Space.lg)
        .padding(.vertical, Space.md)
        .background(theme.surface(.grouped))
      }
      .background(theme.surface(.canvas))
      .toolbar {
        ToolbarItem(placement: .principal) {
          ChatConversationHeader(
            title: "#announcements",
            isEncrypted: true,
            showsMegaphoneBadge: true
          ) {
            CatbirdAvatar(
              url: nil,
              displayName: "Catbird Core",
              handle: "core.groups.catbird.blue",
              size: ChatConversationHeaderMetrics.avatarSize,
              shape: .squircle(.sm),
              did: "did:plc:coregroup00000000000000"
            )
          }
        }
      }
    }
  }
#endif
