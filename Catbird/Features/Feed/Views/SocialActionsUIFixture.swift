#if DEBUG && os(iOS)
  import BluemojiKit
  import CatbirdStoryCanvas
  @testable import Petrel
  import SwiftData
  import SwiftUI

/// Offline presentation entry point. No account bootstrap or authenticated
/// transport is available; individual action destinations are injected below,
/// and the profile screen's reads are served by `SocialFixtureProtocol`.
struct SocialActionsUIFixture: View {
  @State private var appState: AppState?
  @State private var sceneContext: SceneNavigationContext?
  @State private var failure: String?
  @State private var result = "No action selected"
  @State private var showingRecipients = false
  @State private var inspectingOwnLabels: Bool?
    @State private var preview: Preview?
    private enum Preview: String, Identifiable {
      case edit, image, history, poll, bluemoji, composer, linkPreview, story, chatImage, chatComposer, stickerFeed
      var id: String { rawValue }
    }
  @State private var showingDrafts = false
    @State private var story: StoryEditorModel?
    @State private var catalog = BluemojiFixture.catalog()
  @State private var fixtureContainer: ModelContainer?

  var body: some View {
      // These two settings flows must bypass even the existing fixture's mock session,
      // profile transport and preference store.
      if let value = ProcessInfo.processInfo.environment["CATBIRD_POST_PREVIEW"],
        let mode = SocialPermissionFixture.Mode(rawValue: value)
      {
        SocialPermissionFixture(mode: mode)
      } else {
        actionsContent
      }
    }

    private var actionsContent: some View {
      NavigationStack {
        if let appState, let sceneContext {
          ScrollView {
            VStack(alignment: .leading, spacing: 20) {
              Text(verbatim: "Post actions")
                .appFont(AppTextRole.title2.weight(.bold))
              Text(verbatim: "A quiet afternoon by the water. A post to share with a friend.")
                .appFont(AppTextRole.body)
              HStack {
                Text(verbatim: "@river.test")
                  .foregroundStyle(.secondary)
                Spacer()
                PostShareMenu(
                  post: SocialActionsFixtureData.post,
                  appState: appState,
                  onChooseChat: { showingRecipients = true },
                  onCopyLink: { result = $0.absoluteString }
                )
              }
              Divider()
              Text(result)
                .appFont(AppTextRole.callout)
                .textSelection(.enabled)
                .accessibilityIdentifier("socialFixtureResult")
              Divider()
              Button {
                showingDrafts = true
              } label: {
                Text(verbatim: "Saved drafts")
              }
              .accessibilityIdentifier("fixtureSavedDrafts")
              Button {
                inspectingOwnLabels = true
              } label: {
                Text(verbatim: "Own account labels")
              }
              .accessibilityIdentifier("fixtureOwnLabels")
              Button {
                inspectingOwnLabels = false
              } label: {
                Text(verbatim: "Other account labels")
              }
              .accessibilityIdentifier("fixtureOtherLabels")
              NavigationLink {
                SocialFixtureProfile(appState: appState, sceneContext: sceneContext)
              } label: {
                Text(verbatim: "Profile with Germ")
              }
              .accessibilityIdentifier("fixtureGermProfile")
            }
            .padding()
          }
          .environment(appState)
          .environment(sceneContext)
          .navigationTitle(Text(verbatim: "Social actions"))
          .sheet(item: $preview) { target in
            Group {
              switch target {
              case .stickerFeed:
                BluemojiFeedFixture(appState: appState)
              case .bluemoji:
                BluemojiPicker(
                  allowsSticker: { true },
                  onPick: { item, _ in
                    result = item.name
                    return true
                  })
              case .chatComposer:
                BluemojiChatPreview()
              case .chatImage:
                BluemojiPicker(onImage: { _, alt in result = alt })
              case .linkPreview:
                PostComposerViewUIKit(
                  restoringFromDraft: SocialActionsFixtureData.linkDraft,
                  appState: appState, editingSession: sceneContext.composerEditingSession)
              case .composer:
                PostComposerViewUIKit(
                  initialText: "Hello! ", appState: appState, editingSession: sceneContext.composerEditingSession)
              case .story:
                if let story {
                  StoryEditorView(model: story, onClose: { preview = nil }, onFinish: { _ in preview = nil })
                } else {
                  ProgressView()
                    .task {
                      do {
                        story = StoryEditorModel(renderer: try StoryRenderer())
                      } catch {
                        failure = error.localizedDescription
                        preview = nil
                      }
                    }
                }
              case .edit:
                PostComposerViewUIKit(
                  editing: SocialActionsFixtureData.original, appState: appState,
                  editingSession: sceneContext.composerEditingSession
                ) { _ in }
              case .poll:
                PostComposerViewUIKit(
                  restoringFromDraft: SocialActionsFixtureData.pollDraft, appState: appState,
                  editingSession: sceneContext.composerEditingSession
                )
              case .image:
                PostImageShareSheet(post: SocialActionsFixtureData.post)
              case .history:
                PostRevisionHistory(uri: SocialActionsFixtureData.original.uri)
              }
            }
            .environment(\.bluemojiCatalog, catalog)
            .applyAppStateEnvironment(appState)
            .environment(sceneContext)
          }
          .sheet(isPresented: $showingDrafts) {
            DraftsListView(
              appState: appState,
              onSelectDraft: { draft in
              result = "Selected draft: \(draft.previewText)"
              }
            )
            .environment(appState)
            .environment(sceneContext)
          }
          .sheet(isPresented: $showingRecipients) {
            PostShareUIFixture(
              sceneID: sceneContext.sceneID,
              report: { result = $0 },
              onQuickAction: { action in
                switch action {
                case .copyLink:
                  result = PostSharePolicy.publicLink(for: SocialActionsFixtureData.post)?.absoluteString ?? ""
                case .image: result = "Image selected"
                case .more: result = "More selected"
                }
                showingRecipients = false
              },
              onDone: { showingRecipients = false }
            )
            .applyAppStateEnvironment(appState)
            .environment(sceneContext)
          }
          .sheet(
            isPresented: Binding(
              get: { inspectingOwnLabels != nil },
              set: { if !$0 { inspectingOwnLabels = nil } }
            )
          ) {
            LabelsOnMeView(
              labels: SocialActionsFixtureData.labels(owned: inspectingOwnLabels == true),
              targetDescription: inspectingOwnLabels == true ? "Your fixture account" : "@river.test",
              viewerDID: SocialActionsFixtureData.viewerDID,
              reportingService: ReportingService(
                client: appState.atProtoClient!,
                reportTransport: { _, _ in false },
                activeAccountDID: { SocialActionsFixtureData.viewerDID }
              ),
              labelers: [SocialActionsFixtureData.labeler]
            )
            .environment(appState)
            .environment(sceneContext)
          }
        } else if let failure {
          Text(failure)
        } else {
          ProgressView { Text(verbatim: "Loading fixture") }
        }
      }
      .dynamicTypeSize(ProcessInfo.processInfo.arguments.contains("--social-large-text") ? .accessibility3 : .large)
      .task {
        guard URLProtocol.registerClass(SocialFixtureProtocol.self) else {
          failure = "The fixture transport could not be registered."
          return
        }
        NetworkService.setNetworkTestProtocolClasses([SocialFixtureProtocol.self])
        // 127.0.0.1 is the only host Petrel's URL policy accepts without DNS.
        let client = await ATProtoClient(baseURL: URL(string: "https://127.0.0.1")!)
        let state = AppState(userDID: SocialActionsFixtureData.viewerDID, client: client)
        state.currentUserProfile = SocialActionsFixtureData.viewer
        if ProcessInfo.processInfo.arguments.contains("--social-fixture-circles") {
          state.circleCapability = .supported
        }
        AppStateManager.shared.setLifecycleForTesting(.authenticated(state))
        do {
          let container = try ModelContainer(
            for: DraftPost.self, Preferences.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none))
          let prefs = Preferences(accountDID: SocialActionsFixtureData.viewerDID)
          prefs.hasConfirmedServerPreferences = true
          container.mainContext.insert(prefs)
          state.preferencesManager.configure(accountDID: SocialActionsFixtureData.viewerDID)
          state.preferencesManager.setModelContext(container.mainContext)
          state.refreshModerationPolicy()
          let local = try DraftPost.create(
            from: SocialActionsFixtureData.draft("A draft saved on this device."), accountDID: state.userDID)
          let recovery = try DraftPost.create(
            from: SocialActionsFixtureData.draft("My earlier wording, kept after an edit on another device."),
            accountDID: state.userDID)
          var recoveryState = DraftSyncState()
          recoveryState.recoveryReason = "Changed on another device. Your local version was preserved."
          recovery.syncMetadata = try JSONEncoder().encode(recoveryState)
          let media = try DraftPost.create(
            from: SocialActionsFixtureData.draft("A draft with a photo saved in another app."),
            accountDID: state.userDID)
          media.remoteId = "3fixturemedia"
          media.remoteMediaDeviceName = "Bluesky on iPhone"
          for draft in [local, recovery, media] { container.mainContext.insert(draft) }
          try container.mainContext.save()
          fixtureContainer = container
          state.composerDraftManager.configureForTesting(modelContext: container.mainContext)
        } catch {
          result = "Fixture storage error: \(error.localizedDescription)"
        }
        sceneContext = SceneNavigationContext(appState: state, sceneID: UUID())
        appState = state
        if let value = ProcessInfo.processInfo.environment["CATBIRD_POST_PREVIEW"] {
          preview = Preview(rawValue: value)
        }
      }
    }
  }

  /// Passive production sections with no AppState, coordinator, account, or OAuth session.
  /// Every action stays local, including retry and backup navigation.
  private struct SocialPermissionFixture: View {
    enum Mode: String {
      case chat, circle
      case unreadableBackup = "circle-backup"
    }

    let mode: Mode
    @State private var showingExplanation = false
    @State private var name = "River walks"
    @State private var members = [SocialActionsFixtureData.post.author]

    var body: some View {
      NavigationStack {
        if mode == .chat {
          SettingsFocusedForm(initialFocus: nil) {
            Section { LabeledContent("Applies to", value: "@viewer.test") }
            EncryptedChatAccessSection(
              isOptedIn: Binding(get: { true }, set: { _ in explain() }),
              busy: false, missingGrant: true, allowAccess: explain
            )
          }
          .navigationTitle("Messages")
        } else {
          Form {
            NewCircleFields(name: $name, selectedMembers: $members, addMembers: explain)
            Section("Encryption") {
              NewCircleEncryptionSummary(
                supportsImages: true, needsPermission: mode == .circle && !members.isEmpty,
                eligibilityMessage: mode == .unreadableBackup ? CircleManagementCopy.archiveUnreadable : nil,
                hasDetails: mode == .unreadableBackup, checkMembers: explain, openBackups: explain
              )
            }
            NewCirclePrivacySection()
          }
          .navigationTitle("New Circle")
          .navigationBarTitleDisplayMode(.inline)
          .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel", action: explain) }
            ToolbarItem(placement: .confirmationAction) { Button("Create", action: explain) }
          }
        }
      }
      .dynamicTypeSize(ProcessInfo.processInfo.arguments.contains("--social-large-text") ? .accessibility3 : .large)
      .alert("Offline preview", isPresented: $showingExplanation) {
        Button("OK", role: .cancel) {}
      } message: {
        Text("No permissions were requested and no account data changed.")
      }
    }

    private func explain() { showingExplanation = true }
  }

/// The production profile screen for the fixture's Germ profile, loaded through
/// `SocialFixtureProtocol`.
private struct SocialFixtureProfile: View {
  let appState: AppState
  let sceneContext: SceneNavigationContext
    @State private var path = CatbirdNavigationPath()

  var body: some View {
    UnifiedProfileView(
      did: SocialActionsFixtureData.profile.did.didString(),
      appState: appState,
      path: $path
    )
    .environment(appState)
    .environment(sceneContext)
  }
}

// MARK: - Transport

/// Serves the profile screen's declared reads from fixture data. Every other
/// request, and every write, fails locally without reaching a real service.
private final class SocialFixtureProtocol: URLProtocol, @unchecked Sendable {
  private static let responses: [String: Data] = [
    "app.bsky.actor.getProfile": SocialActionsFixtureData.profileJSON,
    "app.bsky.graph.getKnownFollowers": Data(
      #"{"subject":{"did":"did:plc:socialfixtureauthor","handle":"river.test"},"followers":[]}"#.utf8)
  ]

  /// Enough posts and replies to scroll the profile past its tab picker; no media posts,
  /// so the Media tab is a short one.
  private static let authorFeeds: [String: Data] = [
    "posts_and_author_threads": SocialActionsFixtureData.authorFeed(SocialActionsFixtureData.profilePosts),
    "posts_with_replies": SocialActionsFixtureData.authorFeed(SocialActionsFixtureData.profileReplies),
    "posts_with_media": SocialActionsFixtureData.authorFeed([])
  ].compactMapValues { $0 }

  private static func body(for url: URL) -> Data? {
    let method = String(url.path.dropFirst("/xrpc/".count))
      if method == "app.bsky.feed.getPostVersions" {
        let original = SocialActionsFixtureData.original
        return try? JSONEncoder().encode(
          AppBskyFeedGetPostVersions.Output(
            uri: original.uri, versions: [SocialActionsFixtureData.revision, original]))
      }
    guard method == "app.bsky.feed.getAuthorFeed" else { return responses[method] }
    let filter = URLComponents(url: url, resolvingAgainstBaseURL: false)?
      .queryItems?.first { $0.name == "filter" }?.value
    return authorFeeds[filter ?? "posts_with_replies"]
  }

  override class func canInit(with request: URLRequest) -> Bool {
    ["http", "https"].contains(request.url?.scheme?.lowercased() ?? "")
  }
  override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

  override func startLoading() {
    guard let url = request.url, url.scheme == "https", url.host == "127.0.0.1",
          request.httpMethod == "GET", url.path.hasPrefix("/xrpc/"),
          let body = Self.body(for: url) else {
      client?.urlProtocol(self, didFailWithError: URLError(.resourceUnavailable))
      return
    }
    let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil,
      headerFields: ["Content-Type": "application/json"])!
    client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
    client?.urlProtocol(self, didLoad: body)
    client?.urlProtocolDidFinishLoading(self)
  }
  override func stopLoading() {}
}
#endif
